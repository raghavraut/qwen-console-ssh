# Architecture — Qwen cloud console

This explains what `qwen-console-ssh` does inside the Qwen cloud console and why it is built this
way. For the shortest set of commands, see [AGENTS.md](../AGENTS.md); for installation, see
[SETUP.md](SETUP.md).

## The Qwen cloud console constraint

The Qwen cloud console has:

- **No inbound network** and no public IP.
- **No `/dev/net/tun` and no `CAP_NET_ADMIN`**, so a normal WireGuard interface cannot be created.
- **No init system** (no systemd, no boot hooks), and a PID 1 that does not reap child processes.
- A filesystem where only `/home/user` (the console workspace) survives a reboot; `/usr`, `/etc`,
  and `/root` are reset.

## The approach

```
Qwen cloud console                                   your machine
┌────────────────────────────────────────────────┐   ┌──────────────────────┐
│ Qwen agent                                     │   │ ssh -i arena_rig_key │
│   └─ supervise.sh                              │   │   root@100.x.y.z     │
│        ├─ sshd           :22 and :2222         │   └──────────┬───────────┘
│        ├─ tailscaled (userspace-networking)    │              │
│        └─ status.txt     (every 15 s)          │              │
└──────────────────────┬─────────────────────────┘              │
                       │ outbound TCP/443 → DERP                │
                       ▼                                        ▼
                  Tailscale tailnet  ─────────────────────────────
```

1. **tailscaled in userspace-networking mode.** Instead of a TUN device, it runs a userspace
   network stack and dials **out** to Tailscale's DERP relays over TCP/443. The console needs no
   inbound connection and no network capabilities. Tailscale peers connect to the console's
   `100.x.y.z` address and the userspace stack forwards traffic to local `sshd`.

2. **sshd on two ports.** `sshd` listens on `0.0.0.0:22` and `0.0.0.0:2222`. Port 22 is the
   conventional default; 2222 is a stable alternative in case the console reserves or proxies
   port 22. Only public-key authentication is enabled.

3. **One supervisor.** `supervise.sh` holds an `flock` so only one copy runs, keeps `sshd` and
   `tailscaled` alive, drives `tailscale up`, and writes `status.txt`. It is idempotent and safe
   to start repeatedly.

4. **Workspace persistence.** Host keys live in `$RIG/hostkeys` and Tailscale node state in
   `$RIG/run/tailscale`. Because the console workspace survives reboots, the node keeps the same
   tailnet identity and SSH fingerprint. Everything else is regenerated as needed.

## Components

| Component | Role | Persists across reboot? |
| --- | --- | --- |
| `install.sh` | One-shot setup from a fresh console. | Not needed after first run. |
| `supervise.sh` | Long-running supervisor loop. | No — restarted by the Qwen agent or watchdog. |
| `agent-bashrc.template` | Console prompt + watchdog that relaunches the supervisor. | Template persists; `/root/.bashrc` must be regenerated. |
| `etc/sshd_config.template` | Rendered to `etc/sshd_config` with absolute paths. | Template persists; rendered config is regenerated. |
| `hostkeys/ssh_host_*` | SSH host identity. | Yes (workspace). |
| `hostkeys/operator_ed25519.pub` | Authorized operator key, copied to `/root/.ssh/authorized_keys`. | Yes (workspace). |
| `run/tailscale/` | Tailscale node state — preserves tailnet identity. | Yes (workspace). |
| `vendor/tailscale`, `vendor/tailscaled` | Vendored binaries (since `/usr` is wiped). | Yes (workspace). |
| `logs/`, `status.txt`, lock files | Runtime observability and coordination. | No — recreated. |
| `config.env` | Local settings (hostname, port, optional auth key). | Yes (workspace), gitignored. |

## Lifecycle in the Qwen cloud console

1. **Install** — the Qwen agent runs `install.sh`: directories, host keys, vendored Tailscale,
   sshd, rendered templates, and `/root/.bashrc`.
2. **Start** — the Qwen agent launches `supervise.sh` via the long-lived process manager.
3. **Supervise** — every 15 seconds the loop refreshes `status.txt` and restarts dead services;
   while awaiting auth it re-issues `tailscale up` every 3 minutes for a fresh URL.
4. **Reboot** — `/usr`, `/etc`, and `/root` are wiped; the workspace is not. The Qwen agent's first
   action (or the console watchdog) restarts the supervisor. Persisted state lets the node rejoin
   silently.

## Why not a quick tunnel?

Earlier versions of this console rig used `bore.pub` and Cloudflare quick tunnels. They were
retired because some networks block them and Cloudflare trial hostnames change on every restart.
Tailscale gives the console a stable address and puts authorization in the tailnet owner's hands
instead of a public URL. See [TROUBLESHOOTING.md](TROUBLESHOOTING.md#retired-approaches).
