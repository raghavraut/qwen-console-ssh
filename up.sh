#!/usr/bin/env bash
# up.sh — the whole setup in one file: starts sshd (the SSH server) and
# tailscaled (Tailscale's background program), and publishes the current
# sign-in link if the console still needs approval.
# Safe to run again and again: a second run finds what is already working
# and only fixes what is broken. There is no separate install step, no
# settings templates, and no status files to go stale.
#
#   bash up.sh              start or repair, print the result, then finish
#   bash up.sh --loop       same, then keep checking every minute.
#                           The agent should run this form via start_process.
#
# Saved files live in $RIG (default: $ARENA_WORKSPACE/.sshrig):
#   hostkeys/   this machine's host key, plus your public key
#               -> the host key fingerprint stays the same across reboots
#   tsstate/    Tailscale's memory of this device
#               -> the console rejoins by itself, with no new approval
#   vendor/     the downloaded Tailscale programs
#   url.txt     the current sign-in link, if approval is still needed
set -u
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive

RIG="${RIG:-${ARENA_WORKSPACE:-/home/user}/.sshrig}"
PUB="${SSH_PORT:-2222}"
LABEL="${HOSTNAME_LABEL:-qwen-console}"
# Try this exact version first. If that download is no longer available, try
# `latest` next, so one missing download cannot stop a new console starting.
TSVERS="${TSVERS:-1.104.7 latest}"

need() { command -v "$1" >/dev/null 2>&1; }
needpkg() { need "$1" || { apt-get update -qq >/dev/null 2>&1 || true
  apt-get install -y -qq openssh-server openssh-client >/dev/null 2>&1
  need "$1" || { echo "FAIL: no $1 (apt broken)"; return 1; }; }; }
ok()  { echo "ok    $*"; }
bad() { echo "FAIL  $*"; FAILED=1; }
FAILED=0

mkdir -p "$RIG"/{hostkeys,tsstate,vendor,run} /run/sshd /root/.ssh
# Warn if no saved workspace is set. On this platform /home/user is a separate
# folder, not a link to the saved workspace, so anything saved there is lost
# when the console is replaced (and the host key fingerprint changes).
[ -n "${ARENA_WORKSPACE:-}" ] || echo "warn  ARENA_WORKSPACE unset; state may not survive a reboot"
needpkg sshd; needpkg ssh-keygen || exit 1

# --- keys -------------------------------------------------------------------
[ -f "$RIG/hostkeys/ssh_host_ed25519_key" ] ||
  ssh-keygen -q -t ed25519 -f "$RIG/hostkeys/ssh_host_ed25519_key" -N '' -C "$LABEL"
FP=$(ssh-keygen -lf "$RIG/hostkeys/ssh_host_ed25519_key.pub" 2>/dev/null | awk '{print $2}')
[ -n "$FP" ] || bad "no host key fingerprint"

OP="$RIG/hostkeys/operator_ed25519.pub"
# If the public key file is missing but a copy was passed in from outside
# (OPERATOR_PUBKEY_B64), save that copy. This is how a wiped setup gets its
# public key back.
if [ ! -s "$OP" ] && [ -n "${OPERATOR_PUBKEY_B64:-}" ]; then
  printf '%s\n' "$OPERATOR_PUBKEY_B64" | base64 -d > "$OP" 2>/dev/null
fi
if [ -s "$OP" ] && ssh-keygen -lf "$OP" >/dev/null 2>&1; then
  install -m 600 /dev/null /root/.ssh/authorized_keys
  cat "$OP" >> /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys
  ok "authorized_keys installed"
else
  bad "no valid operator pubkey at $OP"
fi

cat > "$RIG/etc_sshd_config" <<EOF
Port 22
Port $PUB
ListenAddress 127.0.0.1
HostKey $RIG/hostkeys/ssh_host_ed25519_key
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthorizedKeysFile /root/.ssh/authorized_keys
UsePAM no
UseDNS no
X11Forwarding no
PermitTunnel no
ClientAliveInterval 30
ClientAliveCountMax 60
PidFile $RIG/run/sshd.pid
Subsystem sftp /usr/lib/openssh/sftp-server
EOF

# --- startup lock -----------------------------------------------------------
# Two runs can start at once (the agent's foreground run plus a supervised
# loop). Without a guard both would see no daemon and start a second
# tailscaled on the same saved folder, which can corrupt it.
LOCK="$RIG/.start.lock"
if mkdir "$LOCK" 2>/dev/null; then
  trap 'rm -rf "$LOCK"' EXIT
  GOT=1
