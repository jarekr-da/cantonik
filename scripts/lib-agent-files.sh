#!/usr/bin/env bash
# lib-agent-files.sh — shared logic for pull/push/sync-agent-files.sh (source it, don't run it).
# The caller sets MODE (pull|push|sync), FORCE (0/1), DRY (0/1), SANDBOX, LOG_TAG and calls: agent_sync.
#
# Safety model (dates + content): a file is only overwritten when its content differs AND the side being
# overwritten is not the newer one (beyond AGENT_SYNC_TOLERANCE seconds, after correcting for the clock
# difference between host and sandbox). Same date + different content = conflict, skipped. A host file with
# uncommitted git changes is never overwritten by a pull, even with --force. Nothing is ever deleted, and
# every overwritten file is first copied to a backup dir. tar preserves mtimes, so after a sync both copies
# have the same date — that is what makes dates usable as the "who changed last" signal.
#
# Mapping (sandbox ~/.claude <-> repo): CLAUDE.md <-> claude/CLAUDE.md, statusline.sh <-> claude/statusline.sh,
# agents/** <-> agents/**, skills/** <-> skills/**.

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$LIB_DIR/.." && pwd)"
PY="$LIB_DIR/agent-files.py"
TOLERANCE="${AGENT_SYNC_TOLERANCE:-2}"
BACKUP_ROOT="${AGENT_BACKUP_DIR:-$BASE_DIR/workspace/.agent-backup}"

log()  { printf '\033[1;32m[%s]\033[0m %s\n' "${LOG_TAG:-agent-files}" "$*"; }
warn() { printf '\033[1;33m[%s]\033[0m WARNING: %s\n' "${LOG_TAG:-agent-files}" "$*" >&2; }
die()  { printf '\033[1;31m[%s]\033[0m ERROR: %s\n' "${LOG_TAG:-agent-files}" "$*" >&2; exit 1; }

# sandbox-relative path -> repo-relative path
host_rel() {
  case "$1" in
    CLAUDE.md|statusline.sh) printf 'claude/%s' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

agent_parse_args() {   # sets FORCE DRY SANDBOX from "$@"
  FORCE=0; DRY=0; SANDBOX=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --force) FORCE=1 ;;
      -n|--dry-run) DRY=1 ;;
      -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
      -*) die "unknown option '$1'" ;;
      *) [ -z "$SANDBOX" ] || die "only one sandbox name allowed"; SANDBOX="$1" ;;
    esac
    shift
  done
  [ -n "$SANDBOX" ] || die "usage: $0 [--dry-run] [--force] <sandbox-name>"
  command -v sbx >/dev/null 2>&1 || die "'sbx' not found — run on the HOST."
  command -v python3 >/dev/null 2>&1 || die "python3 not found."
}

