#!/usr/bin/env bash
# push-agent-files.sh — install this repo's shared agent files into a running sbx sandbox's ~/.claude.
# RUN ON THE HOST. Installs: claude/CLAUDE.md, claude/statusline.sh (+ statusLine in settings.json),
# agents/ -> ~/.claude/agents, skills/ -> <clone>/.claude/skills (~/.claude/skills is a read-only mount in
# sandboxes; clone dir = workspace/<sandbox>, override with AGENT_PROJECT_DIR).
#
# Also registers the MCP servers listed in claude/mcp-servers.json (user scope; see sync-agent-files.sh).
#
# Usage: scripts/push-agent-files.sh [--dry-run] [--force] <sandbox-name>
#
# A file is copied only if its content differs and the host copy is NEWER than the sandbox copy
# (clock-skew corrected, tolerance AGENT_SYNC_TOLERANCE=2s). If the sandbox copy is newer it is
# skipped — pull first (pull-agent-files.sh) or use --force to overwrite anyway. Same date but different
# content is a conflict (skipped; --force: host wins). Nothing is deleted; overwritten sandbox files are
# backed up under ~/.claude/.cantonik-backup/<timestamp>/ in the sandbox.
set -euo pipefail
LOG_TAG=push-agent-files; MODE=push
. "$(dirname "${BASH_SOURCE[0]}")/lib-agent-files.sh"
agent_parse_args "$@"
agent_sync
