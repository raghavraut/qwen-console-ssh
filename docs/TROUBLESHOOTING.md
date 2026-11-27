# Troubleshooting — Qwen cloud console

Console-specific quirks, with the fixes already applied in the scripts. Read this before changing
the supervisor or sshd configuration.

## Console pitfalls (and how this rig handles them)

1. **PID 1 does not reap children.** Dead daemons linger as zombies. Note the precise reason the
   supervisor uses sockets: a zombie has an **empty `/proc/<pid>/cmdline`**, so `pgrep -f` does
   *not* match it — but `pgrep -x` *does*. Independently, `sshd` re-execs (its cmdline changes) and
   `pgrep -f` can match the agent's own diagnostic shell. So liveness is checked via LISTEN sockets
   in `/proc/net/tcp` (`:0016` = 22, `:08AE` = 2222, state `0A`), PID state in `/proc/<pid>/stat`,
   and the served host key.

2. **`pkill -f <name>` can kill your own shell** if the command line you are running contains
   `<name>`. Use `pkill -x <procname>` or tracked PID files.

3. **Reboots wipe `/usr`, `/etc`, `/root`; only the workspace persists.** The rig is therefore
   under `$ARENA_WORKSPACE/.sshrig` with a `/home/user/.sshrig` symlink. `install.sh` recreates
   packages and templates; `boot.sh` is the single recovery entrypoint.

4. **No init, systemd or boot hooks.** Nothing starts at boot. The Qwen agent's first action in
   every generation is `boot.sh`. The `/root/.bashrc` watchdog only helps an interactive human
   shell — non-interactive agent shells never read `.bashrc`, and scripts must be executable.

5. **File-writing tools may write to a mirror path** such as
   `/tmp/arena/tenants/<t>/sessions/<s>/workspace/...` that the live shell's `/home/user` does not
   see. Verify writes with `ls` in bash, or resolve the rig with `pwd -P`.

6. **Workspace snapshots strip raw private keys** and the platform archives the workspace. Only
   the operator's **public** key belongs here; keep `TS_AUTHKEY` out of `config.env` after the
   first boot.

7. **Tailscale login URLs expire in 15 minutes.** The supervisor reads `AuthURL` from
   `tailscale status --json` and reissues `tailscale up` when the URL is older than 10 minutes,
   regardless of whether an old `up` process is alive. Never hardcode a URL.

8. **`ss` may be absent and tool shells may have `HOME=/tmp` and odd `PATH`.** Use absolute paths,
   `/proc/net/tcp`, and explicit variables.

9. **The console VM is killed after exactly 2 hours and its IP rotates.** The SSH session drops at
   that point. This is a real instance replacement, so recovery is `boot.sh` plus a fresh read of
   `status.txt` — not a `known_hosts` edit.

10. **Ordinary public egress IP rotation is normal and is not a reboot.** It can change mid-session
    with continuous uptime. You never SSH to that IP; do not treat it as a failure signal.

## Diagnostics

```bash
RIG="${ARENA_WORKSPACE:-/home/user}/.sshrig"
cat "$RIG/status.txt"; cat "$RIG/status.json"
tail -50 "$RIG/logs/supervise.log"; cat "$RIG/logs/boot.log"
SOCK="/tmp/tsrig-$(printf '%s' "$RIG" | md5sum | cut -c1-8).sock"
"$RIG/vendor/tailscale" --socket="$SOCK" status --json
awk '$2 ~ /:0016$/ && $4 == "0A" { print "sshd listening on :22" }' /proc/net/tcp
```

## Symptoms and fixes

### SSH session dropped after a console replacement
Expected: the VM is killed on a 2-hour cycle (and may also be replaced earlier). All processes die
and there is no boot hook. Send any message to the Qwen agent; its first action must be `boot.sh`.
Retry after ~20 s and read `status.txt` again — the address may have changed. Do not delete
`known_hosts` unless the host-key warning appears.