agent_sync() {
  local tmp ts plan nfail=0 n_push n_pull
  tmp="$(mktemp -d)"; AGENT_TMP="$tmp"; trap 'rm -rf "$AGENT_TMP"' EXIT
  ts="$(date +%Y%m%d-%H%M%S)"

  python3 -I "$PY" list --files-root "$BASE_DIR/claude" --dirs-root "$BASE_DIR" > "$tmp/host.tsv"
  sbx exec -i "$SANDBOX" bash -c 'python3 - list --files-root "$HOME/.claude" --dirs-root "$HOME/.claude"' < "$PY" > "$tmp/sb.tsv" \
    || die "can't list files in '$SANDBOX' (is it running? sbx ls)"

  plan="$tmp/plan.tsv"
  local pargs=(plan --host "$tmp/host.tsv" --sandbox "$tmp/sb.tsv" --mode "$MODE" --tolerance "$TOLERANCE" --repo "$BASE_DIR")
  if [ "$FORCE" = 1 ]; then pargs+=(--force); fi
  python3 -I "$PY" "${pargs[@]}" > "$plan"

  agent_print_plan "$plan"
  awk -F'\t' '$1=="push"{print $2}' "$plan" > "$tmp/push.list"
  awk -F'\t' '$1=="pull"{print $2}' "$plan" > "$tmp/pull.list"
  n_push="$(wc -l < "$tmp/push.list" | tr -d ' ')"; n_pull="$(wc -l < "$tmp/pull.list" | tr -d ' ')"
  if grep -q '^conflict' "$plan"; then nfail=1; fi

  if [ "$DRY" = 1 ]; then
    log "dry run: would pull $n_pull, push $n_push file(s); nothing changed."
  else
    if [ "$n_pull" -gt 0 ]; then agent_apply_pull "$tmp" "$ts"; fi
    if [ "$MODE" != pull ] && [ "$n_push" -gt 0 ]; then
      agent_apply_push "$tmp" "$ts"
      # statusLine entry in settings.json (idempotent, keeps other settings)
      sbx exec -i "$SANDBOX" python3 - < "$BASE_DIR/claude/install-statusline.py" || warn "statusline settings merge failed"
    fi
    log "pulled $n_pull, pushed $n_push file(s) ($SANDBOX)."
    if [ "$n_pull" -gt 0 ]; then log "host repo changed — review with: git -C $BASE_DIR diff   (then commit)"; fi
  fi
  if [ "$nfail" = 1 ]; then
    warn "conflicts were skipped (see above): resolve by hand (e.g. edit one side, then re-run), or run push/pull with --force."
    return 2
  fi
}

agent_print_plan() {
  local any=0 act rel why
  while IFS=$'\t' read -r act rel why; do
    case "$act" in same|ignore) continue ;; esac
    any=1
    printf '  %-8s %s%s\n' "$act" "$rel" "${why:+  ($why)}"
  done < "$1"
  [ "$any" = 1 ] || log "nothing to do — host and sandbox agent files match."
}

agent_apply_pull() {   # $1 tmp, $2 timestamp: sandbox -> host
  local tmp="$1" ts="$2" rel hp
  mkdir -p "$tmp/pull-stage"
  sbx exec -i "$SANDBOX" bash -c 'cd "$HOME/.claude" && tar -cf - -T -' < "$tmp/pull.list" | tar -xf - -C "$tmp/pull-stage" \
    || die "tar from sandbox failed; host untouched"
  while IFS= read -r rel; do
    hp="$BASE_DIR/$(host_rel "$rel")"
    if [ -f "$hp" ]; then mkdir -p "$BACKUP_ROOT/$ts/$(dirname "$(host_rel "$rel")")"; cp -p "$hp" "$BACKUP_ROOT/$ts/$(host_rel "$rel")"; fi
    mkdir -p "$(dirname "$hp")"
    cp -p "$tmp/pull-stage/$rel" "$hp"
  done < "$tmp/pull.list"
  if [ -d "$BACKUP_ROOT/$ts" ]; then log "host backups of overwritten files: $BACKUP_ROOT/$ts"; fi
}

agent_apply_push() {   # $1 tmp, $2 timestamp: host -> sandbox
  local tmp="$1" ts="$2" rel
  mkdir -p "$tmp/push-stage"
  while IFS= read -r rel; do
    mkdir -p "$tmp/push-stage/$(dirname "$rel")"
    cp -p "$BASE_DIR/$(host_rel "$rel")" "$tmp/push-stage/$rel"
  done < "$tmp/push.list"
  sbx exec -i "$SANDBOX" bash -c '
    cd "$HOME/.claude" 2>/dev/null || exit 0; d=".cantonik-backup/$0"
    while IFS= read -r f; do [ -f "$f" ] && { mkdir -p "$d/$(dirname "$f")"; cp -p "$f" "$d/$f"; }; done
    true' "$ts" < "$tmp/push.list"
  tar -C "$tmp/push-stage" -cf - . | sbx exec -i "$SANDBOX" bash -c 'mkdir -p "$HOME/.claude" && tar -xf - -C "$HOME/.claude"' \
    || die "tar into sandbox failed"
}
