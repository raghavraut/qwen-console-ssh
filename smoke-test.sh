#!/usr/bin/env bash
# Fast, offline checks for the failure modes the review caught (W7/W8/W18...).
# Runs locally and in CI; needs no network, no Tailscale account, no root.
set -u
cd "$(dirname "$0")"
FAIL=0
ok() { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; FAIL=1; }

for f in install.sh supervise.sh boot.sh smoke-test.sh agent-bashrc.template; do
  if bash -n "$f" 2>/dev/null; then ok "syntax: $f"; else bad "syntax: $f"; fi
done

if grep -q 'REPLACE_WITH_YOUR_PUBLIC_KEY' install.sh && \
   grep -q 'REPLACE_WITH_YOUR_PUBLIC_KEY' hostkeys/operator_ed25519.pub.example; then
  ok "placeholder guard and example present"
else
  bad "placeholder guard/example missing"
fi

if grep -q 'python3 -c' install.sh && grep -q 'command -v wget' install.sh; then
  ok "downloader fallback present"
else
  bad "downloader fallback missing"
fi

if grep -q 'e56693ff74a64f2591b7e819c280635a100aae1ddfb0ef058fcd052b7cd8d16c' install.sh; then
  ok "Tailscale tarball sha256 pinned"
else
  bad "Tailscale tarball sha256 not pinned"
fi

tmp=$(mktemp -d)
sed -e "s|__RIG__|$tmp|g" -e 's|__SSH_PORT__|2222|g' etc/sshd_config.template > "$tmp/sshd_config"
for needle in 'ListenAddress 127.0.0.1' 'Port 2222' 'X11Forwarding no' \
              'ClientAliveCountMax 60' "HostKey $tmp/hostkeys/ssh_host_ed25519_key"; do
  grep -qF "$needle" "$tmp/sshd_config" && ok "rendered sshd_config: $needle" || bad "rendered sshd_config missing: $needle"
done
sed "s|__RIG__|$tmp|g" agent-bashrc.template > "$tmp/bashrc"
grep -q 'boot.sh' "$tmp/bashrc" && ok "watchdog calls boot.sh" || bad "watchdog does not call boot.sh"
grep -q 'supervise.pid' "$tmp/bashrc" && ok "watchdog uses PID file, not pgrep -f" || bad "watchdog lacks PID check"
rm -rf "$tmp"

if grep -hE '^[[:space:]]*[^#]' supervise.sh agent-bashrc.template | grep -q 'pgrep -f'; then
  bad "pgrep -f still present"
else
  ok "no pgrep -f in supervisor/watchdog"
fi

[ "$FAIL" -eq 0 ] && echo "ALL CHECKS PASSED" || echo "SMOKE TEST FAILED"
exit "$FAIL"
