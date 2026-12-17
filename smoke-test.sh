#!/usr/bin/env bash
# Checks that run offline, for the problems this setup actually hit in real use.
# Needs no network, no Tailscale account, and no administrator rights.
set -u
cd "$(dirname "$0")"
FAIL=0
ok()  { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; FAIL=1; }
chk() { if grep -qE "$2" "$1"; then ok "$3"; else bad "$3"; fi; }
neg() { if grep -qE "$2" "$1"; then bad "$3"; else ok "$3"; fi; }

for f in up.sh boot.sh AGENTS.md; do
  case "$f" in *.sh) bash -n "$f" 2>/dev/null && ok "syntax: $f" || bad "syntax: $f";; *) ok "present: $f";; esac
done

# A missing ssh-keygen must never be reported as a bad public key.
chk up.sh 'needpkg ssh-keygen' "missing program is named, not blamed on the key"
chk up.sh 'FAIL: no \$1 \(apt broken\)' "apt failure is surfaced explicitly"

# The socket file is left behind when the program dies, so its presence proves nothing.
chk up.sh 'alive\(\)' "checks the running program itself, not just its leftover file"
chk up.sh '^if \[ ! -S "\$SOCK" \] \|\| ! alive "\$SOCK"' "reusing a running copy requires proof it answers, not just a file"

# If the exact version download is gone, try the latest version next.
chk up.sh 'TSVERS=.*latest' "Tailscale version has a fallback"
chk up.sh 'python3 -c' "downloader falls back to python3 (fresh consoles lack curl/wget)"

# One fixed socket path per saved folder.
chk up.sh 'md5sum \| cut -c1-8' "socket path is fixed, not made from a process number"

# --reset discards the node identity and forces re-approval.
chk up.sh 'REJOIN_RESET' "--reset is opt-in, not the default"
neg up.sh 'ts up [^&]*--reset[^"]*\$RESET' "unconditional --reset removed"

# Background programs can be stopped when a one-off agent message ends on this platform.
chk up.sh '^if \[ "\$\{1:-\}" = "--loop" \]' "keep-running mode exists for start_process"
chk AGENTS.md 'start_process' "instructions require start_process"
neg AGENTS.md '^\s*(nohup|setsid)' "instructions do not use background shortcuts"

# Placeholder key must never authenticate anyone.
chk hostkeys/operator_ed25519.pub.example 'REPLACE_WITH_YOUR_PUBLIC_KEY' "example key is a placeholder"
chk up.sh 'OPERATOR_PUBKEY_B64' "public key can be supplied again after a wipe"

# Nothing private may be tracked.
for pat in 'hostkeys/ssh_host_\*' 'hostkeys/operator_ed25519.pub' 'tsstate/'; do
  chk .gitignore "$pat" "gitignored: $pat"
done
if grep -qE 'BEGIN OPENSSH PRIVATE KEY|BEGIN RSA PRIVATE KEY' up.sh AGENTS.md README.md 2>/dev/null; then
  bad "private key material referenced in tracked files"
else
  ok "no private key material in tracked files"
fi

# a leftover socket file proves nothing; neither should a second concurrent run
if grep -qE '\.start\.lock|flock' up.sh; then ok "startup is serialised (no double tailscaled)"; else bad "no lock: concurrent runs can both spawn tailscaled on tsstate"; fi

# `tailscale up` prints the sign-in link; discarding it loses the only fallback
if grep -qE 'ts up [^&]*/dev/null' up.sh; then bad "tailscale up output discarded - printed URL lost"; else ok "tailscale up output kept for URL fallback"; fi

# `tailscale` has no --timeout flag; passing it makes every liveness probe fail
if grep -qE 'tailscale" --socket="\$1" --timeout' up.sh; then bad "alive() passes an unsupported --timeout flag"; else ok "alive() uses a supported probe"; fi

# /proc cmdline is NUL-delimited: head -1 returns the whole line, not argv0
if grep -qE 'head -1 "\$d/cmdline"' up.sh; then bad "argv0 read with head -1 on a NUL-delimited file"; else ok "argv0 read from the first NUL field"; fi

[ "$FAIL" -eq 0 ] && { echo "ALL CHECKS PASSED"; exit 0; } || { echo "SMOKE TEST FAILED"; exit 1; }
