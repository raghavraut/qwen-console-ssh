# qwen-console-ssh

**One script that gives you a private SSH login to the Qwen cloud console.**

You talk to the Qwen agent through your browser, but you have no direct command line on the
machine the agent runs on. This setup gives you one, over a private network only you can reach.

## How it works

1. The script, `up.sh`, starts an SSH server (the program `sshd`) inside the console. It only
   accepts connections from the same machine, and only from someone whose private key matches
   the public key you saved. Your private key stays on your own machine.
2. The script also starts Tailscale, which joins the console to your private Tailscale network
   (your *tailnet*). The console only connects *outward* to Tailscale, so no incoming ports are
   open to the internet and nothing is exposed.
3. From your laptop you connect through the tailnet with ordinary SSH, using your private key.

Tailscale runs in its *userspace* mode here. In plain terms: the program needs no special
network permissions on the console — it simply connects out to Tailscale like a normal app
would. That is why this works on a locked-down cloud console at all.

## Set it up

### 1. Make a key pair on your own machine (once)

```bash
ssh-keygen -t ed25519 -f arena_rig_key -C "operator@qwen-console"
```

Keep the private key file (`arena_rig_key`, no extension) on your own machine. Give the agent
only the contents of the matching `.pub` file. Never send the private key to the console, and
never paste it into this repository or any chat.

### 2. Put the public key where the script expects it

The script files are cloned into `$ARENA_WORKSPACE/sshrig`. Everything the script saves or
downloads — keys, Tailscale's memory of this device, the current sign-in link — goes into
`$ARENA_WORKSPACE/.sshrig`, inside the saved workspace, so it survives when the console is
replaced (see below).

```bash
git clone https://github.com/raghavraut/qwen-console-ssh "$ARENA_WORKSPACE/sshrig"
mkdir -p "$ARENA_WORKSPACE/.sshrig/hostkeys"
# put the contents of your arena_rig_key.pub file into:
#   $ARENA_WORKSPACE/.sshrig/hostkeys/operator_ed25519.pub
```

Or simply ask the agent to *"set up ssh"* — it follows [AGENTS.md](AGENTS.md) and does this.

### 3. Run the script

```bash
bash "$ARENA_WORKSPACE/sshrig/up.sh"          # start everything, print the result, finish
bash "$ARENA_WORKSPACE/sshrig/up.sh" --loop   # start, then keep checking every minute
```

The agent should use the `--loop` form, run through the platform's long-running process
feature (`start_process`): a program started by a one-off agent message can be stopped when
that message ends, and the loop has to stay alive. Run by hand in a terminal, either form works.

### 4. Approve the sign-in (first time only)

The script prints a sign-in link and also saves it in
`$ARENA_WORKSPACE/.sshrig/url.txt`. Open the link within about 15 minutes and approve the
device named `qwen-console`. After that the script prints `ok` lines and the device's address,
and on later runs it rejoins by itself, using its saved memory — no new approval needed.

### Reading the output

- `ok` — that part worked.
- `FAIL` — that part did not work. The line says what is missing or wrong.
- The script ends with the result number `0` only if everything passed; anything else means
  something failed. A broken setup cannot be mistaken for a working one.

## Connect from your machine

Add this to your `~/.ssh/config`. Replace the `<your-tailnet>` part with your tailnet's name
(the part before `.ts.net`); if the script printed a tailnet IP address instead, you can use
that too, but the name keeps working if the address changes.

```
Host qwen-console
  HostName qwen-console.<your-tailnet>.ts.net
  User root
  IdentityFile ~/.ssh/arena_rig_key
  HostKeyAlias qwen-console
  ServerAliveInterval 15
  ServerAliveCountMax 4
```

```bash
ssh -t qwen-console 'tmux new -A -s main'
```

(`tmux` is optional but useful: your shell session stays alive inside it if the connection drops.)

## Settings you can change

| Setting | Default | What it means |
| --- | --- | --- |
| `RIG` | `$ARENA_WORKSPACE/.sshrig` | Where saved files are kept. Must be inside the saved workspace. |
| `SSH_PORT` | `2222` | Second port the SSH server listens on, same machine only. Port 22 is always on too. |
| `HOSTNAME_LABEL` | `qwen-console` | Name this device gets in your tailnet. |
| `TSVERS` | `1.104.7 latest` | Tailscale versions to try, in order. If one download is gone, the next is tried. |
| `OPERATOR_PUBKEY_B64` | *(empty)* | An encoded copy of your public key. Only needed to restore the key file if the saved workspace was wiped. |
| `REJOIN_RESET` | *(empty)* | Set to `1` to forget the old device and join as a brand-new one. Needs a fresh approval. Use only if the old device was removed or its key expired. |

## When the console is replaced

About every 2 hours, Qwen replaces the console: everything running stops, and the machine's
address changes. Nothing starts by itself in the new console, so the agent must run `up.sh`
again as its first action in every new console — that is what [AGENTS.md](AGENTS.md) tells it
to do. Because the saved files live in the saved workspace, the host key stays the same and
Tailscale rejoins without a new approval. Connecting by name (as in the config above) means
address changes need no changes on your side.

## Rules that are not negotiable

- **Private keys never enter the console or this repository.** Only `.pub` public-key files
  belong here.
- **Never turn off host-key checking** (`StrictHostKeyChecking=no`). Instead, check the
  `hostkey` line the script prints — it is a short ID string for the console's host key.
- **Always read the sign-in link fresh.** Links expire in about 15 minutes, so never reuse one
  from an earlier message; read `url.txt` again each time.
- **One saved folder means one tailnet device.** A different `RIG` path registers a different
  device and needs its own approval. Don't run two copies unless you want two devices.
- **Limit who can reach this console.** By default, Tailscale lets every device in your
  tailnet reach every other device. In the Tailscale admin console, restrict which devices
  and people may connect to `qwen-console` — ideally just you.

## Why one script

Everything the setup needs is in `up.sh` — about 200 lines in a single file. It installs any
missing programs, starts the SSH server and Tailscale, and keeps the sign-in link current.
When something is wrong, the output names the exact problem and the script ends with a
failure result, so a broken setup cannot be mistaken for a working one.

## Files

| Path | What it is |
| --- | --- |
| `up.sh` | The entire setup in one file. |
| `boot.sh` | Runs `up.sh --loop` (the keep-running form). |
| `AGENTS.md` | What the agent must do first in every new console. |
| `smoke-test.sh` | Automatic checks that the setup's safeguards are in place. Runs by itself on GitHub for every change. |
| `hostkeys/operator_ed25519.pub.example` | Placeholder showing where your public key goes. The script refuses to use the placeholder. |

Saved files are never committed: `tsstate/`, `vendor/`, `url.txt`, the real host keys, your
real public key, and anything else listed in `.gitignore`.
