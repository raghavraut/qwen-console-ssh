# AGENTS.md — first action in every new console

Nothing starts by itself in a new console, so run the setup script before anything else:

```bash
start_process(name="qwen-console", command="exec bash $ARENA_WORKSPACE/sshrig/up.sh --loop",
              cwd="$ARENA_WORKSPACE", startup_wait=20)
cat "$ARENA_WORKSPACE/.sshrig/url.txt"
```

Then report what you find:

- If `url.txt` contains a link, send that exact link to the operator and say it expires in
  about 15 minutes. Also send the `hostkey` line from the script's output, so the operator
  can check the console's identity.
- If `url.txt` is empty, run the script once in the foreground
  (`bash "$ARENA_WORKSPACE/sshrig/up.sh"`) and send the operator its `FAIL` lines. They name
  the exact problem — report them instead of guessing.

Before the first run, the operator's public key must be at
`$ARENA_WORKSPACE/.sshrig/hostkeys/operator_ed25519.pub`. If the saved workspace was wiped and
the key file is gone, re-run the script with `OPERATOR_PUBKEY_B64` set to an encoded copy of
the public key the operator gave you; the script will recreate the file from it.

Rules:

- Never reuse a sign-in link from an earlier message. Always read `url.txt` fresh — links
  expire in about 15 minutes.
- Do not start the loop in the background with `nohup` or `setsid`. On this platform a
  background program started by a one-off message is stopped when the message ends. Use
  `start_process` so the loop keeps running.
- Never write a private key into the console, and never suggest
  `StrictHostKeyChecking=no`. The operator checks the `hostkey` line instead.
- If the tailnet device was removed or its key expired, restart once with `REJOIN_RESET=1`.
  That forgets the old device and joins as a new one, so expect to approve it again.
