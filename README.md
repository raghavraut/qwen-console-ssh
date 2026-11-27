# qwen-console-ssh

**Persistent, private SSH into the Qwen cloud console — set up by the Qwen agent, used by you.**

`qwen-console-ssh` is a reproducible recipe for one specific job: the Qwen agent, running inside
the headless Qwen cloud console, opens a private SSH path so you can get a real shell in that same
console. It uses [Tailscale](https://tailscale.com) in userspace mode, so it needs no inbound
network, no public IP, no root network capabilities, and no init system. State lives in the
console workspace, so the address and SSH host identity survive reboots.

This repo is **specific to the Qwen agent and its cloud console**. It is not a generic SSH
setup or a universal method for other environments.

---

## Why this exists

When the Qwen agent works in the cloud console, access is one-sided: the agent can run commands,
but you have no direct shell in that environment. The Qwen cloud console has no inbound
connectivity, no stable public address, and resets everything outside the workspace on reboot.
That makes it hard to inspect what the agent is doing, debug it, or take over the console.

`qwen-console-ssh` lets the Qwen agent open a **private, durable SSH path** from the console out
to a Tailscale tailnet. You then connect with an ordinary SSH client from your own machine, while
the agent keeps the path alive.

---

## What it provides

- A stable private tailnet address (`100.x.y.z`) for the console — no exposed ports.
- Key-only SSH access, with password and keyboard-interactive authentication disabled.
- Reboot resilience: host keys and Tailscale state persist in the workspace.
- A `status.txt` file the Qwen agent reads to report the live IP or the device-approval URL.
- A self-healing supervisor loop that restarts `sshd` and `tailscaled` if they die.

```
Qwen cloud console                      tailnet                     your machine
┌──────────────────────────────────┐   ┌──────────────┐   ┌─────────────────────┐
│ Qwen agent → supervise.sh        │   │  Tailscale   │   │ ssh -i arena_rig_key│
│   ├─ sshd       :22 and :2222    │──>│  DERP / 443  │──>│ root@100.x.y.z      │
│   ├─ tailscaled (userspace)      │   │              │   │                     │
│   └─ status.txt  (every 15 s)    │   └──────────────┘   └─────────────────────┘
└──────────────────────────────────┘
          only OUTBOUND connections
```

---

## Quick start

### For you (the operator)

1. On your own machine, create an SSH keypair. Keep the **private** key to yourself:
   ```bash
   ssh-keygen -t ed25519 -f arena_rig_key -C "operator@qwen-console"
   ```
2. Give the **public** key (`arena_rig_key.pub`) to the Qwen agent.
3. The Qwen agent runs the setup below and reports the tailnet IP or an approval URL.
4. Approve the device in your Tailscale admin console (or use an auth key). The device's
   internal name is `arena-rig`.
5. Connect:
   ```bash
   ssh -i arena_rig_key root@<TAILNET_IP>
   ```

Full walkthrough: [docs/SETUP.md](docs/SETUP.md).

### For the Qwen agent (first-time setup)

Clone the repo to `/home/user/.sshrig`, place the operator's public key in
`hostkeys/operator_ed25519.pub`, then:

```bash
cd /home/user/.sshrig
bash install.sh
# start the supervisor with your long-lived process manager, NOT plain bash:
#   start_process(command="bash /home/user/.sshrig/supervise.sh", name="arena-rig")
cat /home/user/.sshrig/status.txt
```

Report `status.txt` to the operator: either `SSH_CMD` / `TAILNET_IP`, or `APPROVE_URL`.
**Never hardcode an approval URL** — they expire. Always read `status.txt` fresh.

### For the Qwen agent (after any console reboot)

Everything outside `/home/user` is wiped. This is the critical runbook — see
[AGENTS.md](AGENTS.md) for the authoritative version:

```bash
start_process(command="bash /home/user/.sshrig/supervise.sh", name="arena-rig")
sed "s|__RIG__|/home/user/.sshrig|g" /home/user/.sshrig/agent-bashrc.template > /root/.bashrc
cat /home/user/.sshrig/status.txt
```

---

## Repository layout

| Path | Purpose |
| --- | --- |
| `README.md` | This overview: motive, quick start, layout. |
| `AGENTS.md` | Authoritative runbook for the Qwen agent. |
| `install.sh` | One-shot installer for the Qwen cloud console: host keys, Tailscale, sshd, console watchdog. |
| `supervise.sh` | Self-healing supervisor: keeps `sshd` + `tailscaled` up, manages login, writes `status.txt`. |
| `agent-bashrc.template` | `/root/.bashrc`: console prompt and watchdog that relaunches the supervisor. |
| `etc/sshd_config.template` | sshd config; `__RIG__` becomes the absolute rig path at install time. |
| `config.env.example` | Hostname, SSH port, optional Tailscale auth key. Copy to `config.env`. |
| `hostkeys/operator_ed25519.pub.example` | Template for the operator's public key. Copy and fill in. |
| `docs/` | Architecture, setup, operations, and troubleshooting for this console. |

Generated and runtime files (`config.env`, `etc/sshd_config`, real keys, `run/`, `logs/`,
`vendor/`, `status.txt`, lock files) are intentionally **not** committed — see `.gitignore`.

The rig directory (`/home/user/.sshrig`) and the device name `arena-rig` are retained as internal
identifiers from the original setup; the repository itself is `qwen-console-ssh`.

---

## Documentation

- [AGENTS.md](AGENTS.md) — Qwen agent runbook and the "never do this" list.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — how the pieces fit in this console and why.
- [docs/SETUP.md](docs/SETUP.md) — prerequisites, installation, authentication, first connection.
- [docs/OPERATIONS.md](docs/OPERATIONS.md) — reboot recovery, status file, logs, day-to-day use.
- [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) — console-specific pitfalls and fixes.

---

## Security and privacy notes

- Each clone must supply **its own** operator public key. The committed file is only an example;
  the installer refuses to proceed while the placeholder is present.
- Only the operator's **public** key is stored in the repo/runtime. Private keys never enter the
  console or the repository.
- SSH is key-only: password and keyboard-interactive authentication are disabled.
- Access is governed by your Tailscale tailnet — no publicly reachable port.
- Do not commit `config.env` if it contains a Tailscale auth key; it is gitignored for this reason.

---

## License

No license has been chosen yet. Add one before publishing if you want others to reuse the code.
