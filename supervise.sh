#!/usr/bin/env bash
# qwen-console-ssh supervisor: keeps sshd + tailscaled alive, drives Tailscale
# login from the daemon's own state, and publishes status.txt / status.json.
#
# Run via boot.sh and the console's long-lived process manager. Idempotent and
# single-instance (flock). See AGENTS.md and docs/OPERATIONS.md.
set -u
RIG="$(cd "$(dirname "$0")" && pwd -P)"

fatal() {
  mkdir -p "$RIG/logs"
  echo "[$(date -u '+%F %T')] FATAL: $*" | tee -a "$RIG/logs/supervise.log" >&2
  { echo "STATUS: ERROR"; echo "ERROR: $*"; echo "UPDATED: $(date -u '+%F %T')"; } > "$RIG/status.txt"
  exit 1
}

# Every knob has a default; a missing/partial config.env must fail loudly (W6).
[ -f "$RIG/config.env" ] || cp "$RIG/config.env.example" "$RIG/config.env" || fatal "cannot create config.env"
# shellcheck disable=SC1090
. "$RIG/config.env" || fatal "config.env is not valid shell"
SSH_PORT="${SSH_PORT:-2222}"
HOSTNAME_LABEL="${HOSTNAME_LABEL:-arena-rig}"
TS_EXTRA_ARGS="${TS_EXTRA_ARGS:-}"
case "$SSH_PORT" in ''|*[!0-9]*) fatal "SSH_PORT must be numeric";; esac

LOG="$RIG/logs"; RUN="$RIG/run"; TB="$RIG/vendor"
mkdir -p "$LOG" "$RUN/tailscale" /run/sshd /root/.ssh
# Rig-scoped socket: two rigs cannot silently share one tailscaled (W3).
SOCK="/tmp/tsrig-$(printf '%s' "$RIG" | md5sum | cut -c1-8).sock"
[ -n "${TS_AUTHKEY:-}" ] && export TS_AUTHKEY

exec 9>"$RIG/.lock"; flock -n 9 || { echo "supervisor already running"; exit 0; }
echo $$ > "$RUN/supervise.pid"

say() { echo "[$(date -u '+%F %T')] $*" | tee -a "$LOG/supervise.log"; }
hex() { printf '%04X' "$1"; }
port_listen() { awk -v p=":$(hex "$1")" '$2 ~ (p "$") && $4 == "0A" { f=1 } END { exit !f }' /proc/net/tcp; }

# PID + /proc state, never `pgrep -f` (W14: -f matches our own shell).
alive() {
  local p st
  p=$(cat "$1" 2>/dev/null) || return 1
  case "$p" in ''|*[!0-9]*) return 1;; esac
  [ -d "/proc/$p" ] || return 1
  st=$(awk '{print $3}' "/proc/$p/stat" 2>/dev/null) || return 1
  [ "$st" != "Z" ]
}

