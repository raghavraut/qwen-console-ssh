# Operations — Qwen cloud console

How to keep the SSH path into this console running and interpret what it reports.

## The status file

`$RIG/status.txt` is the single source of truth for the Qwen agent and the operator. The supervisor
rewrites it every 15 seconds.

**Connected:**
```
STATUS: ON TAILNET
TAILNET_IP: 100.x.y.z
SSH_CMD: ssh -i arena_rig_key root@100.x.y.z
PORTS: 22 and 2222
UPDATED: YYYY-MM-DD HH:MM:SS
```

**Waiting for approval:**
```
STATUS: AWAITING AUTH
APPROVE_URL: https://login.tailscale.com/a/...
NOTE: open URL while logged in as the tailnet owner; expires in 15 min
```

Rules for the Qwen agent:
- Read it fresh before telling the operator anything. **Never hardcode an approval URL.**
- `AWAITING AUTH` is normal on first setup or if the node was rejected; `ON TAILNET` is the goal.
- Persisted state under `run/tailscale` normally re-joins silently after a console reboot.

## After a Qwen cloud console reboot

Everything outside `/home/user` is wiped. The workspace (keys, Tailscale state, vendored binaries)
survives. Recovery:

```bash
RIG=/home/user/.sshrig
start_process(command="bash /home/user/.sshrig/supervise.sh", name="arena-rig")
sed "s|__RIG__|$RIG|g" "$RIG/agent-bashrc.template" > /root/.bashrc
cat "$RIG/status.txt"
```

The first line restarts the supervisor; the second restores the console prompt and its watchdog.
The Qwen agent's first action after a reboot should perform these steps. If a human opens the
console, the watchdog in `/root/.bashrc` tries to relaunch the supervisor automatically.

## What the supervisor does

`supervise.sh` acquires an `flock` so only one instance runs, then:

1. Ensures `sshd` is installed and `/root/.ssh/authorized_keys` matches the operator public key.
2. Starts `sshd` if nothing is listening on port 22.
3. Starts `tailscaled` in userspace-networking mode with its socket at
   `/tmp/arena-rig/tailscaled.sock`.
4. Runs `tailscale up` with the configured hostname and optional auth key.
5. Loops: every 15 seconds it refreshes `status.txt` and restarts dead services; while awaiting
   auth it re-issues `tailscale up` every 3 minutes for a fresh URL.

It is idempotent and safe to start even if already running.

### Liveness checks

Because PID 1 does not reap child processes in this console, `pgrep` can report a zombie as
"alive". The supervisor therefore checks **listening sockets** in `/proc/net/tcp`:

- `:0016` = port 22
- `:08AE` = port 2222
- state `0A` = `LISTEN`

Use the same method when verifying manually:

```bash
awk '$2 ~ /:0016$/ && $4 == "0A" { print "sshd listening on :22" }' /proc/net/tcp
```

## Logs

| Log | Contents |
| --- | --- |
| `$RIG/logs/supervise.log` | Supervisor events: service starts, tailnet state changes, restarts. |
| `$RIG/logs/sshd.log` | sshd daemon log. |
| `$RIG/logs/tailscaled.log` | tailscaled output. |
| `$RIG/logs/tsup.log` | `tailscale up` output, including the login URL. |
| `$RIG/logs/watchdog.log` | Console watchdog relaunches. |

Useful commands:

```bash
tail -f "$RIG/logs/supervise.log"
grep -E 'ON TAILNET|AWAITING' "$RIG/logs/supervise.log" | tail -10
"$RIG/vendor/tailscale" --socket=/tmp/arena-rig/tailscaled.sock status
"$RIG/vendor/tailscale" --socket=/tmp/arena-rig/tailscaled.sock ip -4
```

## Common tasks

### See the current tailnet state
```bash
cat "$RIG/status.txt"
```

### Confirm SSH is reachable locally in the console
```bash
ssh -p 2222 root@127.0.0.1
# Expected: "Permission denied (publickey)" — proves auth-only sshd is listening.
```

### Change the device name or port
Edit `config.env`, then restart the supervisor so `tailscale up` is re-run. Changing the host key
is not recommended — it changes the fingerprint the operator has already trusted.

### Use a reusable auth key
Create one at <https://login.tailscale.com/admin/settings/keys>, set `TS_AUTHKEY` in `config.env`,
and restart the supervisor. The console will rejoin without manual approval. Keep `config.env`
out of git.

### Stop the supervisor
Stop it through the same process manager used to start it. The console watchdog may relaunch it on
the next command; remove the watchdog line from `/root/.bashrc` if you need a true stop (it returns
on the next reboot).

## Security reminders

- Only public keys are stored in the console; private keys stay on the operator's machine.
- Password and keyboard-interactive SSH auth are disabled.
- There is no publicly reachable port — access is governed by the tailnet.
- Do not commit `config.env`, generated configs, real keys, or runtime state.
