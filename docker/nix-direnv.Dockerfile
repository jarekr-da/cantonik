# syntax=docker/dockerfile:1
#
# nix-direnv-sandbox — a GENERIC, shareable sbx template. It is the claude-code sandbox base plus a
# working Nix + direnv toolchain: Determinate Nix, flakes/nix-command enabled, direnv + nix-direnv in
# the `agent` profile, and the nix daemon auto-started at boot. Point it at ANY nix repo (drop a
# `use flake` .envrc) and it just works.
#
# Deliberately contains NOTHING project-specific or private — its build only touches
# cache.nixos.org, install.determinate.systems and github. Safe to publish to a public registry.
# (`canton-ready` builds FROM this and adds canton's closure on top.)
#
# Build:  scripts/build-template.sh base    ->  workspace/nix-direnv-sandbox.tar
# Host:   sbx template load workspace/nix-direnv-sandbox.tar
#         sbx run -t nix-direnv-sandbox claude <workspace>

ARG BASE=docker.io/docker/sandbox-templates:claude-code-docker
FROM ${BASE}

# Build-time proxy (CONNECT tunnel, so no MITM CA needed). Not baked into the runtime image.
ARG HTTP_PROXY=
ARG HTTPS_PROXY=
ARG NO_PROXY=
ENV HTTP_PROXY=${HTTP_PROXY} HTTPS_PROXY=${HTTPS_PROXY} NO_PROXY=${NO_PROXY} \
    http_proxy=${HTTP_PROXY} https_proxy=${HTTPS_PROXY} no_proxy=${NO_PROXY}

ARG NIXPKGS=github:NixOS/nixpkgs/nixpkgs-unstable

USER root
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN <<'BASH'
set -euxo pipefail

# 1. Install Determinate Nix (--init none: no systemd in a build layer) + enable flakes.
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix \
  | sh -s -- install linux --no-confirm --init none
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
mkdir -p /etc/nix
grep -qs 'experimental-features' /etc/nix/nix.conf || \
  echo 'experimental-features = nix-command flakes' >> /etc/nix/nix.conf

# 2. Daemon up for the duration of this layer.
/nix/var/nix/profiles/default/bin/nix-daemon >/tmp/nix-daemon.log 2>&1 &
dpid=$!
for _ in $(seq 1 60); do [ -S /nix/var/nix/daemon-socket/socket ] && break; sleep 1; done
[ -S /nix/var/nix/daemon-socket/socket ] || { cat /tmp/nix-daemon.log; exit 1; }

# 3. Install direnv + nix-direnv (+ lnav) into the `agent` profile (runtime user) and wire direnvrc.
#    flakehub.com is firewalled, so source from GitHub nixpkgs.
#    lnav is a generic log viewer baked here so it's on PATH in EVERY sandbox without activating any
#    project dev shell — `sbx exec -it <name> bash` then `lnav log/` just works. (the nixpkgs build here is architecture-correct.)
runuser -u agent -- env HOME=/home/agent PATH=/nix/var/nix/profiles/default/bin:/usr/bin:/bin \
  nix profile install "$NIXPKGS#direnv" "$NIXPKGS#nix-direnv" "$NIXPKGS#lnav"
runuser -u agent -- bash -c '
  mkdir -p ~/.config/direnv
  rc="$HOME/.nix-profile/share/nix-direnv/direnvrc"
  [ -e "$rc" ] && ! grep -qsF "$rc" ~/.config/direnv/direnvrc 2>/dev/null && echo "source $rc" >> ~/.config/direnv/direnvrc
'

# 4. Daemon down so the committed layer has no running process / stale socket / root-owned log.
kill "$dpid" 2>/dev/null || true
wait "$dpid" 2>/dev/null || true
rm -f /nix/var/nix/daemon-socket/socket /tmp/nix-daemon.log
BASH

# Persist the core nix env so all shells find nix. NO completion scripts — they break the Bash tool
# when sourced per-command (see CLAUDE.md).
RUN <<'BASH'
set -euo pipefail
P=/etc/sandbox-persistent.sh
touch "$P"
grep -qsF 'profile.d/nix-daemon.sh' "$P" || \
  echo '[ -e /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ] && . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh' >> "$P"
grep -qsF '.nix-profile/bin' "$P" || \
  echo 'export PATH="$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:$PATH"' >> "$P"
BASH

