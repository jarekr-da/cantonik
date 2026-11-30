#!/usr/bin/env bash
# lib-sync.sh — shared sandbox -> host sync logic (source it, don't run it). Used by
# scripts/pull-from-sandbox.sh (canton clones) and scripts/meta/pull-from-sandbox.sh (this repo).
#
# Callers set FORCE (0/1) and BRANCH_OVERRIDE ("" = smart: the branch checked out in the sandbox),
# optionally LOG_TAG, and call:  sync_one <host-checkout-dir> [<sandbox-name>]
# (sandbox name defaults to the directory's basename). Fast-forward only; any problem -> die.

log()  { printf '\033[1;32m[%s]\033[0m %s\n' "${LOG_TAG:-pull-from-sandbox}" "$*"; }
warn() { printf '\033[1;33m[%s]\033[0m WARNING: %s\n' "${LOG_TAG:-pull-from-sandbox}" "$*" >&2; }
die()  { printf '\033[1;31m[%s]\033[0m ERROR: %s\n' "${LOG_TAG:-pull-from-sandbox}" "$*" >&2; exit 1; }

sandbox_exists() { sbx ls 2>/dev/null | awk 'NR>1 {print $1}' | grep -qxF "$1"; }

sync_one() {
  local dir="$1" sb remote branch new old cur
  sb="${2:-$(basename "$dir")}"; remote="sandbox-$sb"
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
