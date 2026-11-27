# Setup — Qwen cloud console

From a fresh console to a working SSH connection. Run console commands as `root`.
`RIG = ${ARENA_WORKSPACE:-/home/user}/.sshrig`.

## Prerequisites

- Qwen cloud console (Debian/Ubuntu based) with `git`, `python3`, `apt` and `tar`.
- Outbound connectivity to `pkgs.tailscale.com` and Tailscale DERP relays (TCP/443).
- A tailnet you control, plus an SSH keypair on the operator's own machine.
- `curl` is NOT assumed — the installer falls back to `wget`, then `python3`.

## 1. Create the operator keypair (your machine)

```bash
ssh-keygen -t ed25519 -f arena_rig_key -C "operator@qwen-console"
```

`arena_rig_key` is private and stays with you. `arena_rig_key.pub` goes into the console.

## 2. Clone into the persisted workspace and add the key

```bash
RIG="${ARENA_WORKSPACE:-/home/user}/.sshrig"
git clone https://github.com/raghavraut/qwen-console-ssh.git "$RIG"
cd "$RIG"
cp hostkeys/operator_ed25519.pub.example hostkeys/operator_ed25519.pub
# replace the placeholder with the contents of arena_rig_key.pub, e.g.:
#   printf '%s\n' 'ssh-ed25519 AAAAC3Nza... operator@qwen-console' > hostkeys/operator_ed25519.pub

# optional: tailnet ACL hardening (see step 3)
cp config.env.example config.env
```

Why `$ARENA_WORKSPACE`: that is the root actually preserved between console generations.
`/home/user` may not exist at boot, so anchoring there loses host keys and node state — which
causes a new tailnet IP and a `known_hosts` mismatch. `install.sh` creates a `/home/user/.sshrig`
symlink so older commands still work.

The installer rejects the example placeholder and validates the key with `ssh-keygen -lf`.
Ed25519, RSA and ECDSA public keys are accepted.

## 3. Tailnet preparation (do this once)

Default Tailscale ACLs allow every device to reach every other device. Since this path gives a
root shell, restrict it:

- Create a **one-off, pre-approved, tagged** auth key at
  <https://login.tailscale.com/admin/settings/keys> (tag e.g. `tag:console`, reusable off).
- Add an ACL granting SSH only to the operator identity, e.g.:
  ```
  "ssh": [
    { "action": "accept", "src": ["autogroup:admin"], "dst": ["tag:console"], "users": ["autogroup:admin"] }
  ]
  ```
- Put the key in `config.env` as `TS_AUTHKEY` for the first boot, then **remove it** — the
  persisted node key handles rejoins. Never commit `config.env`.

If you prefer not to run `sshd` at all, evaluate Tailscale SSH (`tailscale up --ssh`) with the same
ACLs. It removes host keys and `authorized_keys` entirely, but userspace-mode support must be
verified in this console before switching.

## 4. Configure

| Variable | Meaning | Default |
| --- | --- | --- |
| `SSH_PORT` | Secondary sshd port, rendered into `etc/sshd_config`. | `2222` |
| `HOSTNAME_LABEL` | Device name and MagicDNS label. | `qwen-console` |
| `TS_AUTHKEY` | Optional one-off pre-approved auth key. | empty |
| `TS_EXTRA_ARGS` | Extra arguments passed to `tailscale up`. | empty |

Every variable has a default in `supervise.sh`, so a missing or partial `config.env` can no longer
cause a silent failure. Invalid config is reported in `status.txt` as `STATUS: ERROR`.

## 5. Run the installer

```bash
cd "$RIG"
bash install.sh
```

It creates directories and host keys, vendors checksum-pinned Tailscale `1.104.7`, installs
`openssh-server` only if missing, renders templates with the real port, makes scripts executable,
and validates the sshd config with `sshd -t`. Re-running is safe and does not overwrite keys or
config.

## 6. Start the supervisor (Qwen agent)

```
start_process(command="bash ${ARENA_WORKSPACE:-/home/user}/.sshrig/boot.sh", name="qwen-console")
```

In this session the Qwen agent should run `boot.sh` as its **first action in every generation** —
it installs if needed, logs generation changes, and becomes the supervisor. Plain `bash` exits
when the tool call ends.

## 7. Authenticate the console device

```bash
cat "$RIG/status.txt"
```

- `AWAITING AUTH` → open `APPROVE_URL` while logged in as the tailnet owner, approve device
  `qwen-console`. URLs expire in 15 minutes; the supervisor reissues them when older than 10
  minutes. Always re-read `status.txt`; never hardcode a URL.
- `ON TAILNET` → already logged in. With a one-off auth key this should be automatic.

## 8. Connect (your machine)

Add to `~/.ssh/config` so IP changes never affect your command or `known_hosts`:

```
Host qwen-console
  HostName qwen-console.<your-tailnet>.ts.net
  User root
  IdentityFile ~/.ssh/arena_rig_key
  HostKeyAlias qwen-console
  ServerAliveInterval 15
  ServerAliveCountMax 4
```

Then:

```bash
ssh -t qwen-console 'tmux new -A -s main'
```

tmux keeps shell state alive across a dropped session. **The console VM is killed after exactly 2
hours**, so expect a drop and an IP rotation on that cycle; the agent runs `boot.sh` in the new
generation and you should re-read `status.txt` before reconnecting. mosh is not usable here: no
inbound UDP and userspace mode forwards TCP only.

## Verify in the console

```bash
/usr/sbin/sshd -t -f "$RIG/etc/sshd_config"              # no output = valid
grep -E 'ON TAILNET|AWAITING|REBOOT DETECTED' "$RIG/logs/"*.log | tail -10
ssh -p "${SSH_PORT:-2222}" root@127.0.0.1                # "Permission denied (publickey)" is correct
bash "$RIG/smoke-test.sh"                                # offline regression checks
```

## Next steps

- [OPERATIONS.md](OPERATIONS.md) — reboot recovery, status fields, logs.
- [TROUBLESHOOTING.md](TROUBLESHOOTING.md) — if something does not work.
