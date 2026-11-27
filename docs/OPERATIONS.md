# Operations — Qwen cloud console

Keeping the SSH path alive and interpreting what it reports.

## Status files

`$RIG/status.txt` and `$RIG/status.json` are the source of truth for the Qwen agent and the
operator. They are rewritten every 15 seconds and on state transitions.

**Connected:**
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

**Waiting for approval:**
```
STATUS: AWAITING AUTH
APPROVE_URL: https://login.tailscale.com/a/...
URL_ISSUED_AT: YYYY-MM-DD HH:MM:SS
HOSTKEY_SHA256: SHA256:...
BACKEND: NeedsLogin
GENERATION: 2
UPTIME_S: 1234
...
```

`STATUS: ERROR` means config is invalid — read `ERROR:` and `logs/supervise.log`.

Rules for the Qwen agent:
- Read fresh before telling the operator anything. **Never hardcode an approval URL.**
- Approve `qwen-console`; URLs expire in 15 minutes and are reissued when older than 10 minutes.
- `GENERATION` / `UPTIME_S` distinguish a replaced console from a network problem.

## First action after any reboot / new generation

No init system or boot hook exists. The agent's first tool call must be:

```
start_process(command="bash ${ARENA_WORKSPACE:-/home/user}/.sshrig/boot.sh", name="qwen-console")
```

`boot.sh` installs if needed, records `ARENA_SANDBOX_GENERATION` changes in `logs/boot.log`, then
`exec`s the supervisor. The `/root/.bashrc` watchdog is a fallback for interactive human shells
only; non-interactive agent shells never read it.

## What the supervisor does

`supervise.sh` holds an `flock` for single-instance execution, then:

1. Loads `config.env` with defaults; invalid config goes into `status.txt` as `STATUS: ERROR`.
2. Installs the operator key into `/root/.ssh/authorized_keys`.
3. Ensures sshd is listening on both ports **and** that the host key actually served on :22
   matches `$RIG/hostkeys/ssh_host_ed25519_key.pub`; otherwise restarts sshd.
4. Keeps `tailscaled` alive with a rig-scoped socket and PID file in `run/`.
5. Reads `BackendState` / `AuthURL` from `tailscale status --json`; re-drives `tailscale up` after
   every daemon restart and refreshes approval URLs by age.
6. Publishes `status.txt` / `status.json`, rotates logs over 256 KB, and repeats every 15 seconds.

Liveness uses LISTEN sockets in `/proc/net/tcp` (`:0016` = 22, `:08AE` = 2222, state `0A`) plus
the served-host-key check — never `pgrep -f`, which matched the agent's own shell in review.

## When the connection drops (reboot / IP rotation)

### The 2-hour console lifecycle

**Observed behaviour: the console VM is killed after exactly 2 hours.** Its IP rotates and the SSH
session drops. This is a full instance replacement, not a network blip: every process dies, there
is no boot hook, and nothing comes back until the Qwen agent acts. Recovery is always the same —
send any message to the agent, whose first action must be `boot.sh`; then re-read `status.txt`
because the address may have changed. Do not reuse a cached `100.x.y.z` or approval URL.

`GENERATION` and `UPTIME_S` in `status.txt` show which generation you are in and how close you are
to the next rotation (about 7200 s). Because a drop every 2 hours is expected, connect into tmux so
shell state survives it: `ssh -t qwen-console 'tmux new -A -s main'`.

Three distinct causes; only one is an address problem:

1. **Process death (every console replacement, including the 2-hour cycle).** All processes die;
   there is no boot hook. The in-flight TCP session drops. Recovery: any message to the agent →
   `boot.sh`. Retry after ~20 s.
2. **Workspace loss (the "IP rotates" case).** If `hostkeys/` and `run/tailscale/` are gone, the
   node gets a new key → new `100.x.y.z` → and new host keys → `REMOTE HOST IDENTIFICATION HAS
   CHANGED`. Anchoring the rig under `$ARENA_WORKSPACE` is the fix. On a genuine host-key change,
   compare `HOSTKEY_SHA256` from fresh `status.txt`, then `ssh-keygen -R qwen-console`.
3. **Ordinary public egress IP rotation (not a console replacement).** The public IP can also
   change mid-session without a reboot. You never SSH to it; Tailscale dials out over 443 and
   re-registers. Do **not** treat this alone as a reboot signal or touch `known_hosts`.

Operator checklist:

| Symptom | Meaning | Action |
| --- | --- | --- |
| timeout / no route | console frozen or replaced | ping the agent; it runs `boot.sh`; retry ~20 s |
| drops at ~2-hour mark | scheduled VM kill / IP rotation | expected; ping the agent, it runs `boot.sh`; re-read `status.txt` for the new address |
| host-key warning | workspace really lost | verify `HOSTKEY_SHA256`, then `ssh-keygen -R qwen-console` |
| `Permission denied (publickey)` | sshd up, auth file wiped | supervisor re-copies the operator key; check status |
| works then drops once | frozen/thawed session | reconnect; use tmux; keepalive budget is 1800 s |

Stay inside tmux: `ssh -t qwen-console 'tmux new -A -s main'`. Client config with `HostKeyAlias`
and `ServerAliveInterval 15` is in [SETUP.md](SETUP.md#8-connect-your-machine).

## Logs

| Log | Contents |
| --- | --- |
| `$RIG/logs/boot.log` | Generation changes / reboot detection. |
| `$RIG/logs/supervise.log` | Supervisor events, tailnet transitions, restarts. |
| `$RIG/logs/sshd.log`, `tailscaled.log`, `tsup.log` | Daemon output, including login URL. |
| `$RIG/logs/watchdog.log` | Interactive-shell watchdog relaunches. |

Logs are capped at 256 KB each. Useful commands:

```bash
tail -50 "$RIG/logs/supervise.log"
grep -E 'ON TAILNET|AWAITING|REBOOT DETECTED' "$RIG/logs/"*.log | tail -20
"$RIG/vendor/tailscale" --socket="/tmp/tsrig-$(printf '%s' "$RIG" | md5sum | cut -c1-8).sock" status
```

## Common tasks

### Change the port or device name
Edit `config.env`, re-run `bash install.sh` (renders the new port), then restart via `boot.sh`.
Host keys are left alone, so the operator's `known_hosts` stays valid.

### Use an auth key
Create a one-off pre-approved tagged key, set `TS_AUTHKEY`, start `boot.sh`, then remove
`TS_AUTHKEY` from `config.env`. Keep `config.env` out of git.

### Run the regression checks
```bash
bash "$RIG/smoke-test.sh"
```

## Security reminders

- sshd binds only `127.0.0.1`; port 22/SSH_PORT are reached through the tailnet.
- Restrict tailnet ACLs to the operator identity; a default `*:*` tailnet gives every device root.
- Verify `HOSTKEY_SHA256` out-of-band; never use `StrictHostKeyChecking=no` on faith.
- Never commit `config.env`, generated configs, real keys, or runtime state.
