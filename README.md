# qwen-console-ssh

**Persistent, private SSH into the Qwen cloud console — set up by the Qwen agent, used by you.**

`qwen-console-ssh` is a reproducible recipe for one specific job: the Qwen agent, running inside
the headless Qwen cloud console, opens a private SSH path so you can get a real shell in that same
console. It uses [Tailscale](https://tailscale.com) in userspace mode, so it needs no inbound
network, no public IP, no root network capabilities, and no init system.

This repo is **specific to the Qwen agent and its cloud console**. It is not a generic SSH setup.

---

## Why this exists

The Qwen agent can act in the console, but you have no direct shell in it. The console has no
inbound connectivity, no stable public address, and resets everything outside its workspace on
reboot. That makes it hard to inspect what the agent is doing, debug it, or take over.

`qwen-console-ssh` lets the agent open a **private, durable SSH path** from the console out to a
Tailscale tailnet. You connect with an ordinary SSH client from your own machine; the agent keeps
the path alive.

---

## What it provides

- A stable private tailnet address and a **MagicDNS name** (`qwen-console.<tailnet>.ts.net`) —
  no exposed ports.
- Key-only SSH, bound to loopback, with password and keyboard-interactive auth disabled.
- A rig stored in the **persisted workspace** (`$ARENA_WORKSPACE/.sshrig`), so host keys and
  Tailscale node state actually survive a console replacement.
- One idempotent recovery command, `boot.sh`, for every new console generation.
- `status.txt` / `status.json` for the agent to report the live address, fingerprint and state.
- A self-healing supervisor that verifies the serving host key before calling the path healthy.

```
Qwen cloud console                      tailnet                     your machine
┌──────────────────────────────────┐   ┌──────────────┐   ┌─────────────────────┐
│ Qwen agent → boot.sh             │   │  Tailscale   │   │ ssh -i arena_rig_key│
│   └─ supervise.sh                │   │  DERP / 443  │   │   qwen-console      │
│        ├─ sshd      127.0.0.1     │──>│  MagicDNS    │──>│   (HostKeyAlias)    │
│        ├─ tailscaled (userspace)  │   │              │   │                     │
│        └─ status.txt / .json      │   └──────────────┘   └─────────────────────┘
└──────────────────────────────────┘
          only OUTBOUND connections
```

---

## Quick start

### For you (the operator)

1. Create a keypair on your own machine; keep the **private** key to yourself:
   ```bash
   ssh-keygen -t ed25519 -f arena_rig_key -C "operator@qwen-console"
   ```
2. Give the **public** key (`arena_rig_key.pub`) to the Qwen agent.
3. The agent runs the setup below and reports the address or an approval URL.
4. Approve the device `qwen-console` in your Tailscale admin console (or use a one-off tagged
   auth key).
5. Add this to your `~/.ssh/config` so an IP change never breaks your command or `known_hosts`:
   ```
   Host qwen-console
     HostName qwen-console.<your-tailnet>.ts.net
     User root
     IdentityFile ~/.ssh/arena_rig_key
     HostKeyAlias qwen-console
     ServerAliveInterval 15
     ServerAliveCountMax 4
   ```
6. Connect (ideally into tmux so a drop costs nothing):
   ```bash
   ssh -t qwen-console 'tmux new -A -s main'
   ```

Full walkthrough: [docs/SETUP.md](docs/SETUP.md).

### For the Qwen agent (first-time setup)

Clone the repo into the persisted workspace, place the operator's public key in
`hostkeys/operator_ed25519.pub`, then:

```bash
RIG="${ARENA_WORKSPACE:-/home/user}/.sshrig"
# clone to "$RIG" if not already there; copy the example key and fill it in
cd "$RIG"
bash install.sh
# start with the console's long-lived process manager, NOT plain bash:
#   start_process(command="bash $RIG/boot.sh", name="qwen-console")
cat "$RIG/status.txt"
```

Report `status.txt` to the operator: `CONNECT_TARGET` / `SSH_CMD`, or `APPROVE_URL`.
**Never hardcode an approval URL** — they expire. Always read `status.txt` fresh.

### For the Qwen agent (after any console reboot)

This is the first action in **every** generation — see [AGENTS.md](AGENTS.md):

```bash
start_process(command="bash ${ARENA_WORKSPACE:-/home/user}/.sshrig/boot.sh", name="qwen-console")
cat "${ARENA_WORKSPACE:-/home/user}/.sshrig/status.txt"
```

`boot.sh` installs anything missing, records the generation change, and becomes the supervisor.
Persisted state lets the node rejoin silently.

---

## Repository layout

| Path | Purpose |
| --- | --- |
| `README.md` | This overview: motive, quick start, layout. |
| `AGENTS.md` | Authoritative runbook for the Qwen agent. |
| `boot.sh` | **Single recovery entrypoint**: install-if-needed → generation marker → supervisor. |
| `install.sh` | One-shot installer: host keys, Tailscale, sshd, templates, symlink, checksum verification. |
| `supervise.sh` | Self-healing supervisor: daemon-state-driven login, identity check, status publishing. |
| `agent-bashrc.template` | Fallback watchdog for interactive human shells. |
| `etc/sshd_config.template` | Loopback-only, key-only sshd config; `__RIG__` / `__SSH_PORT__` are rendered. |
| `config.env.example` | Port, device name, optional one-off auth key. Copy to `config.env`. |
| `hostkeys/operator_ed25519.pub.example` | Template for the operator's public key. |
| `smoke-test.sh` | Offline checks for the regressions found in review. |
| `.github/workflows/ci.yml` | Runs the smoke test on push/PR. |
| `docs/` | Architecture, setup, operations, troubleshooting. |

Generated/runtime files (`config.env`, `etc/sshd_config`, real keys, `run/`, `logs/`, `vendor/`,
`status.txt`, lock/PID files) are intentionally **not** committed — see `.gitignore`.

---

## When the console reboots or the connection drops

See [docs/OPERATIONS.md](docs/OPERATIONS.md#when-the-connection-drops-reboot--ip-rotation) for the
full answer. Short version:

- **The console VM is killed after exactly 2 hours.** Expect the SSH session to drop and the
  instance's IP to rotate at that point. This is a full process death, not a network blip: the
  Qwen agent's first action after every replacement is `boot.sh`. `GENERATION` and `UPTIME_S` in
  `status.txt` show which generation you are in and how close the next rotation is.
- **Ordinary public egress IP rotation is a different thing** and is not a reason for an SSH drop —
  Tailscale dials out over 443 and re-registers whatever egress it has.
- If the *workspace* is lost, host keys and node state go with it: new IP, new fingerprint. That is
  why the rig now lives under `$ARENA_WORKSPACE`, not a path that vanishes.
- Connect by **MagicDNS name with `HostKeyAlias`**, so tailnet IP changes are invisible.
- If the session drops, send any message to the agent; its first action is `boot.sh`. For a real
  host-key change, verify `HOSTKEY_SHA256` from `status.txt` before removing the old `known_hosts`
  entry.

---

## Documentation

- [AGENTS.md](AGENTS.md) — Qwen agent runbook and the "never do this" list.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — persistence model and why each choice was made.
- [docs/SETUP.md](docs/SETUP.md) — prerequisites, installation, authentication, first connection.
- [docs/OPERATIONS.md](docs/OPERATIONS.md) — reboot recovery, status fields, logs, day-to-day use.
- [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) — console-specific pitfalls and fixes.

---

## Security and privacy notes

- Each clone supplies **its own** operator public key; the committed file is only an example and
  the installer rejects the placeholder.
- Private keys never enter the console or the repository.
- sshd listens only on `127.0.0.1` and accepts public keys only.
- Access is governed by the tailnet. **Default Tailscale ACLs allow every device to reach every
  device — restrict SSH to the operator's identity and use a tagged, pre-approved key** (see
  [docs/SETUP.md](docs/SETUP.md)). Consider Tailscale SSH instead of running sshd; verify
  userspace-mode support before switching.
- Do not commit `config.env` if it contains a Tailscale auth key; it is gitignored.
