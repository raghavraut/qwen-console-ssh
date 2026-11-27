# Setup — Qwen cloud console

This takes the Qwen cloud console from fresh to a working SSH connection. Run console commands as
`root`. The rig directory is `/home/user/.sshrig` (called `$RIG` below).

## Prerequisites

- The Qwen cloud console (Debian/Ubuntu based) with `apt`, `curl`, and `tar` available.
- Outbound connectivity to `pkgs.tailscale.com` and Tailscale's DERP relays (TCP/443).
- A Tailscale account (tailnet) that you control.
- An SSH keypair on the operator's own machine — the private key stays there.

## 1. Create the operator keypair (on your machine)

```bash
ssh-keygen -t ed25519 -f arena_rig_key -C "operator@qwen-console"
```

This produces `arena_rig_key` (private — keep it safe, never upload it) and
`arena_rig_key.pub` (public — this is what goes into the console).

## 2. Clone the repo into the Qwen cloud console and supply the public key

```bash
RIG=/home/user/.sshrig
git clone https://github.com/raghavraut/qwen-console-ssh.git "$RIG"
cd "$RIG"
cp hostkeys/operator_ed25519.pub.example hostkeys/operator_ed25519.pub
# Replace the placeholder line with the contents of arena_rig_key.pub, e.g.:
#   printf '%s\n' 'ssh-ed25519 AAAAC3Nza... operator@qwen-console' > hostkeys/operator_ed25519.pub
```

The installer refuses to continue while `REPLACE_WITH_YOUR_PUBLIC_KEY` is present, so the example
key cannot be shipped by accident.

## 3. Configure (optional)

```bash
cp config.env.example "$RIG/config.env"
```

| Variable | Meaning | Default |
| --- | --- | --- |
| `MODE` | Connection mode. Currently `tailscale`. | `tailscale` |
| `SSH_PORT` | Secondary sshd port alongside 22. | `2222` |
| `HOSTNAME_LABEL` | Name the console shows in Tailscale. | `arena-rig` |
| `TS_AUTHKEY` | Optional reusable Tailscale auth key for zero-touch login. | empty |
| `TS_EXTRA_ARGS` | Extra arguments passed to `tailscale up`. | empty |

For zero-touch approval, create a reusable auth key at
<https://login.tailscale.com/admin/settings/keys> and set `TS_AUTHKEY=tskey-...` in `config.env`.
`config.env` is gitignored because it may contain a secret — never commit it.

## 4. Run the installer (Qwen agent)

```bash
cd "$RIG"
bash install.sh
```

The installer:
- creates directories and persistent host keys (ed25519 + RSA);
- downloads and vendors the Tailscale binaries (version `1.104.7` by default, override with
  `TS_VERSION`);
- installs `openssh-server` if needed;
- renders `etc/sshd_config` and `/root/.bashrc` from templates with absolute paths;
- prints the command used to start the supervisor.

It is idempotent — re-running will not overwrite existing keys, config, or binaries.

## 5. Start the supervisor (Qwen agent)

Use the console's long-lived process manager. Plain `bash` exits as soon as the tool call ends.

```
start_process(command="bash /home/user/.sshrig/supervise.sh", name="arena-rig")
```

The supervisor brings up `sshd` and `tailscaled`, initiates the Tailscale login, and writes
`$RIG/status.txt`.

## 6. Authenticate the console device

```bash
cat "$RIG/status.txt"
```

### `STATUS: AWAITING AUTH`

Open the `APPROVE_URL` in a browser logged in as the tailnet owner and approve the device
(internal name `arena-rig`). The URL expires after 15 minutes; the supervisor re-issues
`tailscale up` every 3 minutes while waiting, so re-read `status.txt` if it has expired.

### `STATUS: ON TAILNET`

The console is already logged in — skip to connecting. With `TS_AUTHKEY` set, this should happen
without manual approval.

## 7. Connect (from your machine)

```bash
ssh -i arena_rig_key root@<TAILNET_IP>
```

The IP is the `TAILNET_IP` line in `status.txt`. Ports 22 and 2222 are both available.

## Verify

```bash
# in the Qwen cloud console
/usr/sbin/sshd -t -f "$RIG/etc/sshd_config"             # no output = valid config
grep -E 'ON TAILNET|AWAITING' "$RIG/logs/supervise.log" | tail -5
ssh -p 2222 root@127.0.0.1                              # "Permission denied (publickey)" is correct
```

A local `Permission denied (publickey)` confirms sshd is running and accepting only key-based
auth. The real connection comes in over the tailnet IP.

## Next steps

- [OPERATIONS.md](OPERATIONS.md) — reboot recovery and day-to-day operation in this console.
- [TROUBLESHOOTING.md](TROUBLESHOOTING.md) — if something does not work.
