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
# bin/<name> <-> ~/.local/bin/<name> (only the names present in claude/bin, e.g. the Metals MCP launchers).
# agents/** <-> ~/.claude/agents/**. skills/** <-> <clone>/.claude/skills/** (NOT ~/.claude/skills: in a sandbox
# that is a read-only host mount); the clone dir is workspace/<sandbox> (override: AGENT_PROJECT_DIR) and
# .claude/ is added to its .git/info/exclude. Skill files that the project repo itself tracks (canton ships a few)
# are left alone in both directions, even with --force: pushing would modify tracked files of the clone, pulling
# would copy project files into this repo.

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
    CLAUDE.md|statusline.sh|bin/*) printf 'claude/%s' "$1" ;;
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

  # ~/.claude/skills is a READ-ONLY host mount inside sandboxes, so skills live in the clone's project dir
  # instead: <clone>/.claude/skills (hidden from git via .git/info/exclude). The clone path mirrors the host path.
  PROJ="${AGENT_PROJECT_DIR:-$BASE_DIR/workspace/$SANDBOX}"
  SKILLS_OK=1
  sbx exec "$SANDBOX" test -d "$PROJ/.git" 2>/dev/null || SKILLS_OK=0
  if [ "$SKILLS_OK" = 0 ]; then warn "no git checkout at '$PROJ' in the sandbox — skills skipped (set AGENT_PROJECT_DIR to the project dir)."; fi

  local binnames=""
  if [ -d "$BASE_DIR/claude/bin" ]; then binnames="$(cd "$BASE_DIR/claude/bin" && ls -1 | paste -sd, -)"; fi
  python3 -I "$PY" list --files-root "$BASE_DIR/claude" --agents-root "$BASE_DIR/agents" --skills-root "$BASE_DIR/skills" \
    --bin-root "$BASE_DIR/claude/bin" --bin-names "$binnames" > "$tmp/host.tsv"
  sbx exec -i "$SANDBOX" bash -c 'python3 - list --files-root "$HOME/.claude" --agents-root "$HOME/.claude/agents" --skills-root "$1/.claude/skills" --bin-root "$HOME/.local/bin" --bin-names "$2"' _ "$PROJ" "$binnames" < "$PY" > "$tmp/sb.tsv" \
    || die "can't list files in '$SANDBOX' (is it running? sbx ls)"

  plan="$tmp/plan.tsv"
  local pargs=(plan --host "$tmp/host.tsv" --sandbox "$tmp/sb.tsv" --mode "$MODE" --tolerance "$TOLERANCE" --repo "$BASE_DIR")
  if [ "$FORCE" = 1 ]; then pargs+=(--force); fi
  python3 -I "$PY" "${pargs[@]}" > "$plan"

  if [ "$SKILLS_OK" = 0 ]; then
    awk -F'\t' -v OFS='\t' '$2 ~ /^skills\// && ($1=="push"||$1=="pull") {$1="skip"; $3="project dir not found in sandbox"} {print}' "$plan" > "$plan.new" && mv "$plan.new" "$plan"
  fi

  # Skills the project repo itself tracks (canton ships some under .claude/skills) belong to the project, in both
  # directions: pushing over them dirties the clone (.git/info/exclude can't hide tracked files, and `git rebase`
  # then refuses to run); pulling them would copy project (possibly closed-source) files into this repo.
  if [ "$SKILLS_OK" = 1 ]; then
    sbx exec "$SANDBOX" git -C "$PROJ" -c core.quotepath=off ls-files -- .claude/skills 2>/dev/null | sed 's#^\.claude/##' > "$tmp/tracked.list" || true
    # -s: with an empty first file awk's NR==FNR would also match the plan's lines.
    if [ -s "$tmp/tracked.list" ]; then
      awk -F'\t' -v OFS='\t' 'NR==FNR {t[$0]=1; next} ($1=="push"||$1=="pull"||$1=="conflict"||$1=="skip") && ($2 in t) {$1="skip"; $3="tracked by the project repo, left alone"} {print}' "$tmp/tracked.list" "$plan" > "$plan.new" && mv "$plan.new" "$plan"
    fi
  fi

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
  agent_mcp_sync "$tmp" || nfail=1
  if [ "$nfail" = 1 ]; then
    warn "conflicts were skipped (see above): resolve by hand (e.g. edit one side, then re-run), or run push/pull with --force."
    return 2
  fi
}

# MCP servers (user scope): ~/.claude.json "mcpServers" in the sandbox <-> claude/mcp-servers.json in the repo.
# Only that one key is ever touched (the rest of ~/.claude.json is Claude Code's own state). Pushes go through
# `claude mcp add-json --scope user` (the official writer; safe while Claude runs). Entries have no dates, so a
# differing entry is a conflict unless --force. ${HOME} in the repo file is expanded per sandbox. Entries with
# literal secrets are never copied into the repo. $1 = tmp dir. Returns 2 if there were conflicts.
agent_mcp_sync() {
  local tmp="$1" mf="$BASE_DIR/claude/mcp-servers.json" act name why rc=0 home n_push=0 n_pull=0
  [ -f "$mf" ] && cp "$mf" "$tmp/mcp-host.json" || echo '{}' > "$tmp/mcp-host.json"
  sbx exec -i "$SANDBOX" python3 - mcp-get < "$PY" > "$tmp/mcp-sb.json" 2>/dev/null || { warn "can't read MCP servers from '$SANDBOX' — MCP sync skipped"; return 0; }
  local pargs=(mcp-plan --host "$tmp/mcp-host.json" --sandbox "$tmp/mcp-sb.json" --mode "$MODE" --repo "$BASE_DIR")
  if [ "$FORCE" = 1 ]; then pargs+=(--force); fi
  python3 -I "$PY" "${pargs[@]}" > "$tmp/mcp-plan.tsv"

  while IFS=$'\t' read -r act name why; do
    case "$act" in same|ignore) continue ;; esac
    printf '  %-8s mcp:%s%s\n' "$act" "$name" "${why:+  ($why)}"
    case "$act" in conflict) rc=2 ;; push) n_push=$((n_push+1)) ;; pull) n_pull=$((n_pull+1)) ;; esac
  done < "$tmp/mcp-plan.tsv"
  if [ "$DRY" = 1 ] || [ $((n_push + n_pull)) = 0 ]; then return $rc; fi

  # pull: write the new/changed servers into the repo file
  local pulls; pulls="$(awk -F'\t' '$1=="pull"{print $2}' "$tmp/mcp-plan.tsv" | paste -sd, -)"
  if [ -n "$pulls" ]; then
    python3 -I "$PY" mcp-apply-pull --repo-file "$mf" --sandbox "$tmp/mcp-sb.json" --names "$pulls"
    log "MCP servers added to claude/mcp-servers.json: $pulls — review and commit."
  fi
  # push: (re)register via the claude CLI inside the sandbox
  local pushes; pushes="$(awk -F'\t' '$1=="push"{print $2}' "$tmp/mcp-plan.tsv" | paste -sd, -)"
  if [ -n "$pushes" ]; then
    home="$(sbx exec "$SANDBOX" bash -c 'printf %s "$HOME"')"
    python3 -I "$PY" mcp-emit --host "$tmp/mcp-host.json" --names "$pushes" --home "$home" > "$tmp/mcp-emit.tsv"
    while IFS=$'\t' read -r name why; do   # why = the JSON here
      sbx exec "$SANDBOX" bash -c '
        command -v claude >/dev/null 2>&1 || { echo "claude CLI not found" >&2; exit 1; }
        claude mcp remove --scope user "$1" >/dev/null 2>&1 || true
        claude mcp add-json --scope user "$1" "$2" >/dev/null' _ "$name" "$why" \
        && log "MCP server '$name' registered in '$SANDBOX' (user scope)" \
        || warn "could not register MCP server '$name' in '$SANDBOX'"
    done < "$tmp/mcp-emit.tsv"
  fi
  return $rc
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

# Remote prelude: maps a ~/.claude-layout path to its real place in the sandbox. $1 of the remote shell = project dir.
REMOTE_PRE='P="$1"; sbp() { case "$1" in skills/*) printf "%s/.claude/%s" "$P" "$1";; bin/*) printf "%s/.local/%s" "$HOME" "$1";; *) printf "%s/.claude/%s" "$HOME" "$1";; esac; };'

agent_apply_pull() {   # $1 tmp, $2 timestamp: sandbox -> host
  local tmp="$1" ts="$2" rel hp
  mkdir -p "$tmp/pull-stage"
  sbx exec -i "$SANDBOX" bash -c "$REMOTE_PRE"'
    s="$(mktemp -d)"
    while IFS= read -r f; do mkdir -p "$s/$(dirname "$f")"; cp -p "$(sbp "$f")" "$s/$f"; done
    tar -cf - -C "$s" .; rm -rf "$s"' _ "$PROJ" < "$tmp/pull.list" | tar -xf - -C "$tmp/pull-stage" \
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
  local tmp="$1" ts="$2" rel tarflags=""
  mkdir -p "$tmp/push-stage"
  while IFS= read -r rel; do
    mkdir -p "$tmp/push-stage/$(dirname "$rel")"
    cp -p "$BASE_DIR/$(host_rel "$rel")" "$tmp/push-stage/$rel"
  done < "$tmp/push.list"
  if tar --help 2>&1 | grep -q -- --no-xattrs; then tarflags="--no-xattrs"; fi   # bsdtar: drop macOS xattr headers
  COPYFILE_DISABLE=1 tar $tarflags -C "$tmp/push-stage" -cf - . | sbx exec -i "$SANDBOX" bash -c "$REMOTE_PRE"'
    s="$(mktemp -d)"; tar -xf - -C "$s" || exit 1
    b="$HOME/.claude/.cantonik-backup/$0"; skills=0
    (cd "$s" && find . -type f | sed "s#^\./##") | while IFS= read -r f; do
      dst="$(sbp "$f")"
      if [ -f "$dst" ]; then mkdir -p "$b/$(dirname "$f")"; cp -p "$dst" "$b/$f"; fi
      mkdir -p "$(dirname "$dst")"; cp -p "$s/$f" "$dst"
    done
    if [ -d "$s/skills" ]; then   # keep the project clone clean: hide .claude/ from git status
      mkdir -p "$P/.git/info"; grep -qxF "/.claude/" "$P/.git/info/exclude" 2>/dev/null || echo "/.claude/" >> "$P/.git/info/exclude"
    fi
    rm -rf "$s"' "$ts" "$PROJ" \
    || die "tar into sandbox failed"
}
