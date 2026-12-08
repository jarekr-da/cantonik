#!/usr/bin/env bash
# meta/pull-from-sandbox.sh — pull COMMITTED changes of THIS repo (cantonik) from the sbx sandbox
# that works on it into the host checkout. RUN ON THE HOST. Fast-forward only; stops at the first
# problem. Same engine as scripts/pull-from-sandbox.sh (scripts/lib-sync.sh), but the target is this
# repo itself rather than a workspace/canton-* clone.
#
# Usage:
#   scripts/meta/pull-from-sandbox.sh [--force] [--branch <branch>] [<sandbox-name>]
#
#   <sandbox-name>  the sandbox running on this repo ('cantonik'). Omitted: auto-detected from this
#                   repo's `sandbox-*` git remote (sbx adds one per sandbox); if there are several you
#                   must name one.
#   --branch        branch to pull. Default ("smart"): the branch checked out inside the sandbox now.
#   --force         override a branch discrepancy (host branch diverged from / ahead of the sandbox):
#                   resets the host branch to the sandbox tip and prints the old tip for recovery.
#                   Never overrides a dirty host working tree. Not needed when the sandbox only rewrote
#                   (amend/rebase/reset) a commit the host already pulled: that resets automatically.
#
# The host branch is merged with --ff-only when it is checked out here (tree must be clean), otherwise
# only the branch ref moves. Uncommitted work in the sandbox is reported, not synced.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FORCE=0; BRANCH_OVERRIDE=""; NAME=""
LOG_TAG="meta-pull"

# shellcheck source=../lib-sync.sh
. "$REPO_DIR/scripts/lib-sync.sh"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --force) FORCE=1 ;;
    --branch) [ "$#" -ge 2 ] || die "--branch needs a value"; BRANCH_OVERRIDE="$2"; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option '$1'" ;;
    *) [ -z "$NAME" ] || die "only one sandbox name allowed"; NAME="$1" ;;
  esac
  shift
done

command -v sbx >/dev/null 2>&1 || die "'sbx' not found — run on the HOST."
command -v git >/dev/null 2>&1 || die "'git' not found."
[ -d "$REPO_DIR/.git" ] || die "$REPO_DIR is not a git checkout"

if [ -z "$NAME" ]; then
  mapfile -t remotes < <(git -C "$REPO_DIR" remote | grep '^sandbox-' || true)
  case "${#remotes[@]}" in
    0) die "no 'sandbox-*' git remote in $REPO_DIR — sbx adds it for a running --clone sandbox; is it up (sbx ls)?" ;;
    1) NAME="${remotes[0]#sandbox-}" ;;
    *) die "several sandbox remotes (${remotes[*]}) — name the sandbox: $0 <sandbox-name>" ;;
  esac
  log "auto-detected sandbox '$NAME'"
fi
NAME="${NAME#sandbox-}"

sandbox_exists "$NAME" || die "sandbox '$NAME' not found in 'sbx ls' — its commits can no longer be pulled"
sync_one "$REPO_DIR" "$NAME"
