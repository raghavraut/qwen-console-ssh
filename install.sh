#!/usr/bin/env bash
# qwen-console-ssh — one-shot installer for a Qwen cloud console (run as root).
#
# Installs into the PERSISTED workspace ($ARENA_WORKSPACE/.sshrig), not into a
# path that disappears on reboot. If called from a clone elsewhere, the source
# files are copied into the rig first so the printed start command always works.
# Idempotent: existing keys, config and binaries are left alone.
# See docs/SETUP.md for the full walkthrough.
set -eu

SRC="$(cd "$(dirname "$0")" && pwd -P)"
WS="${ARENA_WORKSPACE:-/home/user}"
RIG="${RIG:-$WS/.sshrig}"
mkdir -p "$RIG"
RIG="$(cd "$RIG" && pwd -P)"

# --- make sure the rig is self-contained, even if cloned elsewhere (W8) ---
if [ "$SRC" != "$RIG" ]; then
  for f in install.sh supervise.sh boot.sh smoke-test.sh agent-bashrc.template \
           config.env.example README.md AGENTS.md .gitignore; do
    [ -f "$SRC/$f" ] && cp -f "$SRC/$f" "$RIG/$f"
  done
  mkdir -p "$RIG/etc" "$RIG/hostkeys" "$RIG/docs"
  [ -f "$SRC/etc/sshd_config.template" ] && cp -f "$SRC/etc/sshd_config.template" "$RIG/etc/"
  [ -f "$SRC/hostkeys/operator_ed25519.pub.example" ] && cp -f "$SRC/hostkeys/operator_ed25519.pub.example" "$RIG/hostkeys/"
  for f in "$SRC"/docs/*.md; do [ -f "$f" ] && cp -f "$f" "$RIG/docs/"; done
fi

mkdir -p "$RIG"/{etc,hostkeys,logs,run/tailscale,vendor} /run/sshd /root/.ssh

# Keep the documented /home/user path working via a symlink to the persisted rig.
mkdir -p /home/user
if [ ! -e /home/user/.sshrig ] && [ ! -L /home/user/.sshrig ]; then
  ln -s "$RIG" /home/user/.sshrig
fi

# The console watchdog checks -x, so scripts must be executable (W2).
chmod +x "$RIG"/*.sh 2>/dev/null || true

# --- host keys: stable fingerprint across reboots ---
if [ ! -f "$RIG/hostkeys/ssh_host_ed25519_key" ]; then
  ssh-keygen -q -t ed25519 -f "$RIG/hostkeys/ssh_host_ed25519_key" -N '' -C qwen-console
  ssh-keygen -q -t rsa -b 4096 -f "$RIG/hostkeys/ssh_host_rsa_key" -N '' -C qwen-console
fi
if [ ! -f "$RIG/hostkeys/ssh_host_ed25519_key.pub" ]; then
  ssh-keygen -y -f "$RIG/hostkeys/ssh_host_ed25519_key" > "$RIG/hostkeys/ssh_host_ed25519_key.pub"
fi

# --- operator public key: no placeholder, must be a parseable public key ---
KEYFILE="$RIG/hostkeys/operator_ed25519.pub"
if [ ! -s "$KEYFILE" ]; then
  echo "ERROR: no operator public key at $KEYFILE" >&2
  echo "Copy hostkeys/operator_ed25519.pub.example there and replace the placeholder." >&2
  exit 1
fi
if grep -q 'REPLACE_WITH_YOUR_PUBLIC_KEY' "$KEYFILE"; then
  echo "ERROR: $KEYFILE still contains the example placeholder." >&2
  exit 1
fi
if ! ssh-keygen -lf "$KEYFILE" >/dev/null 2>&1; then
  echo "ERROR: $KEYFILE is not a valid public key line." >&2
  exit 1
fi

# --- config with defaults, so a missing/partial file cannot break startup (W6) ---
[ -f "$RIG/config.env" ] || cp "$RIG/config.env.example" "$RIG/config.env"
set -a
# shellcheck disable=SC1090
. "$RIG/config.env"
set +a
SSH_PORT="${SSH_PORT:-2222}"
HOSTNAME_LABEL="${HOSTNAME_LABEL:-arena-rig}"
TS_EXTRA_ARGS="${TS_EXTRA_ARGS:-}"
case "$SSH_PORT" in ''|*[!0-9]*) echo "ERROR: SSH_PORT must be numeric" >&2; exit 1;; esac

# --- downloader fallback for a genuinely fresh console (W7) ---
fetch() {
  url="$1"; out="$2"
  if command -v curl >/dev/null 2>&1; then curl -fsSL -o "$out" "$url"
  elif command -v wget >/dev/null 2>&1; then wget -qO "$out" "$url"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys,urllib.request; urllib.request.urlretrieve(sys.argv[1], sys.argv[2])' "$url" "$out"
  else
    echo "ERROR: need curl, wget or python3 to fetch Tailscale" >&2
    exit 1
  fi
}

# --- vendor Tailscale with a pinned checksum (W10) ---
V="${TS_VERSION:-1.104.7}"
DEFAULT_V=1.104.7
DEFAULT_SHA=e56693ff74a64f2591b7e819c280635a100aae1ddfb0ef058fcd052b7cd8d16c
if [ "$V" != "$DEFAULT_V" ] && [ -z "${TS_SHA256:-}" ]; then
  echo "ERROR: set TS_SHA256 when overriding TS_VERSION" >&2
  exit 1
fi
TS_SHA256="${TS_SHA256:-$DEFAULT_SHA}"
if [ ! -x "$RIG/vendor/tailscaled" ]; then
  fetch "https://pkgs.tailscale.com/stable/tailscale_${V}_amd64.tgz" /tmp/qwen-ts.tgz
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$TS_SHA256  /tmp/qwen-ts.tgz" | sha256sum -c -
  elif command -v python3 >/dev/null 2>&1; then
    got=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' /tmp/qwen-ts.tgz)
    [ "$got" = "$TS_SHA256" ] || { echo "ERROR: Tailscale tarball checksum mismatch" >&2; exit 1; }
  else
    echo "WARN: no sha256 tool available; skipping checksum verification" >&2
  fi
  tar -xzf /tmp/qwen-ts.tgz -C /tmp
  cp "/tmp/tailscale_${V}_amd64/"{tailscale,tailscaled} "$RIG/vendor/"
  rm -rf /tmp/qwen-ts.tgz "/tmp/tailscale_${V}_amd64"
  chmod +x "$RIG/vendor/"*
fi

# --- sshd ---
if ! command -v sshd >/dev/null 2>&1; then
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server
fi

# --- render templates only when they change (W18) ---
render() {
  sed -e "s|__RIG__|$RIG|g" -e "s|__SSH_PORT__|$SSH_PORT|g" "$1" > "$2.new"
  if ! cmp -s "$2.new" "$2"; then mv "$2.new" "$2"; else rm -f "$2.new"; fi
}
render "$RIG/etc/sshd_config.template" "$RIG/etc/sshd_config"
render "$RIG/agent-bashrc.template" /root/.bashrc
/usr/sbin/sshd -t -f "$RIG/etc/sshd_config"

echo "installed into $RIG"
echo "Start with the long-lived process manager: bash $RIG/boot.sh"
echo "Then read $RIG/status.txt for the tailnet address or approval URL."
