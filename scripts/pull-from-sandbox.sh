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

log()  { printf '\033[1;32m[pull-from-sandbox]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[pull-from-sandbox]\033[0m WARNING: %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[pull-from-sandbox]\033[0m ERROR: %s\n' "$*" >&2; exit 1; }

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

sandbox_exists() { sbx ls 2>/dev/null | awk 'NR>1 {print $1}' | grep -qxF "$1"; }

sync_one() {
  local dir="$1" sb remote branch new old cur
  sb="$(basename "$dir")"; remote="sandbox-$sb"
  log "== $sb"

  [ -d "$dir/.git" ] || die "$dir is not a git checkout"
  git -C "$dir" remote | grep -qxF "$remote" \
    || die "no git remote '$remote' in $dir — sbx adds it for a running --clone sandbox; is '$sb' up (sbx ls)?"

  # Which branch? "smart": the one checked out in the sandbox clone (sbx mirrors the host path).
  branch="$BRANCH_OVERRIDE"
  if [ -z "$branch" ]; then
    branch="$(sbx exec "$sb" git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null)" \
      || die "can't determine the branch checked out in '$sb' (sandbox stopped, or detached HEAD) — start it or pass --branch"
  fi
  [ -n "$branch" ] || die "empty branch name for '$sb'"

  if [ -n "$(sbx exec "$sb" git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null || true)" ]; then
    warn "'$sb' has UNCOMMITTED changes in tracked files — only commits are synced; commit inside the sandbox first if you want them."
  fi

  git -C "$dir" fetch -q "$remote" "$branch" \
    || die "fetch of '$branch' from '$remote' failed (sandbox running? branch exists there?)"
  new="$(git -C "$dir" rev-parse FETCH_HEAD)"
  old="$(git -C "$dir" rev-parse -q --verify "refs/heads/$branch" || true)"
  cur="$(git -C "$dir" symbolic-ref --quiet --short HEAD || true)"

  if [ -z "$old" ]; then
    git -C "$dir" branch "$branch" "$new"
    log "created host branch '$branch' at ${new:0:9}"
  elif [ "$old" = "$new" ]; then
    log "'$branch' already up to date (${new:0:9})"
  elif git -C "$dir" merge-base --is-ancestor "$old" "$new"; then
    if [ "$cur" = "$branch" ]; then
      [ -z "$(git -C "$dir" status --porcelain --untracked-files=no)" ] \
        || die "'$branch' is checked out in $dir with uncommitted changes — commit/stash first (--force does not override this)"
      git -C "$dir" merge --ff-only -q "$new"
    else
      git -C "$dir" update-ref "refs/heads/$branch" "$new" "$old"
    fi
    log "fast-forwarded '$branch' ${old:0:9} -> ${new:0:9} ($(git -C "$dir" rev-list --count "$old..$new") commit(s))"
  else
    if git -C "$dir" merge-base --is-ancestor "$new" "$old"; then
      what="host '$branch' is AHEAD of the sandbox ($(git -C "$dir" rev-list --count "$new..$old") commit(s) not in the sandbox)"
    else
      what="host '$branch' and the sandbox have DIVERGED"
    fi
    [ "$FORCE" = 1 ] || die "$what — nothing changed. Inspect: git -C $dir log --oneline --graph $branch $remote/$branch ; or re-run with --force to reset host '$branch' to the sandbox."
    warn "$what — --force: resetting host '$branch' to the sandbox tip. Previous tip: $old (recover: git -C $dir branch backup-$branch $old)"
    if [ "$cur" = "$branch" ]; then
      [ -z "$(git -C "$dir" status --porcelain --untracked-files=no)" ] \
        || die "'$branch' is checked out in $dir with uncommitted changes — commit/stash first (--force does not override this)"
      git -C "$dir" reset -q --hard "$new"
    else
      git -C "$dir" update-ref "refs/heads/$branch" "$new" "$old"
    fi
    log "'$branch' now at ${new:0:9}"
  fi
}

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
