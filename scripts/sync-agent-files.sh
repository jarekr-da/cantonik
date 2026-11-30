#!/usr/bin/env bash
# sync-agent-files.sh — install cantonik's shared agent files into a running sbx sandbox's ~/.claude.
# RUN ON THE HOST. Safe to re-run: it overwrites the same files (use it to update a live sandbox).
#
# Usage: scripts/sync-agent-files.sh <sandbox-name>
#
# Installs:  claude/CLAUDE.md -> ~/.claude/CLAUDE.md
#            agents/          -> ~/.claude/agents/
#            skills/          -> ~/.claude/skills/
set -euo pipefail

[ "$#" -eq 1 ] || { echo "usage: $0 <sandbox-name>" >&2; exit 1; }
SANDBOX="$1"
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v sbx >/dev/null 2>&1 || { echo "sync-agent-files: 'sbx' not found — run on the HOST." >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp "$BASE_DIR/claude/CLAUDE.md" "$STAGE/CLAUDE.md"
cp -R "$BASE_DIR/agents" "$STAGE/agents"
cp -R "$BASE_DIR/skills" "$STAGE/skills"

# tar over stdin: no mounts needed, works in clone mode. $HOME is expanded inside the sandbox.
tar -C "$STAGE" -cf - . | sbx exec -i "$SANDBOX" bash -c 'mkdir -p "$HOME/.claude" && tar -xf - -C "$HOME/.claude"'
echo "[sync-agent-files] installed CLAUDE.md, agents/, skills/ into '$SANDBOX':~/.claude"
