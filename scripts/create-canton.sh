#!/usr/bin/env bash
# create-canton.sh — create (or resume) an sbx --clone sandbox with Canton for one branch.
# RUN ON THE HOST.
#
# Usage: scripts/create-canton.sh <branch>
#
# 1. git clones Canton on the host into workspace/canton-<branch> (skipped if it exists)
# 2. creates sbx sandbox 'canton-<branch>' in --clone mode from that checkout, on branch <branch>
# 3. makes sure the nix daemon runs (scripts/ensure-nix-daemon.sh), installs cantonik's CLAUDE.md + agents + skills into the sandbox's ~/.claude
# 4. sets the new clone's HTTPS origin; with a user-supplied token, fetches and rebases onto origin/main
# 5. attaches (sbx run)
#
# Env overrides:
#   CANTON_REPO_URL  default https://github.com/digital-asset/canton (set for the closed-source repo)
#   TEMPLATE         sbx template; default derived from the URL: canton-ready for OSS, else
#                    canton-ready-<owner>-<repo> (build: [CANTON_REPO_URL=…] scripts/build-template.sh canton,
#                    then sbx template load workspace/<template>.tar)
#   WORKSPACE        where host clones live, default <repo>/workspace
#   GIT_USER_NAME / GIT_USER_EMAIL   override the commit identity read from the host clone
#   METALS_SETUP     1 (default): prepare the Metals MCP server in the background; 0 to skip
set -euo pipefail

[ "$#" -eq 1 ] || { echo "usage: $0 <branch>" >&2; exit 1; }
BRANCH="$1"
case "$BRANCH" in ""|-*|*[!A-Za-z0-9._/-]*) echo "create-canton: invalid branch name '$BRANCH'" >&2; exit 1;; esac

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib-canton.sh
. "$BASE_DIR/scripts/lib-canton.sh"
CANTON_REPO_URL="${CANTON_REPO_URL:-$CANTON_DEFAULT_REPO_URL}"
TEMPLATE="${TEMPLATE:-$(canton_template_for_url "$CANTON_REPO_URL")}"
WORKSPACE="${WORKSPACE:-$BASE_DIR/workspace}"
SLUG="${BRANCH//\//-}"                 # feature/x -> feature-x (usable in dir and sandbox names)
SANDBOX="canton-$SLUG"
CLONE_DIR="$WORKSPACE/$SANDBOX"

log() { printf '\033[1;32m[create-canton]\033[0m %s\n' "$*"; }

configure_git_field() {
  local mode="$1" key="$2" value="$3" current rc
  if [ -z "$value" ]; then
    if [ "$mode" = resume ]; then
      if current="$(sbx exec "$SANDBOX" git -C "$CLONE_DIR" config --get "$key")"; then
        [ -z "$current" ] || return 0
      else
        rc=$?
        [ "$rc" = 1 ] || { log "WARN: could not read sandbox $key (exit $rc); leaving it alone"; return 0; }
      fi
    fi
    # Query the clone, not just --global: repo-local and conditional includes may select a different identity.
    if ! value="$(git -C "$CLONE_DIR" config --get "$key")" || [ -z "$value" ]; then
      log "WARN: no usable $key from host checkout $CLONE_DIR; leaving sandbox setting unchanged"
      return 0
    fi
  fi
  sbx exec "$SANDBOX" git config --global "$key" "$value"
}

configure_git_identity() {
  configure_git_field "$1" user.name "${GIT_USER_NAME:-}"
  configure_git_field "$1" user.email "${GIT_USER_EMAIL:-}"
}

sb_git() { sbx exec "$SANDBOX" git -C "$CLONE_DIR" "$@"; }

