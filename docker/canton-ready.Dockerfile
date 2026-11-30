# syntax=docker/dockerfile:1
#
# canton-ready — the template for digital-asset/canton (the OSS Canton repo). The generic
# `nix-direnv-sandbox` base with canton's PINNED OSS nix dev-shell closure baked into /nix as
# read-only layers. All canton-specific content lives ONLY in this layer; the public base
# (nix-direnv-sandbox) has none of it.
#
# Because /nix rides in read-only image layers it never touches the 20G writable overlay, so the
# sandbox's small root disk is irrelevant.
#
# Build:  scripts/build-template.sh canton   ->  workspace/canton-ready.tar   (builds the base first)
#         (CANTON_REPO_URL=<url> for another Canton repo -> its own template name; see lib-canton.sh)
# Host:   sbx template load workspace/canton-ready.tar   (then scripts/create-canton.sh <branch>)
#
# canton uses a traditional (non-flake) nix expression: `.envrc` does `use nix ./shell.nix`, and
# `shell.nix` pulls nixpkgs via niv (nix/sources.{nix,json}). We realize that SAME dev shell with
# `nix print-dev-env -f shell.nix`, so the baked store is byte-identical to a normal canton dev shell.
# The --profile roots the closure as a gc-root so `nix store gc` can't reclaim it and it stays baked.

ARG BASE=nix-direnv-sandbox:latest
FROM ${BASE}

# Build-time proxy (CONNECT tunnel → no MITM CA needed). Not baked into the runtime image.
ARG HTTP_PROXY=
ARG HTTPS_PROXY=
ARG NO_PROXY=
ENV HTTP_PROXY=${HTTP_PROXY} HTTPS_PROXY=${HTTPS_PROXY} NO_PROXY=${NO_PROXY} \
    http_proxy=${HTTP_PROXY} https_proxy=${HTTPS_PROXY} no_proxy=${NO_PROXY}

# Which canton commit to bake. shell.nix + nix/sources.json under this ref pin everything.
# Full 40-char SHA — `git fetch origin <ref>` rejects an abbreviated SHA ("couldn't find remote ref").
ARG CANTON_REPO=https://github.com/digital-asset/canton
ARG CANTON_REF=3694e3fb1cbb003008975ad4084381003e6e1af9

USER root
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN --mount=type=secret,id=git_token <<'BASH'
set -euxo pipefail

# Nix + flakes are already installed by the base; just bring the daemon up for this layer.
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
/nix/var/nix/profiles/default/bin/nix-daemon >/tmp/nix-daemon.log 2>&1 &
dpid=$!
for _ in $(seq 1 60); do [ -S /nix/var/nix/daemon-socket/socket ] && break; sleep 1; done
[ -S /nix/var/nix/daemon-socket/socket ] || { cat /tmp/nix-daemon.log; exit 1; }

# Clone canton at the pinned ref and realize the OSS dev-shell closure the way canton's .envrc does
# (`use nix ./shell.nix`). --profile roots it as a gcroot so it survives `nix store gc` and stays
# baked in the image. `-f shell.nix` selects canton's traditional (non-flake) expression; its nixpkgs
# is fetched via niv (nix/sources.json) as a tarball, allowed by nix's impure default evaluation.
git init -q /opt/canton
git -C /opt/canton remote add origin "$CANTON_REPO"
# Private repo: authenticate with the optional BuildKit secret 'git_token' (docker build --secret
# id=git_token,...). It is mounted only for this RUN, passed via an env-supplied http header (not the
# remote URL / git config), and tracing is off so it never reaches the build log or a layer.
if [ -s /run/secrets/git_token ]; then
  set +x
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader
  GIT_CONFIG_VALUE_0="Authorization: Basic $(printf 'x-access-token:%s' "$(cat /run/secrets/git_token)" | base64 -w0)"
  export GIT_CONFIG_VALUE_0
  git -C /opt/canton fetch -q --depth 1 origin "$CANTON_REF"
  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
  set -x
else
  git -C /opt/canton fetch -q --depth 1 origin "$CANTON_REF"
fi
git -C /opt/canton -c advice.detachedHead=false checkout -q FETCH_HEAD
( cd /opt/canton && nix print-dev-env \
    --profile /nix/var/nix/profiles/canton-oss -f shell.nix >/dev/null )
rm -rf /opt/canton

kill "$dpid" 2>/dev/null || true
wait "$dpid" 2>/dev/null || true
rm -f /nix/var/nix/daemon-socket/socket
BASH

# Record the baked canton ref so tooling can detect when a sandbox's cloned checkout has drifted from
# the template's warm nix cache (a marker for spotting a slower first build). Drift is not an error — the dev shell self-heals by realizing the delta from the caches.
RUN echo "$CANTON_REF" > /etc/canton-ready.ref

# Bake canton build guidance into the runtime user's memory (~/.claude/CLAUDE.md) so every
# canton-ready sandbox has it, including `sbx run --clone` where the cloned repo carries no project
# CLAUDE.md. Source of truth is claude/CLAUDE.md in the cantonik repo; build-template.sh stages it
# into the build context as CLAUDE.md. scripts/sync-agent-files.sh overwrites it at runtime, so this
# baked copy is only a fallback for sandboxes created without cantonik.
COPY --chown=agent:agent CLAUDE.md /home/agent/.claude/CLAUDE.md

# Status line (model, cost, context %, git branch/dirty/last commit). Same files sync-agent-files.sh
# installs at runtime; here the settings.json merge keeps the base image's other settings (hooks etc.).
COPY --chown=agent:agent statusline.sh /home/agent/.claude/statusline.sh
COPY install-statusline.py /tmp/install-statusline.py
RUN runuser -u agent -- env HOME=/home/agent python3 /tmp/install-statusline.py && rm /tmp/install-statusline.py

# Don't bake the build-time proxy into the runtime image.
ENV HTTP_PROXY= HTTPS_PROXY= NO_PROXY= http_proxy= https_proxy= no_proxy=

# Restore the runtime user/dir (entrypoint + cmd are inherited from the base).
USER agent
WORKDIR /home/agent/workspace
