#!/usr/bin/env bash
# ensure-nix-daemon.sh — make sure the nix daemon is running inside a sandbox. RUN ON THE HOST.
# Works with any template/image version (it doesn't rely on the image's entrypoint, which sbx may not run).
# Also repairs the recursive BASH_ENV hook from older templates, including for future cold starts.
#
# Usage: scripts/ensure-nix-daemon.sh <sandbox-name>
set -euo pipefail
[ "$#" -eq 1 ] || { echo "usage: $0 <sandbox-name>" >&2; exit 1; }
SB="$1"
command -v sbx >/dev/null 2>&1 || { echo "ensure-nix-daemon: 'sbx' not found — run on the HOST." >&2; exit 1; }

sbx exec "$SB" /bin/sh -ec '
  # Do not enter Bash before the daemon is up. Old BASH_ENV hooks launch a Bash helper,
  # which sources the same hook again before reaching the daemon start.
  rc=/etc/sandbox-persistent.sh
  old="pgrep -x nix-daemon >/dev/null 2>&1 || nix-daemon-ensure >/dev/null 2>&1 </dev/null || true"
  if grep -Fqx "$old" "$rc" 2>/dev/null; then
    sudo -n sed -i "\#^$old\$#s/|| nix-daemon-ensure /|| BASH_ENV= nix-daemon-ensure /" "$rc"
  fi
  D=/nix/var/nix/profiles/default/bin/nix-daemon
  [ -x "$D" ] || { echo "no nix-daemon at $D — not a nix template?" >&2; exit 0; }
  if ! pgrep -x nix-daemon >/dev/null 2>&1; then
    sudo -n /bin/sh -c "rm -f /nix/var/nix/daemon-socket/socket; setsid nohup $D >>/var/log/nix-daemon.log 2>&1 </dev/null &" \
      || { echo "could not start nix-daemon via sudo" >&2; exit 1; }
  fi
  for _ in $(seq 1 30); do
    if [ -S /nix/var/nix/daemon-socket/socket ] && pgrep -x nix-daemon >/dev/null; then echo "nix-daemon running"; exit 0; fi
    sleep 0.5
  done
  echo "nix-daemon did not come up (see /var/log/nix-daemon.log)" >&2; exit 1'
