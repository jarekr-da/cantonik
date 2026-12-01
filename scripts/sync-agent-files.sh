#!/usr/bin/env bash
# sync-agent-files.sh — two-way sync of agent files between this repo and a running sbx sandbox.
# RUN ON THE HOST. Per file, the NEWER side wins: sandbox-newer files are pulled into the repo,
# host-newer files are pushed into the sandbox. (See pull-/push-agent-files.sh for the one-way variants.)
#
# Usage: scripts/sync-agent-files.sh [--dry-run] [--force] <sandbox-name>
#
# MCP servers are synced too: claude/mcp-servers.json <-> the sandbox's user-scope `mcpServers` (only that key of
# ~/.claude.json). New sandbox-only servers are pulled into the repo file (skipped if they hold literal secrets);
# a differing entry is a conflict (no per-entry dates) unless --force. Never deletes.
#
# Same date but different content = conflict: skipped and listed, exit status 2 (--force: host wins).
# A host file with uncommitted git changes is never overwritten by a pull (reported as a conflict).
# Nothing is deleted; overwritten files are backed up (host: workspace/.agent-backup/<ts>/,
# sandbox: ~/.claude/.cantonik-backup/<ts>/). Dates are clock-skew corrected, tolerance AGENT_SYNC_TOLERANCE=2s.
set -euo pipefail
LOG_TAG=sync-agent-files; MODE=sync
. "$(dirname "${BASH_SOURCE[0]}")/lib-agent-files.sh"
agent_parse_args "$@"
agent_sync
