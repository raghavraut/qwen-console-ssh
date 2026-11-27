# Qwen agent runbook — qwen-console-ssh

Authoritative, shortest-path instructions for the **Qwen agent** in the **Qwen cloud console**.
Human-readable background: [README.md](README.md). Deeper detail: `docs/`.

## First action in EVERY generation (before anything else)

The console has no init system and no boot hook. On a fresh or replaced console, nothing is
running until you act. `boot.sh` is the one idempotent recovery command; run it first:

```
start_process(command="bash ${ARENA_WORKSPACE:-/home/user}/.sshrig/boot.sh", name="qwen-console")
```

If the rig does not exist yet, clone `https://github.com/raghavraut/qwen-console-ssh.git` into
`${ARENA_WORKSPACE:-/home/user}/.sshrig` first. Then read status and report it:

```bash
cat "${ARENA_WORKSPACE:-/home/user}/.sshrig/status.txt"
```

- `STATUS: ON TAILNET` → send the operator `CONNECT_TARGET` / `SSH_CMD` and `HOSTKEY_SHA256`.
- `STATUS: AWAITING AUTH` → send `APPROVE_URL` and note it expires in 15 minutes.
- `STATUS: ERROR` → read `ERROR:` and `logs/supervise.log`; fix the config, do not guess.

`boot.sh` installs if needed, records `ARENA_SANDBOX_GENERATION` changes in `logs/boot.log`, then
becomes the supervisor via `exec bash supervise.sh`.

## First-time setup

Precondition: operator public key at `$RIG/hostkeys/operator_ed25519.pub` (copy the `.example`,
replace the placeholder). Never invent a key; never leave the placeholder; never write a private
key into the console.

```bash
RIG="${ARENA_WORKSPACE:-/home/user}/.sshrig"
git clone https://github.com/raghavraut/qwen-console-ssh.git "$RIG"
# put the operator's public key in "$RIG/hostkeys/operator_ed25519.pub"
cd "$RIG" && bash install.sh
```

Then run the "first action" command above. The installer creates the rig in the **persisted**
workspace, a `/home/user/.sshrig` symlink for compatibility, executable scripts, pinned
Tailscale binaries, and renders the sshd config with the configured port.

## Reading status.txt / status.json

```
STATUS: ON TAILNET
TAILNET_IP: 100.x.y.z
DNS_NAME: qwen-console.<tailnet>.ts.net
CONNECT_TARGET: qwen-console.<tailnet>.ts.net
SSH_CMD: ssh -i arena_rig_key root@qwen-console.<tailnet>.ts.net
HOSTKEY_SHA256: SHA256:...
PORTS: 22 and 2222
BACKEND: Running
GENERATION: 2
UPTIME_S: 1234
UPDATED: YYYY-MM-DD HH:MM:SS
```
or
```
STATUS: AWAITING AUTH
APPROVE_URL: https://login.tailscale.com/a/...
URL_ISSUED_AT: YYYY-MM-DD HH:MM:SS
HOSTKEY_SHA256: SHA256:...
BACKEND: NeedsLogin
...
```

The supervisor rewrites these every 15 seconds and re-issues `tailscale up` when the URL is older
than 10 minutes, so it always contains a fresh URL. `status.json` mirrors the same fields.

## Verification

```bash
cat $RIG/status.txt; cat $RIG/status.json
grep -E 'ON TAILNET|AWAITING|REBOOT DETECTED' $RIG/logs/*.log | tail -10
/usr/sbin/sshd -t -f $RIG/etc/sshd_config          # no output = valid
ssh -p "${SSH_PORT:-2222}" root@127.0.0.1          # "Permission denied (publickey)" = auth-only
tail -c 512 "$RIG/hostkeys/ssh_host_ed25519_key.pub"  # compare with HOSTKEY_SHA256 in status
```
Liveness is checked via LISTEN sockets in `/proc/net/tcp` and the served host key, never process
names. See [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Never do these

- **Never hardcode an approval URL** — read `status.txt` fresh; URLs expire in 15 minutes.
- **Never use `pgrep -f` / `pkill -f`** — the pattern matches your own shell and `sshd` re-execs.
  Use PID files, `/proc/<pid>/stat`, `pkill -x`, and socket checks.
- **Expect a full console replacement after exactly 2 hours.** The VM is killed, its IP rotates and
  the SSH session drops. After every replacement, run `boot.sh` as your first action and re-read
  `status.txt` — do not reuse a previously cached tailnet IP or approval URL.
- **Never treat ordinary public egress IP rotation as a reboot.** It changes without a console
  replacement; you never SSH to that address.
- **Never write private keys into the console or repo**, and never tell the operator to use
  `StrictHostKeyChecking=no`. Verify `HOSTKEY_SHA256` out-of-band instead.
- **Never assume `ss`, systemd or boot hooks exist** — use absolute paths and `/proc/net/tcp`.
- **Never commit** `config.env`, generated configs, real keys, `run/`, `logs/`, or `vendor/`.
- **Never leave a long-lived `TS_AUTHKEY` in `config.env`** — use a one-off tagged key, then remove it.

## If the SSH session drops

1. `ssh` timeout → console was frozen/replaced. Send any message to the agent; first action is
   `boot.sh`. Retry after ~20 s. Do not touch `known_hosts`.
2. Host-key warning → workspace really was lost. Compare `HOSTKEY_SHA256` from fresh
   `status.txt`, then `ssh-keygen -R qwen-console` and reconnect.
3. `Permission denied (publickey)` → sshd is up but `authorized_keys` was wiped; the supervisor
   re-copies it. Check `status.txt`.

Full procedure: [docs/OPERATIONS.md](docs/OPERATIONS.md#when-the-connection-drops-reboot--ip-rotation).

## If something else is broken

Follow [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) and include lines from
`$RIG/logs/{boot,supervise,sshd,tailscaled,tsup}.log` when asking the operator for help.