### Connection dies at the 2-hour mark every time
That is the scheduled VM kill, not a fault in the rig. Expect the IP to rotate. The agent runs
`boot.sh` in the new generation; with the workspace intact the tailnet identity and host key are
preserved. If you get a host-key warning instead, the workspace was lost — compare
`HOSTKEY_SHA256` from fresh `status.txt` before removing the old entry. Work inside tmux so the
2-hour drop only costs the connection, not your shell state.

### `REMOTE HOST IDENTIFICATION HAS CHANGED`
The workspace (and therefore `hostkeys/`) was lost — this is the real "IP rotated" case. Get
`HOSTKEY_SHA256` from freshly-read `status.txt`, compare it with the warning, then:
```bash
ssh-keygen -R qwen-console
```
Never disable host-key checking. The new rig now lives in the persisted workspace so this should
only happen if that workspace itself was reset.

### Timeout / no route, but status was ON TAILNET
Console frozen or replaced. `GENERATION` and `UPTIME_S` in `status.txt` help distinguish. Cold-start
with `boot.sh`.

### `STATUS: AWAITING AUTH` with an old or empty URL
The supervisor now tracks URL age from `.last_up` and kills/relaunches the `up` process tracked in
`run/up.pid`. Wait up to 10 minutes for a refresh, or re-read `status.txt`. Confirm the device is
not rejected in the Tailscale admin console.

### `STATUS: ERROR`
`config.env` is invalid (e.g. non-numeric `SSH_PORT` or broken shell syntax). Fix it and restart
via `boot.sh`. The supervisor no longer spins forever publishing an empty URL.

### Foreign host key on :22 / cross-rig hijack
The supervisor compares the key served on :22 with `$RIG/hostkeys/ssh_host_ed25519_key.pub` and
restarts sshd on mismatch. The control socket is rig-scoped (`/tmp/tsrig-<hash>.sock`) so two rigs
cannot adopt each other's daemons. If you see a mismatch in `supervise.log`, `pkill -x sshd` and
re-run `boot.sh`.

### sshd says "no hostkeys available"
`HostKey` paths must match the absolute rig path and the rendered port from `install.sh`. Verify:
```bash
/usr/sbin/sshd -t -f "$RIG/etc/sshd_config"
```

### `Permission denied (publickey)` with the operator's key
Check that `/root/.ssh/authorized_keys` matches `hostkeys/operator_ed25519.pub`. The supervisor
re-copies it every start; restart via `boot.sh` if you replaced the key.

### Installer fails with `curl: command not found`
Fixed: the installer tries `curl`, then `wget`, then `python3`. If none exist, install one
(`apt-get install -y curl python3`) and retry.

### Installer prints a supervisor path that does not exist
Fixed: if the clone is outside the rig, `install.sh` copies its scripts/templates into `$RIG`
before rendering. Verify `ls "$RIG/boot.sh" "$RIG/supervise.sh"`.

### Peer cannot reach the tailnet IP
```bash
"$RIG/vendor/tailscale" --socket="$SOCK" status
```
If rejected, re-approve or use a one-off tagged auth key. To force a fresh identity:
```bash
rm -f "$RIG/run/tailscale/"*
# restart via boot.sh, then approve the device "qwen-console"
```
This changes the tailnet IP but not the SSH host fingerprint.

### Downloads or checksum mismatch
The tarball sha256 is pinned (`TS_SHA256` override required if you change `TS_VERSION`). A mismatch
aborts the install — do not bypass it; fetch again or update the pin deliberately.

## Retired approaches

Earlier versions used `bore.pub` and Cloudflare quick tunnels. Some networks block them and the
trial hostnames churn on every restart. Tailscale gives a stable name and keeps authorization in
the tailnet owner's hands. Old files, if present, may be moved aside and deleted.

## Still open (from review, not implemented here)

- **Vendor a static dropbear** in the workspace to remove the apt/network dependency for sshd at
  boot (current supervisor apt-installs `openssh-server` if missing).
- **Verify Tailscale SSH in userspace mode** end-to-end; if it works, delete sshd, host keys and
  `authorized_keys` from the design entirely.
- **Optional outbound heartbeat** (e.g. ntfy with a secret topic) on `ON TAILNET` / `AWAITING AUTH`
  / `REBOOT DETECTED` so the operator learns about recovery without polling.
