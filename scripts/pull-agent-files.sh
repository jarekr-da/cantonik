#!/usr/bin/env bash
# pull-agent-files.sh — bring agent-file edits made INSIDE a sandbox (~/.claude) back into this repo.
# RUN ON THE HOST.
#
# Usage: scripts/pull-agent-files.sh [--dry-run] [--force] <sandbox-name>
#
# A file is copied to the repo only if its content differs and the sandbox copy is NEWER (clock-skew
# corrected, tolerance AGENT_SYNC_TOLERANCE=2s). Files that exist only in the sandbox are added.
# Skipped: host copy newer (--force overrides), same date but different content (--force: sandbox wins),
# host copy has uncommitted git changes (never overridden). Nothing is deleted; overwritten host files
# are backed up under workspace/.agent-backup/<timestamp>/. Review and commit the result yourself.
set -euo pipefail
LOG_TAG=pull-agent-files; MODE=pull
. "$(dirname "${BASH_SOURCE[0]}")/lib-agent-files.sh"
agent_parse_args "$@"
agent_sync