ts() { "$TB/tailscale" --socket="$SOCK" "$@"; }
ts_json() { ts status --json 2>/dev/null; }
json_get() {
  local key="$1"
  if command -v python3 >/dev/null 2>&1; then
    ts_json | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
v = d.get('$key', '')
print(v if isinstance(v, str) else '')
"
  else
    ts_json | grep -o "\"$key\": \"[^\"]*\"" | head -1 | cut -d'"' -f4
  fi
}
backend() { local s; s=$(json_get BackendState); echo "${s:-Unknown}"; }
auth_url() { json_get AuthURL; }
tailnet_ip() { ts ip -4 2>/dev/null | head -1; }
dns_name() {
  command -v python3 >/dev/null 2>&1 || return 0
  ts_json | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
self_ = d.get('Self') or {}
print(self_.get('DNSName', '') or '')
"
}
host_fp() {
  local pub="$RIG/hostkeys/ssh_host_ed25519_key.pub"
  ssh-keygen -lf "$pub" 2>/dev/null | awk '{print $2}'
}
# The daemon, not process-name heuristics, decides whether login is needed (W5).
drive_login() {
  [ "$(backend)" = "Running" ] && return 0
  if alive "$RUN/up.pid"; then kill "$(cat "$RUN/up.pid")" 2>/dev/null || true; fi
  ( ts up --hostname="$HOSTNAME_LABEL" $TS_EXTRA_ARGS >>"$LOG/tsup.log" 2>&1 & echo $! > "$RUN/up.pid" )
  date +%s > "$RIG/.last_up"
}
start_sshd() {
  /usr/sbin/sshd -f "$RIG/etc/sshd_config" -E "$LOG/sshd.log" || return 1
  sleep 1
}
identity_ok() {
  command -v ssh-keyscan >/dev/null 2>&1 || return 0
  local serving want
  serving=$(ssh-keyscan -T 3 -t ed25519 -p 22 127.0.0.1 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')
  want=$(host_fp)
  [ -n "$serving" ] && [ -n "$want" ] && [ "$serving" = "$want" ]
}
ensure_sshd() {
  if port_listen 22 && port_listen "$SSH_PORT" && identity_ok; then return 0; fi
  if ! identity_ok; then
    say "foreign or missing host key on :22 — restarting sshd"
    pkill -x sshd 2>/dev/null || true
    sleep 1
  fi
  start_sshd && say "sshd serving :22 :$SSH_PORT" || say "ERROR: sshd failed to bind"
}
start_tailscaled() {
  rm -f "$SOCK"
  "$TB/tailscaled" --tun=userspace-networking --statedir="$RIG/run/tailscale" \
    --socket="$SOCK" --port=41641 >>"$LOG/tailscaled.log" 2>&1 &
  echo $! > "$RUN/tailscaled.pid"
  for i in $(seq 1 30); do [ -S "$SOCK" ] && break; sleep 1; done
  [ -S "$SOCK" ]
}
ensure_tailscaled() {
  if alive "$RUN/tailscaled.pid"; then return 0; fi
  if [ -S "$SOCK" ] && ts_json >/dev/null 2>&1; then
    pgrep -x tailscaled | head -1 > "$RUN/tailscaled.pid" || true
    say "tailscaled adopted via existing socket"
  elif start_tailscaled; then
    say "tailscaled started"
  else
    say "ERROR: tailscaled failed to start"
    return 1
  fi
  drive_login
}
rotate_logs() {
  local f sz
  for f in "$LOG"/*.log; do
    [ -f "$f" ] || continue
    sz=$(wc -c < "$f")
    [ "$sz" -gt 262144 ] || continue
    tail -c 262144 "$f" > "$f.new" && mv "$f.new" "$f"
  done
}

publish_json() {
  command -v python3 >/dev/null 2>&1 || return 0
  SJ_STATUS="$1" SJ_IP="$2" SJ_DNS="$3" SJ_TARGET="$4" SJ_FP="$5" \
  SJ_BACKEND="$6" SJ_GENERATION="$7" SJ_UPTIME="$8" SJ_URL="$9" \
  SJ_UPDATED="${10}" SJ_SSH_PORT="$SSH_PORT" python3 - <<'PY' > "$RIG/status.json.new"
import json, os
keys = ["STATUS", "IP", "DNS", "TARGET", "FP", "BACKEND", "GENERATION",
        "UPTIME", "URL", "UPDATED", "SSH_PORT"]
print(json.dumps({k.lower(): os.environ.get("SJ_" + k, "") for k in keys}, indent=2))
PY
  mv "$RIG/status.json.new" "$RIG/status.json"
}

publish() {
  local ip url dns target fp state_label gen upt now last age issued updated
  ip=$(tailnet_ip)
  url=$(auth_url)
  dns=$(dns_name)
  fp=$(host_fp)
  gen="${ARENA_SANDBOX_GENERATION:-unknown}"
  upt=$(awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 0)
  now=$(date +%s); last=$(cat "$RIG/.last_up" 2>/dev/null || echo 0)
  age=$((now - last))
  updated=$(date -u '+%F %T')
  issued=$(date -u -d "@$last" '+%F %T' 2>/dev/null || echo "$last")

  if [ -n "$ip" ]; then
    rm -f "$RIG/.auth_logged"
    target="${dns:-$ip}"
    state_label="ON TAILNET"
    { echo "STATUS: $state_label"
      echo "TAILNET_IP: $ip"
      [ -n "$dns" ] && echo "DNS_NAME: $dns"
      echo "CONNECT_TARGET: $target"
      echo "SSH_CMD: ssh -i arena_rig_key root@$target"
      echo "HOSTKEY_SHA256: $fp"
      echo "PORTS: 22 and $SSH_PORT"
      echo "BACKEND: $(backend)"
      echo "GENERATION: $gen"
      echo "UPTIME_S: $upt"
      echo "UPDATED: $updated"; } > "$RIG/status.txt"
    grep -q "ON TAILNET: $ip" "$LOG/supervise.log" 2>/dev/null || say "ON TAILNET: $ip"
  else
    # Refresh by age from the daemon, regardless of whether an old `up` lives (W4).
    if [ "$age" -gt 600 ]; then
      drive_login
      say "re-issued tailscale up (fresh URL in status.txt)"
    fi
    state_label="AWAITING AUTH"
    { echo "STATUS: $state_label"
      echo "APPROVE_URL: ${url:-(no url yet)}"
      echo "URL_ISSUED_AT: $issued"
      echo "HOSTKEY_SHA256: $fp"
      echo "BACKEND: $(backend)"
      echo "GENERATION: $gen"
      echo "UPTIME_S: $upt"
      echo "NOTE: open URL while logged in as the tailnet owner; it expires in 15 min"
      echo "UPDATED: $updated"; } > "$RIG/status.txt"
    [ -f "$RIG/.auth_logged" ] || { say "AWAITING AUTH ${url:-(no url yet)}"; : > "$RIG/.auth_logged"; }
  fi
  publish_json "$state_label" "$ip" "$dns" "${target:-}" "$fp" \
    "$(backend)" "$gen" "$upt" "${url:-}" "$updated"
}

command -v sshd >/dev/null 2>&1 || {
  apt-get update -qq || fatal "cannot reach apt to install openssh-server"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server || fatal "cannot install openssh-server"
}
cp -f "$RIG/hostkeys/operator_ed25519.pub" /root/.ssh/authorized_keys || fatal "cannot install operator key"
chmod 700 /root/.ssh; chmod 600 /root/.ssh/authorized_keys

ensure_sshd
ensure_tailscaled
drive_login
publish

while true; do
  sleep 15
  rotate_logs
  ensure_sshd
  ensure_tailscaled
  publish
done
