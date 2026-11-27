#!/usr/bin/env bash
# qwen-console-ssh — one-shot installer for a fresh Qwen cloud console (run as root).
#
# Creates host keys, vendors Tailscale, installs sshd config and the console
# watchdog, and prints the command used to start the supervisor. Idempotent:
# re-running it will not overwrite keys, config, or vendored binaries.
#
# See docs/SETUP.md for prerequisites and the full walkthrough.
set -eu

RIG="${RIG:-/home/user/.sshrig}"
cd "$(dirname "$0")"
[ -d "$RIG" ] || {
  echo "ERROR: rig directory $RIG does not exist. Create it first: mkdir -p $RIG" >&2
  exit 1
}

mkdir -p "$RIG"/{etc,hostkeys,logs,run/tailscale,vendor} \
         /run/sshd /tmp/arena-rig /root/.ssh

# --- host keys (persist across reboots; give the console a stable identity) ---
if [ ! -f "$RIG/hostkeys/ssh_host_ed25519_key" ]; then
  ssh-keygen -q -t ed25519 -f "$RIG/hostkeys/ssh_host_ed25519_key" -N '' -C arena-rig
  ssh-keygen -q -t rsa -b 4096 -f "$RIG/hostkeys/ssh_host_rsa_key" -N '' -C arena-rig
fi

# --- operator key: must be a real key, never the committed placeholder ---
KEYFILE="$RIG/hostkeys/operator_ed25519.pub"
if ! grep -q '^ssh-ed25519 ' "$KEYFILE" 2>/dev/null; then
  echo "ERROR: no operator public key found at $KEYFILE" >&2
  echo "Copy hostkeys/operator_ed25519.pub.example to $KEYFILE and replace" >&2
  echo "the placeholder with your own public key (see docs/SETUP.md)." >&2
  exit 1
fi
if grep -q 'REPLACE_WITH_YOUR_PUBLIC_KEY' "$KEYFILE"; then
  echo "ERROR: $KEYFILE still contains the example placeholder." >&2
  echo "Replace it with your own SSH public key before installing." >&2
  exit 1
fi

# --- vendor Tailscale (userspace binaries; no root network caps needed) ---
if [ ! -x "$RIG/vendor/tailscaled" ]; then
  V="${TS_VERSION:-1.104.7}"
  curl -fsSL -o /tmp/ts.tgz "https://pkgs.tailscale.com/stable/tailscale_${V}_amd64.tgz"
  tar -xzf /tmp/ts.tgz -C /tmp
  cp "/tmp/tailscale_${V}_amd64/"{tailscale,tailscaled} "$RIG/vendor/"
  rm -rf /tmp/ts.tgz "/tmp/tailscale_${V}_amd64"
  chmod +x "$RIG/vendor/"*
fi

# --- sshd ---
if ! command -v sshd >/dev/null 2>&1; then
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server
fi

# --- config + rendered templates ---
[ -f "$RIG/config.env" ] || cp config.env.example "$RIG/config.env"
sed "s|__RIG__|$RIG|g" etc/sshd_config.template > "$RIG/etc/sshd_config"
sed "s|__RIG__|$RIG|g" agent-bashrc.template > /root/.bashrc

echo "installed. Start the supervisor with your long-lived process manager:"
echo "  bash $RIG/supervise.sh"
echo "Then read $RIG/status.txt for the tailnet IP or approval URL."
