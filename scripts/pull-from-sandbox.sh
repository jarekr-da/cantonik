#!/usr/bin/env bash
# pull-from-sandbox.sh — bring COMMITTED changes from sbx clone sandboxes into their host checkouts
# (workspace/canton-<name>). RUN ON THE HOST. Fast-forward only; stops at the first problem.
#
# Usage:
#   scripts/pull-from-sandbox.sh [--force] [--branch <branch>] [<clone-name>]
#
#   <clone-name>  sandbox/clone to sync: 'canton-foo' or just 'foo'. Omitted: sync ALL clones
#                 found in workspace/canton-* (a clone whose sandbox no longer exists is skipped
#                 with a note in all-mode; naming it explicitly makes that an error).
#   --branch      branch to pull. Default ("smart"): whatever branch is checked out inside the
#                 sandbox's clone right now.
#   --force       override a branch discrepancy: host branch diverged from, or ahead of, the sandbox.
#                 The host branch is reset to the sandbox tip and the old tip is printed for recovery.
#                 It never overrides a dirty host working tree.
#                 Not needed when the sandbox merely rewrote (amend/rebase/reset) a commit the host had
#                 already pulled — i.e. the host tip is in the sandbox branch's reflog: that resets
#                 automatically, printing the old tip (and warning if it was already pushed somewhere).
#
# How the host branch is updated (the host checkout's current branch is never switched):
#   - branch is checked out on the host: `git merge --ff-only` (tree must be clean)
#   - otherwise: the local branch ref is moved/created without touching the working tree
# Only commits move. Uncommitted work in the sandbox is reported, not synced. The sandbox must be
# running (its `sandbox-<name>` git remote only answers while it is up).
#
# Env: WORKSPACE (default <repo>/workspace)
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE="${WORKSPACE:-$BASE_DIR/workspace}"
FORCE=0; BRANCH_OVERRIDE=""; NAME=""

# shellcheck source=lib-sync.sh
. "$BASE_DIR/scripts/lib-sync.sh"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --force) FORCE=1 ;;
    --branch) [ "$#" -ge 2 ] || die "--branch needs a value"; BRANCH_OVERRIDE="$2"; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option '$1'" ;;
    *) [ -z "$NAME" ] || die "only one clone name allowed"; NAME="$1" ;;
  esac
  shift
done

command -v sbx >/dev/null 2>&1 || die "'sbx' not found — run on the HOST."
command -v git >/dev/null 2>&1 || die "'git' not found."

if [ -n "$NAME" ]; then
  dir=""
  for cand in "$WORKSPACE/$NAME" "$WORKSPACE/canton-$NAME"; do [ -d "$cand/.git" ] && { dir="$cand"; break; }; done
  [ -n "$dir" ] || die "no clone '$NAME' (looked for $WORKSPACE/$NAME and $WORKSPACE/canton-$NAME)"
  sandbox_exists "$(basename "$dir")" || die "sandbox '$(basename "$dir")' not found in 'sbx ls' — its commits can no longer be pulled"
  sync_one "$dir"
else
  shopt -s nullglob
  count=0
  for dir in "$WORKSPACE"/canton-*/; do
    dir="${dir%/}"; [ -d "$dir/.git" ] || continue
    if ! sandbox_exists "$(basename "$dir")"; then log "skipping $(basename "$dir"): sandbox no longer exists"; continue; fi
    sync_one "$dir"; count=$((count + 1))
  done
  log "done: $count clone(s) synced"
fi
