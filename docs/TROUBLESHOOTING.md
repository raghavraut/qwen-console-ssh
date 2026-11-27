# Troubleshooting — Qwen cloud console

Console-specific quirks learned the hard way, with the fixes already applied in the scripts. Read
this before changing the supervisor or sshd configuration.

## Qwen cloud console pitfalls (and how this rig handles them)

1. **PID 1 does not reap children.** Dead `sshd`/`tailscaled` processes linger as zombies, and
   `pgrep -x sshd` or `pgrep -f` can match a zombie and report "alive". Liveness must be checked
   via LISTEN sockets in `/proc/net/tcp` (`:0016` = 22, `:08AE` = 2222, state `0A`). The supervisor
   uses this method — do not replace it with `pgrep`.

2. **sshd re-execs itself.** After starting, its command line becomes
   `sshd: /usr/sbin/sshd -D [listener]...`. Any `pkill`/`pgrep` pattern matching `-f config` finds
   nothing, so old daemons can survive a "cleanup" and keep squatting the port.

3. **`pkill -f <name>` can kill your own shell** if the command line you are running contains
   `<name>`. Use `pkill -x <procname>` instead.

4. **File-writing tools may write to a mirror path** such as
   `/tmp/arena/tenants/<t>/sessions/<s>/workspace/...` that the live shell's `/home/user` cannot
   see. After writing a file, verify with `ls /home/user/...` in bash; if it is missing, copy it
   from the mirror. Prefer bash heredocs for critical config.

5. **Workspace snapshots strip raw private keys** (even base64), and viewers may refuse to present
   them. This design deliberately needs no key delivery into the console: the operator's keypair
   already exists on their own machine. Only the public key enters the console.

6. **Tailscale login URLs expire in 15 minutes.** The supervisor re-issues `tailscale up` every
   3 minutes and refreshes `status.txt`, so never hardcode a URL into instructions — always read
   `status.txt` fresh.

7. **Console reboots wipe `/usr`, `/etc`, and `/root`.** Packages, `/root/.bashrc`, and `/run/sshd`
   are recreated by `install.sh`, `supervise.sh`, and `agent-bashrc.template`. Only `/home/user`
   persists (vendored binaries, state, keys).

8. **No init, systemd, or boot hooks in this console.** Nothing starts automatically at boot.
   Recovery triggers are the Qwen agent's first action or any console command (via the watchdog in
   `/root/.bashrc`).

9. **`ss` may be absent and tool shells may have `HOME=/tmp` and an odd `PATH`.** Use
   `/proc/net/tcp`, absolute paths, and explicit variables instead of relying on those tools.

## Diagnostics

Start here:

```bash
RIG=/home/user/.sshrig
cat "$RIG/status.txt"
tail -50 "$RIG/logs/supervise.log"
"$RIG/vendor/tailscale" --socket=/tmp/arena-rig/tailscaled.sock status
awk '$2 ~ /:0016$/ && $4 == "0A" { print "sshd listening on :22" }' /proc/net/tcp
```

## Symptoms and fixes

### `tailscaled` exits immediately
The control socket path must be short enough for a Unix socket (`sun_path` is ~108 bytes). The
supervisor uses `/tmp/arena-rig/tailscaled.sock`. Do not move it deeper into the workspace.

### sshd says "no hostkeys available"
The `HostKey` paths in `etc/sshd_config` must match the absolute rig path (rendered from
`__RIG__` in the template). Re-run `install.sh` to regenerate the config, then verify:

```bash
/usr/sbin/sshd -t -f "$RIG/etc/sshd_config"
```

### Connection fails with "Permission denied" using the operator's key
Check that `/root/.ssh/authorized_keys` matches `hostkeys/operator_ed25519.pub`:

```bash
diff "$RIG/hostkeys/operator_ed25519.pub" /root/.ssh/authorized_keys
```

The supervisor copies this file on every start. If the operator key was replaced, restart the
supervisor.

### Peer cannot reach the tailnet IP
In the console:

```bash
"$RIG/vendor/tailscale" --socket=/tmp/arena-rig/tailscaled.sock status
```

If the device shows as rejected or removed on the tailnet, re-approve it or switch to
`TS_AUTHKEY`. To force a fresh identity:

```bash
rm -f "$RIG/run/tailscale/"*
# restart the supervisor, then approve the new device (internal name "arena-rig")
```

Deleting this state yields a new tailnet IP/identity; the SSH host fingerprint is unaffected
because host keys are stored separately in `hostkeys/`.

### Approval URL has expired
Wait for the supervisor's next 3-minute re-issue, then read `status.txt` again. Do not reuse an
old URL.

### Host key warning when connecting
If the console workspace was ever lost or reset, new host keys were generated and the operator
must remove the old `known_hosts` entry before connecting. The fingerprint is stable only while
`hostkeys/ssh_host_*` persists.

## Retired approaches

Earlier versions of this console rig used `bore.pub` tunnels and Cloudflare quick tunnels. They
were retired because some networks block them and Cloudflare trial hostnames churn on every
restart. Tailscale gives the console a stable address and keeps authorization in the tailnet
owner's hands. Old files, if present, may be moved aside (for example to `ssh-remote.disabled`)
and deleted.
