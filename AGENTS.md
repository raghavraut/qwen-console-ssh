# Qwen agent runbook — qwen-console-ssh

This is the authoritative, shortest-path instruction set for the **Qwen agent** operating in the
**Qwen cloud console**. Human-readable background is in [README.md](README.md); deeper detail is
in `docs/`.

## Goal

Keep a private SSH path into this Qwen cloud console alive so the operator can connect. The path
is `sshd` + userspace `tailscaled`, supervised by `supervise.sh`. The rig lives at
`/home/user/.sshrig` (referred to as `$RIG` below).

## First-time setup

Precondition: the operator's **public** key is at `$RIG/hostkeys/operator_ed25519.pub`. If it is
missing, copy `hostkeys/operator_ed25519.pub.example` to that path and ask the operator for their
key — do **not** invent a key and do **not** leave the placeholder in place.

```bash
RIG=/home/user/.sshrig
cd "$RIG"
bash install.sh
```

Then start the supervisor with the console's **long-lived process manager** (plain `bash` exits
when the tool call ends):

```
start_process(command="bash /home/user/.sshrig/supervise.sh", name="arena-rig")
```

Finally, read `cat $RIG/status.txt` and report it to the operator:
- `STATUS: ON TAILNET` → send them the `SSH_CMD` and `TAILNET_IP`.
- `STATUS: AWAITING AUTH` → send them the `APPROVE_URL` and note it expires in 15 minutes.

## After ANY Qwen cloud console reboot

Everything outside `/home/user` is wiped. Restore the console watchdog and restart the supervisor:

```bash
RIG=/home/user/.sshrig
start_process(command="bash /home/user/.sshrig/supervise.sh", name="arena-rig")
sed "s|__RIG__|$RIG|g" "$RIG/agent-bashrc.template" > /root/.bashrc
cat "$RIG/status.txt"
```

Report `status.txt` to the operator as above. Persisted state under `$RIG/run/tailscale` normally
rejoins the tailnet silently — a new approval URL should not be needed unless the node was
rejected or its state was lost.

## Reading status.txt

```
STATUS: ON TAILNET
TAILNET_IP: 100.x.y.z
SSH_CMD: ssh -i arena_rig_key root@100.x.y.z
PORTS: 22 and 2222
UPDATED: YYYY-MM-DD HH:MM:SS
```
or
```
STATUS: AWAITING AUTH
APPROVE_URL: https://login.tailscale.com/a/...
NOTE: open URL while logged in as the tailnet owner; expires in 15 min
```

The supervisor rewrites this file every 15 seconds and re-issues `tailscale up` every 3 minutes
while awaiting auth, so it always contains a fresh URL.

## Verification

```bash
cat $RIG/status.txt                       # expected status above
grep -E 'ON TAILNET|AWAITING' $RIG/logs/supervise.log | tail -5
/usr/sbin/sshd -t -f $RIG/etc/sshd_config # prints nothing on success
ssh -p 2222 root@127.0.0.1                # "Permission denied (publickey)" = auth-only works
```
Liveness must be judged by **listening sockets**, not process names — see
[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Never do these

- **Never hardcode an approval URL** into instructions — always read `status.txt` fresh.
- **Never use `pkill -f <name>` / `pgrep -f <name>`** for liveness or cleanup. The pattern can match
  your own shell, and `sshd` re-execs so its cmdline changes. Use `pkill -x` and socket checks.
- **Never write private keys into the console** or into the repo. The operator's keypair stays on
  their machine.
- **Never trust `pgrep` alone** to decide whether `sshd`/`tailscaled` is alive — check LISTEN
  sockets in `/proc/net/tcp` (`:0016` = 22, `:08AE` = 2222).
- **Never assume `ss`, systemd, or boot hooks exist** in this console — use absolute paths and
  `/proc/net/tcp`.
- **Never commit** `config.env`, generated configs, real keys, `run/`, `logs/`, or `vendor/`.

## If something is broken

Follow [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) and include the relevant lines from
`$RIG/logs/{supervise,sshd,tailscaled,tsup}.log` when asking the operator for help.
