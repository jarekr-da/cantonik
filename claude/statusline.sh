#!/usr/bin/env bash
# Claude Code status line (installed as ~/.claude/statusline.sh in canton sandboxes).
# Reads the status JSON on stdin. Line 1: user@host:cwd | model | cost | context %.
# Line 2 (inside a git repo): branch, '*' if tracked files have uncommitted changes, short sha + subject.
input=$(cat)
user=$(whoami); host=$(uname -n); host=${host%%.*}

if ! command -v jq >/dev/null 2>&1; then
  printf '\033[1;36m%s@%s\033[0m' "$user" "$host"; exit 0
fi

cwd=$(jq -r '.workspace.current_dir // .cwd // empty' <<<"$input"); cwd=${cwd:-$PWD}
model=$(jq -r '.model.display_name // empty' <<<"$input")
cost=$(jq -r '.cost.total_cost_usd // 0' <<<"$input")
used=$(jq -r '.context_window.used_percentage // 0' <<<"$input")

printf '\033[1;36m%s@%s\033[0m:\033[1m%s\033[0m | %s | $%.2f | ctx %.0f%%' \
  "$user" "$host" "$cwd" "$model" "$cost" "$used"

if git -C "$cwd" rev-parse --git-dir >/dev/null 2>&1; then
  branch=$(git -C "$cwd" symbolic-ref --quiet --short HEAD 2>/dev/null || git -C "$cwd" rev-parse --short HEAD 2>/dev/null)
  commit=$(git -C "$cwd" log -1 --format='%h %s' 2>/dev/null)
  [ "${#commit}" -gt 70 ] && commit="${commit:0:69}…"

  # Dirty check is cached for 5s per directory: `git status` can be slow on a repo as big as canton.
  # Tracked files only (-uno) — scanning untracked files is the expensive part.
  cache="${TMPDIR:-/tmp}/claude-statusline-dirty-$(printf '%s' "$cwd" | cksum | cut -d' ' -f1)"
  now=$(date +%s); mtime=$(stat -c %Y "$cache" 2>/dev/null || echo 0)
  if [ $((now - mtime)) -gt 5 ]; then
    if [ -n "$(git -C "$cwd" status --porcelain --untracked-files=no 2>/dev/null | head -n 1)" ]; then
      echo dirty >"$cache"; else echo clean >"$cache"; fi
  fi
  mark=""; [ "$(cat "$cache" 2>/dev/null)" = dirty ] && mark=$'\033[1;31m*\033[0m'

  printf '\n\033[1;35m%s\033[0m%s \033[2m%s\033[0m' "$branch" "$mark" "$commit"
fi