elif [ $(( $(date +%s) - $(stat -c %Y "$LOCK" 2>/dev/null || echo 0) )) -gt 120 ]; then
  rm -rf "$LOCK"; mkdir "$LOCK" && { trap 'rm -rf "$LOCK"' EXIT; GOT=1; }  # leftover from a killed run
else
  GOT=0
fi
if [ "$GOT" = 0 ]; then
  # Another run is starting right now. Report and stop - do NOT wait and
  # re-enter the script: that recursed and started dozens of daemons in testing.
  echo "busy  another up.sh holds $LOCK; its result will appear in $RIG/url.txt"
  exit 0
fi

# --- tailscale --------------------------------------------------------------
if [ ! -x "$RIG/vendor/tailscaled" ]; then
  get() { if need curl; then curl -fsSL -o /tmp/ts.tgz "$1"
          elif need wget; then wget -qO /tmp/ts.tgz "$1"
          elif need python3; then python3 -c 'import sys,urllib.request;urllib.request.urlretrieve(sys.argv[1],sys.argv[2])' "$1" /tmp/ts.tgz
          else echo "FAIL  no curl/wget/python3"; return 1; fi; }
  for V in $TSVERS; do
    U="https://pkgs.tailscale.com/stable/tailscale_${V}_amd64.tgz"
    get "$U" && tar -xzf /tmp/ts.tgz -C /tmp \
      && cp "/tmp/tailscale_${V}_amd64/"{tailscale,tailscaled} "$RIG/vendor/" \
      && chmod +x "$RIG/vendor/"* && rm -rf /tmp/ts.tgz "/tmp/tailscale_${V}_amd64" \
      && ok "vendored tailscale $V" && break
    rm -f /tmp/ts.tgz; echo "warn  tailscale $V unavailable, trying next"
  done
fi
[ -x "$RIG/vendor/tailscaled" ] || bad "no tailscaled"
# Each saved folder gets one fixed socket path. (A socket is the file a
# running program uses to receive commands.) A later run checks that path and
# uses the daemon already behind it, instead of starting a second one.
SOCK="/tmp/ts-$(printf '%s' "$RIG" | md5sum | cut -c1-8).sock"
TS="$RIG/vendor/tailscaled"
# NOTE: `tailscale` has no --timeout flag (rc=2 "flag provided but not defined"),
# so passing it made every probe report a healthy daemon as dead.
alive() { timeout 5 "$RIG/vendor/tailscale" --socket="$1" status --json >/dev/null 2>&1; }
# Start one for OUR saved folder only. Scanning every /tmp/ts-*.sock would let a
# second setup drive a different daemon and re-point that device at this one -
# two devices, two names, churn.
#
# A shared socket is NOT proof of a single daemon: two tailscaled writing one
# saved folder both answer through the same path, so alive() looks perfectly
# healthy while that state is being corrupted. Count by process, not by file.
daemons() {   # live (non-zombie) tailscaled pids using this saved folder
  for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] || continue
    a0=$(tr '\0' '\n' < "$d/cmdline" 2>/dev/null | sed -n 1p)
    case "$a0" in */tailscaled) ;; *) continue ;; esac
    grep -q -- "--statedir=$RIG/tsstate" "$d/cmdline" 2>/dev/null || continue
    [ "$(awk '{print $3}' "$d/stat" 2>/dev/null)" = Z ] || printf '%s\n' "${d#/proc/}"
  done
}
if [ "$(daemons | wc -l)" -gt 1 ]; then
  echo "warn  $(daemons | wc -l) tailscaled share $RIG/tsstate, collapsing to the oldest"
  for dup in $(daemons | tail -n +2); do kill -9 "$dup" 2>/dev/null; done
  sleep 2
fi
if [ "$(daemons | wc -l)" -gt 0 ] && ! alive "$SOCK"; then
  echo "warn  a daemon exists but none answers our socket; replacing it"
  for dup in $(daemons); do kill -9 "$dup" 2>/dev/null; done
  sleep 2
fi
if [ ! -S "$SOCK" ] || ! alive "$SOCK"; then
  rm -f "$SOCK"          # a leftover file with nothing behind it proves nothing
  "$TS" --tun=userspace-networking \
    --statedir="$RIG/tsstate" --socket="$SOCK" >>"$RIG/vendor/tailscaled.log" 2>&1 &
fi
for i in $(seq 1 30); do [ -S "$SOCK" ] && break; sleep 1; done
[ -S "$SOCK" ] || bad "tailscaled socket"

