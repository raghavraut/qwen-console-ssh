#!/usr/bin/env bash
# qwen-console-ssh supervisor: keeps sshd + tailscaled alive, manages tailnet login,
# and publishes status.txt for agents and operators to read.
#
# Run with a long-lived process manager, not plain bash. Idempotent and
# single-instance (flock), so it is safe to start at any time.
# See AGENTS.md and docs/OPERATIONS.md for the operating model.
set -u
RIG="$(cd "$(dirname "$0")" && pwd)"
. "$RIG/config.env"
LOG="$RIG/logs"; SOCK=/tmp/arena-rig/tailscaled.sock; TB="$RIG/vendor"
mkdir -p "$LOG" "$RIG/run/tailscale" /run/sshd /root/.ssh /tmp/arena-rig
exec 9>"$RIG/.lock"; flock -n 9 || { echo "supervisor already running"; exit 0; }
say() { echo "[$(date -u '+%F %T')] $*" | tee -a "$LOG/supervise.log"; }
# zombie-proof liveness: check LISTEN sockets in /proc/net/tcp (0016=:22, 08AE=:2222)
port_listen() { awk -v p=":$1" '$2 ~ (p "$") && $4 == "0A" { f=1 } END { exit !f }' /proc/net/tcp; }
ts()  { "$TB/tailscale" --socket="$SOCK" "$@"; }

# --- 1. sshd ---
command -v sshd >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server; }
cp -f "$RIG/hostkeys/operator_ed25519.pub" /root/.ssh/authorized_keys
chmod 700 /root/.ssh; chmod 600 /root/.ssh/authorized_keys
port_listen 0016 || {
  /usr/sbin/sshd -f "$RIG/etc/sshd_config" -E "$LOG/sshd.log"
  sleep 1; port_listen 0016 && say "sshd started on :22 :$SSH_PORT" || say "ERROR: sshd failed to bind"
}
# --- 2. tailscaled (userspace networking) ---
pgrep -f "tailscaled --tun=userspace" >/dev/null || {
  rm -f "$SOCK"
  "$TB/tailscaled" --tun=userspace-networking --statedir="$RIG/run/tailscale" \
    --socket="$SOCK" --port=41641 >>"$LOG/tailscaled.log" 2>&1 &
  for i in $(seq 1 30); do [ -S "$SOCK" ] && break; sleep 1; done
  say "tailscaled is up (socket ready)"
}
# --- 3. ensure logged in ---
need_up() { ! ts status >/dev/null 2>&1; }
try_up() {
  [ -n "${TS_AUTHKEY:-}" ] && export TS_AUTHKEY
  ( ts up --hostname="$HOSTNAME_LABEL" $TS_EXTRA_ARGS >>"$LOG/tsup.log" 2>&1 & )
  date +%s > "$RIG/.last_up"
}
need_up && try_up
publish() {
  local IP URL
  IP=$(ts ip -4 2>/dev/null | head -1)
  if [ -n "$IP" ]; then
    rm -f "$RIG/.auth_logged"
    { echo "STATUS: ON TAILNET"; echo "TAILNET_IP: $IP"
      echo "SSH_CMD: ssh -i arena_rig_key root@$IP"; echo "PORTS: 22 and $SSH_PORT"
      echo "UPDATED: $(date -u '+%F %T')"; } > "$RIG/status.txt"
    grep -q "ON TAILNET: $IP" "$LOG/supervise.log" 2>/dev/null || say "ON TAILNET: $IP"
  else
    URL=$(grep -oE 'https://login\.tailscale\.com/a/[A-Za-z0-9]+' "$LOG/tsup.log" 2>/dev/null | tail -1)
    { echo "STATUS: AWAITING AUTH"; echo "APPROVE_URL: $URL"
      echo "NOTE: open URL while logged in as the tailnet owner; expires in 15 min"; } > "$RIG/status.txt"
    [ -f "$RIG/.auth_logged" ] || { say "AWAITING AUTH ${URL:-(no url yet)}"; : > "$RIG/.auth_logged"; }
    # login attempt died (e.g. URL expired)? retry every 3 min
    local last; last=$(cat "$RIG/.last_up" 2>/dev/null || echo 0)
    if ! pgrep -f "tailscale --socket=$SOCK up" >/dev/null && [ $(( $(date +%s) - last )) -gt 180 ]; then
      try_up; say "re-issued tailscale up (fresh URL in status.txt)"
    fi
  fi
}
publish
# --- 4. supervisory loop ---
while true; do
  sleep 15
  publish
  port_listen 0016 || { /usr/sbin/sshd -f "$RIG/etc/sshd_config" -E "$LOG/sshd.log"; sleep 1; port_listen 0016 && say "sshd restarted"; }
  pgrep -f "tailscaled --tun=userspace" >/dev/null || { rm -f "$SOCK"; "$TB/tailscaled" --tun=userspace-networking --statedir="$RIG/run/tailscale" --socket="$SOCK" --port=41641 >>"$LOG/tailscaled.log" 2>&1 & say "tailscaled restarted"; }
done