# Auto-start the nix daemon at container boot. Multi-user nix needs the daemon for any real work,
# and the persistent env file can't start it safely (it's sourced per-command). So wrap the
# entrypoint: start the daemon once (best-effort, via passwordless sudo) then exec the real command.
RUN <<'BASH'
set -euo pipefail
# `nix-daemon-ensure` starts the daemon (idempotent, best-effort). It is invoked from TWO places because
# sbx may not run this image's ENTRYPOINT (observed: a fresh --clone sandbox came up with no daemon):
# the entrypoint wrapper below, and /etc/sandbox-persistent.sh (sourced before every agent Bash command;
# cheap pgrep guard, output fully detached so it can't hang the tool).
cat > /usr/local/bin/nix-daemon-ensure <<'EOF'
#!/usr/bin/env bash
# Runs as `agent`, so the daemon (root) is started via passwordless sudo — and the log redirect must be
# done BY root (an agent-performed `>` onto a root-owned file fails), hence it lives inside `bash -c`.
#
# Guard on a LIVE daemon PROCESS, not the socket FILE. A `sbx stop`+resume or a daemon crash leaves the
# socket file behind while the process is gone; gating on `[ -S socket ]` would skip the restart and leave
# a *stale* socket, so every nix command fails with "opening a connection to remote store 'daemon'
# previously failed". Check for a running nix-daemon and clear any stale socket before (re)starting.
D=/nix/var/nix/profiles/default/bin/nix-daemon
[ -x "$D" ] || exit 0
pgrep -x nix-daemon >/dev/null 2>&1 && exit 0
sudo -n bash -c "rm -f /nix/var/nix/daemon-socket/socket; setsid nohup $D >>/var/log/nix-daemon.log 2>&1 </dev/null &" || exit 0
for _ in $(seq 1 30); do [ -S /nix/var/nix/daemon-socket/socket ] && exit 0; sleep 0.5; done
EOF
chmod +x /usr/local/bin/nix-daemon-ensure
cat > /usr/local/bin/nix-daemon-entrypoint <<'EOF'
#!/usr/bin/env bash
# Start the nix daemon once, then hand off to the real command.
/usr/local/bin/nix-daemon-ensure || true
exec "$@"
EOF
chmod +x /usr/local/bin/nix-daemon-entrypoint
# The helper is itself Bash: don't let it source this hook again before starting the daemon.
grep -qsF 'nix-daemon-ensure' /etc/sandbox-persistent.sh || \
  echo 'pgrep -x nix-daemon >/dev/null 2>&1 || BASH_ENV= nix-daemon-ensure >/dev/null 2>&1 </dev/null || true' >> /etc/sandbox-persistent.sh
BASH

# Make the JVM trust the sbx runtime proxy CA. The sandbox proxy MITMs ALL HTTPS with a per-sandbox
# CA; curl/nix/node/python trust it via the OS bundle (SSL_CERT_FILE, NIX_SSL_CERT_FILE,
# NODE_EXTRA_CA_CERTS, REQUESTS_CA_BUNDLE -> /etc/ssl/certs/ca-certificates.crt), but the JVM reads its
# OWN bundled cacerts and doesn't, so JVM HTTPS downloads (canton's sbt `z3Install`, or a runtime
# coursier/maven fetch not already in the baked closure) fail with "PKIX path building failed". This
# helper builds (idempotently) a writable truststore = the dev shell JDK's cacerts + the proxy CA and
# prints its path, e.g.:
#   export SBT_OPTS="... -Djavax.net.ssl.trustStore=$(jvm-trust-proxy-ca) -Djavax.net.ssl.trustStorePassword=changeit"
# Generic (no project specifics) so canton (a JVM build) share it; run it from inside a
# loaded nix dev shell (it needs $JAVA_HOME/keytool).
RUN <<'BASH'
set -euo pipefail
cat > /usr/local/bin/jvm-trust-proxy-ca <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
TS="${JVM_PROXY_TRUSTSTORE:-$HOME/.config/jvm-proxy-truststore.jks}"
CA="${1:-/usr/local/share/ca-certificates/proxy-ca.crt}"
if [ ! -r "$CA" ]; then
  if [ -n "${PROXY_CA_CERT_B64:-}" ]; then
    CA="$(mktemp)"; printf '%s' "$PROXY_CA_CERT_B64" | base64 -d > "$CA"
  else
    [ -n "${JAVA_HOME:-}" ] && printf '%s\n' "$JAVA_HOME/lib/security/cacerts"
    exit 0
  fi
fi
KT="${JAVA_HOME:+$JAVA_HOME/bin/keytool}"
[ -x "${KT:-/nonexistent}" ] || KT="$(command -v keytool || true)"
SRC="${JAVA_HOME:+$JAVA_HOME/lib/security/cacerts}"
if [ -z "${KT:-}" ] || [ ! -r "${SRC:-/nonexistent}" ]; then
  echo 'jvm-trust-proxy-ca: need keytool and $JAVA_HOME/lib/security/cacerts - run inside a loaded nix dev shell (e.g. direnv exec . ...)' >&2
  exit 1
fi
if [ ! -f "$TS" ] || [ "$CA" -nt "$TS" ]; then
  mkdir -p "$(dirname "$TS")"
  cp -f "$SRC" "$TS"
  chmod u+w "$TS"
  "$KT" -importcert -noprompt -trustcacerts -alias docker-sandboxes-proxy -file "$CA" -keystore "$TS" -storepass changeit >/dev/null
fi
printf '%s\n' "$TS"
EOF
chmod +x /usr/local/bin/jvm-trust-proxy-ca
BASH

# Don't bake the build-time proxy into the runtime image (each sandbox sets its own).
ENV HTTP_PROXY= HTTPS_PROXY= NO_PROXY= http_proxy= https_proxy= no_proxy=

# Boot as the base image's user/dir (the claude CLI lives under /home/agent), with the daemon wrapper
# in front of the original entrypoint/command.
USER agent
WORKDIR /home/agent/workspace
ENTRYPOINT ["tini", "--", "/usr/local/bin/nix-daemon-entrypoint"]
CMD ["claude", "--dangerously-skip-permissions"]