refresh_new_branch() {
  local upstream url rc
  upstream="$(git -C "$CLONE_DIR" config --get remote.origin.url)" && url="$(canton_https_origin "$upstream")" || {
    log "WARN: cannot derive an HTTPS origin from the host checkout; skipped refresh. Sandbox repo content may be stale."
    return 0
  }
  # sbx's private clone may point origin at its local source instead of the upstream.
  sb_git config --replace-all remote.origin.url "$url"
  # With no explicit push URL Git uses the same HTTPS URL for pushes.
  sb_git config --unset-all remote.origin.pushurl || [ "$?" = 5 ]
  sb_git config --replace-all remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  log "sandbox origin: $url"

  "$BASE_DIR/scripts/set-github-token.sh" --optional "$SANDBOX" || {
    rc=$?
    if [ "$rc" = 3 ]; then
      log "WARN: no token provided; skipped fetch and rebase. Sandbox repo content may be stale."
      return 0
    fi
    log "ERROR: GitHub token setup failed; not fetching or rebasing."
    return "$rc"
  }
  if [[ $url == https://github.com/* ]]; then
    sbx exec "$SANDBOX" gh auth setup-git --hostname github.com
  fi
  log "fetching origin and rebasing $BRANCH onto origin/main inside the sandbox"
  # Name main explicitly: a missing upstream branch must fail, not rebase onto an old tracking ref.
  sbx exec "$SANDBOX" env GIT_TERMINAL_PROMPT=0 git -C "$CLONE_DIR" fetch origin \
    '+refs/heads/main:refs/remotes/origin/main' '+refs/heads/*:refs/remotes/origin/*' \
    || { log "ERROR: fetch failed; branch was not rebased."; return 1; }
  sb_git rebase refs/remotes/origin/main "$BRANCH" || {
    log "ERROR: rebase failed; inspect with 'sbx exec -it $SANDBOX bash' and run 'git status'."
    return 1
  }
}

# Prepare the Metals MCP server in the background (installs cs + metals-mcp if missing, writes
# project/metals.sbt, runs `sbt bloopInstall`; ~2+ min). Skipped with METALS_SETUP=0, or if .bloop/ exists.
start_metals_setup() {
  [ "${METALS_SETUP:-1}" = 1 ] || return 0
  sbx exec "$SANDBOX" test -d "$CLONE_DIR/.bloop" 2>/dev/null && return 0
  sbx exec "$SANDBOX" bash -c '[ -x "$HOME/.local/bin/canton-metals-setup" ] && cd "$1" && { setsid nohup "$HOME/.local/bin/canton-metals-setup" "$1" >/tmp/canton-metals-setup.log 2>&1 </dev/null & }' _ "$CLONE_DIR" \
    && log "Metals MCP setup running in the background (log in the sandbox: /tmp/canton-metals-setup.log); /mcp to reconnect when done" \
    || log "WARN: could not start Metals setup — run canton-metals-setup in the repo yourself"
}

command -v sbx >/dev/null 2>&1 || { echo "create-canton: 'sbx' not found — run on the HOST." >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "create-canton: 'git' not found." >&2; exit 1; }

if sbx ls 2>/dev/null | awk 'NR>1 {print $1}' | grep -qxF "$SANDBOX"; then
  log "sandbox '$SANDBOX' exists — refreshing agent files and resuming"
  configure_git_identity resume
  "$BASE_DIR/scripts/ensure-nix-daemon.sh" "$SANDBOX" || log "WARN: nix daemon not confirmed running"
  "$BASE_DIR/scripts/push-agent-files.sh" --force "$SANDBOX" || log "WARN: agent file sync failed (is the sandbox running?)"
  start_metals_setup
  exec sbx run --name "$SANDBOX"
fi

if ! sbx template list 2>/dev/null | grep -qwF "$TEMPLATE"; then
  echo "create-canton: sbx template '$TEMPLATE' is not loaded. Build and load it first:" >&2
  echo "  CANTON_REPO_URL=$CANTON_REPO_URL $BASE_DIR/scripts/build-template.sh canton && sbx template load $BASE_DIR/workspace/$TEMPLATE.tar" >&2
  exit 1
fi

if [ -d "$CLONE_DIR/.git" ]; then
  log "host clone $CLONE_DIR already exists — reusing"
else
  log "cloning $CANTON_REPO_URL -> $CLONE_DIR"
  mkdir -p "$WORKSPACE"
  git clone "$CANTON_REPO_URL" "$CLONE_DIR"
fi

log "creating --clone sandbox '$SANDBOX' (template: $TEMPLATE)"
sbx create --clone -t "$TEMPLATE" --name "$SANDBOX" claude "$CLONE_DIR"

configure_git_identity new

# sbx mirrors the host path inside the sandbox, so git -C "$CLONE_DIR" targets the in-container clone.
sb_git switch "$BRANCH" 2>/dev/null || sb_git switch -c "$BRANCH" \
  || { log "ERROR: couldn't check out '$BRANCH'; stopping before refresh."; exit 1; }

"$BASE_DIR/scripts/ensure-nix-daemon.sh" "$SANDBOX" || log "WARN: nix daemon not confirmed running — builds fail until it is (scripts/ensure-nix-daemon.sh $SANDBOX)"
"$BASE_DIR/scripts/push-agent-files.sh" --force "$SANDBOX"
refresh_new_branch
start_metals_setup

log "attaching… pull commits to the host with: git -C $CLONE_DIR fetch sandbox-$SANDBOX"
exec sbx run --name "$SANDBOX"