# --- sshd -------------------------------------------------------------------
# sshd starts a fresh copy for each connection by itself, so one running
# copy is enough and it does not need to be restarted on a loop. Restart
# it only if it is serving a different machine key than ours.
SERV=$(ssh-keyscan -T 3 -t ed25519 -p 22 127.0.0.1 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')
if [ "$SERV" != "$FP" ]; then
  pkill -x sshd 2>/dev/null; sleep 1
  /usr/sbin/sshd -f "$RIG/etc_sshd_config" -E "$RIG/vendor/sshd.log" || bad "sshd bind"
  ok "sshd on 22/$PUB"
else
  ok "sshd already serving, key matches"
fi

ts() { "$RIG/vendor/tailscale" --socket="$SOCK" "$@"; }
url() { ts status --json 2>/dev/null | sed -n 's/.*"AuthURL": "\([^"]*\)".*/\1/p'; }
login() {
  # Asking Tailscale to sign in makes a new sign-in link every time, so reuse
  # the current link while it still works and this machine is still waiting
  # for approval. Only ask for a new one if there is no link, or the wait ended.
  # Starting as a brand-new device (--reset) forgets the old device identity
  # and needs a fresh approval, so do that only when REJOIN_RESET is set.
  # Normally the machine rejoins by itself using its saved memory in tsstate/.
  [ -n "${REJOIN_RESET:-}" ] && RESET="--reset" || RESET=""
  u=$(url); be=$(ts status --json 2>/dev/null | sed -n 's/.*"BackendState": "\([^"]*\)".*/\1/p')
  # An empty link here means the earlier attempt failed, so ask again
  # rather than publishing a blank link.
  if [ -z "$u" ] || [ "$be" != "NeedsLogin" ]; then
    ts up --hostname="$LABEL" $RESET >>"$RIG/vendor/tsup.log" 2>&1 & sleep 8; u=$(url)
    # The command-line read can come back empty if the daemon was still coming
    # up. `tailscale up` prints the link and the daemon logs it, so check both.
    [ -n "$u" ] || u=$(grep -ohE 'https://login\.tailscale\.com/a/[a-z0-9]+' "$RIG"/vendor/tsup.log "$RIG"/vendor/tailscaled.log 2>/dev/null | tail -1)
  fi
  printf '%s\n' "$u" > "$RIG/url.txt"; date +%s > "$RIG/.url_age"
}
IP=$(ts ip -4 2>/dev/null | head -1)
if [ -n "$IP" ]; then
  rm -f "$RIG/url.txt"; ok "ON TAILNET $IP"
else
  login
  bad "NEEDS AUTH — $(cat "$RIG/url.txt")"
fi

cat <<EOF

  target      qwen-console (its name in your tailnet) or tailnet IP
  hostkey     $FP
  ports       22, $PUB  (this machine only)
  saved in    $RIG
  log         $RIG/vendor/tailscaled.log
EOF
[ "$FAILED" -eq 0 ] && echo "  STATUS: ON TAILNET" || echo "  STATUS: ACTION NEEDED (see FAIL lines)"

if [ "${1:-}" = "--loop" ]; then
  while :; do sleep 60
    # sshd: only act if the listener stopped serving our key
    [ "$(ssh-keyscan -T 3 -t ed25519 -p 22 127.0.0.1 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')" = "$FP" ] \
      || { pkill -x sshd 2>/dev/null; sleep 1; /usr/sbin/sshd -f "$RIG/etc_sshd_config" -E "$RIG/vendor/sshd.log"; }
    [ "$(daemons | wc -l)" -gt 1 ] && { for dup in $(daemons | tail -n +2); do kill -9 "$dup" 2>/dev/null; done; sleep 2; }
    alive "$SOCK" || { for dup in $(daemons); do kill -9 "$dup" 2>/dev/null; done; rm -f "$SOCK"; "$TS" --tun=userspace-networking --statedir="$RIG/tsstate" --socket="$SOCK" >>"$RIG/vendor/tailscaled.log" 2>&1 & }
    # Ask for a new sign-in link only when the current one is close to
    # expiring, not every minute.
    if [ -n "$(ts ip -4 2>/dev/null | head -1)" ]; then
      rm -f "$RIG/url.txt"
    elif [ $(( $(date +%s) - $(cat "$RIG/.url_age" 2>/dev/null || echo 0) )) -gt 540 ]; then
      login
    fi
  done
fi
exit "$FAILED"
