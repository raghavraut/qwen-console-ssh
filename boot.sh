#!/usr/bin/env bash
# qwen-console-ssh — single recovery entrypoint (P0 fix for the reboot story).
#
# One idempotent command restores the rig in any console generation:
#   start_process(command="bash $ARENA_WORKSPACE/.sshrig/boot.sh", name="arena-rig")
# It installs if needed, records generation changes, then becomes the supervisor.
set -eu

WS="${ARENA_WORKSPACE:-/home/user}"
RIG="${RIG:-$WS/.sshrig}"

if [ ! -f "$RIG/install.sh" ]; then
  mkdir -p "$(dirname "$RIG")"
  git clone --depth 1 https://github.com/raghavraut/qwen-console-ssh "$RIG"
fi

cd "$RIG"
bash install.sh

mkdir -p logs
gen="${ARENA_SANDBOX_GENERATION:-unknown}"
if [ "$(cat .last_gen 2>/dev/null || true)" != "$gen" ]; then
  echo "$gen" > .last_gen
  echo "[$(date -u '+%F %T')] REBOOT DETECTED gen=$gen" >> logs/boot.log
fi

exec bash supervise.sh
