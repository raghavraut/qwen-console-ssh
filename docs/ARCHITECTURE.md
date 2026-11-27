# Architecture — Qwen cloud console

What `qwen-console-ssh` does inside this console and why. Commands: [AGENTS.md](../AGENTS.md).
Installation: [SETUP.md](SETUP.md).

## The console constraint

- **No inbound network** and no public IP.
- **No `/dev/net/tun` / `CAP_NET_ADMIN`**, so a normal WireGuard interface cannot be created.
- **No init system, no boot hooks**; PID 1 is a node server and does not reap children.
- Only the **persisted workspace** survives a console replacement. In this console,
  `ARENA_WORKSPACE` points at that root; `/home/user` may not even exist at boot. `/usr`, `/etc`
  and `/root` are reset.

## The approach

```
Qwen cloud console (workspace)                       your machine
┌───────────────────────────────────────────────┐   ┌──────────────────────┐
│ $ARENA_WORKSPACE/.sshrig                      │   │ ssh qwen-console     │
│   ├─ boot.sh   (one recovery entrypoint)      │   │ HostKeyAlias set     │
│   ├─ supervise.sh                             │   └──────────┬───────────┘
│   │    ├─ sshd          127.0.0.1:22/:2222    │              │
│   │    ├─ tailscaled    (userspace)           │              │
│   │    └─ status.txt / status.json            │              │
│   └─ hostkeys/, run/tailscale/, vendor/       │              │
└──────────────────────┬────────────────────────┘              │
                       │ outbound TCP/443 → DERP               │
                       ▼                                       ▼
                  Tailscale tailnet (MagicDNS) ─────────────────
```

1. **Persisted-root anchoring.** The rig lives at `${ARENA_WORKSPACE:-/home/user}/.sshrig`,
   resolved with `pwd -P`. A `/home/user/.sshrig` symlink keeps older instructions working. This
   is the single most important fix: if host keys and node state are not in the persisted root, a
   console replacement generates a new node key (new tailnet IP) and new host keys
   (`known_hosts` failure) — the exact symptom this repo exists to prevent.

2. **tailscaled in userspace-networking mode.** It runs a userspace stack and dials **out** to
   DERP over TCP/443, so the console needs no inbound path and no TUN device. Tailscale peers
   reach the console's `100.x.y.z` address; the userspace stack forwards to localhost sshd.

3. **Loopback-only, key-only sshd.** `sshd` binds `127.0.0.1` on ports 22 and `SSH_PORT`.
   Userspace forwarding delivers tailnet traffic to localhost; binding loopback keeps sshd off
   the console's external interface. Only public-key auth is enabled.

4. **One idempotent recovery entrypoint.** `boot.sh` installs if needed, records generation
   changes, then `exec`s the supervisor. The Qwen agent runs it as the first action in every
   generation. The `/root/.bashrc` watchdog is only a fallback for interactive human shells —
   non-interactive agent shells never read it.

5. **Daemon-state-driven login.** The supervisor reads `BackendState` and `AuthURL` from
   `tailscale status --json`, re-drives `tailscale up` after every daemon restart, and refreshes
   approval URLs by age (10 minutes, inside the 15-minute expiry). PID files plus `/proc` state
   replace `pgrep -f`, which matched the agent's own shell.

6. **Identity verification.** The supervisor compares the host key actually served on :22 with
   `$RIG/hostkeys/ssh_host_ed25519_key.pub` before declaring health, and uses a rig-scoped control
   socket. Two rigs can no longer silently adopt each other's daemons and `authorized_keys`.

7. **Name-based connection.** `status.txt` publishes `DNS_NAME` (MagicDNS) and `CONNECT_TARGET`.
   Connecting by `qwen-console.<tailnet>.ts.net` with `HostKeyAlias qwen-console` makes tailnet IP
   changes invisible to the operator's command and `known_hosts`.

## Components

| Component | Role | Persists? |
| --- | --- | --- |
| `boot.sh` | Single recovery entrypoint for every console generation. | Yes (workspace). |
| `install.sh` | One-shot setup: keys, vendored Tailscale, sshd, symlink, templates. | Yes (workspace). |
| `supervise.sh` | Long-running supervisor loop. | No — restarted by boot.sh. |
| `agent-bashrc.template` | Interactive-shell fallback watchdog. | Template persists; `/root/.bashrc` regenerated. |
| `etc/sshd_config.template` | Rendered to `etc/sshd_config` with absolute paths and real port. | Template persists. |
| `hostkeys/ssh_host_*` | SSH host identity. | Yes (workspace). |
| `hostkeys/operator_ed25519.pub` | Authorized operator key. | Yes (workspace). |
| `run/tailscale/` | Tailscale node state; preserves tailnet identity. | Yes (workspace). |
| `vendor/tailscale*` | Vendored, checksum-pinned binaries (`/usr` is wiped). | Yes (workspace). |
| `logs/`, `status.*`, PID/lock files | Runtime state. | No — recreated. |
| `config.env` | Port, hostname, optional one-off auth key. | Yes (workspace), gitignored. |

## Lifecycle

1. **Install** — `install.sh` creates the rig in the persisted workspace, host keys, vendored
   binaries, renders templates, symlinks `/home/user/.sshrig`, and makes scripts executable.
2. **Start** — the Qwen agent calls `boot.sh` through the long-lived process manager.
3. **Supervise** — every 15 seconds: rotate logs, verify sshd and its serving host key, keep
   tailscaled alive, re-drive login from backend state, and publish `status.txt` / `status.json`.
4. **Replacement** — **the console VM is killed after exactly 2 hours** and its IP rotates.
   Processes die and `/usr`/`/etc`/`/root` are wiped; the workspace is not. The agent's first
   action after every replacement is `boot.sh`, then a fresh read of `status.txt`. With persisted
   state the node rejoins silently and only the in-flight session is lost; if the workspace itself
   was reset, expect a new tailnet IP and host key (see
   [OPERATIONS.md](OPERATIONS.md#when-the-connection-drops-reboot--ip-rotation)).

## Why not a quick tunnel?

Earlier versions used `bore.pub` and Cloudflare quick tunnels. Some networks block them and the
trial hostnames change on every restart. Tailscale gives a stable name and keeps authorization in
the tailnet owner's hands. See [TROUBLESHOOTING.md](TROUBLESHOOTING.md#retired-approaches).
