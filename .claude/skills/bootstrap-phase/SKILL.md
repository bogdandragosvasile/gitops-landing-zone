---
name: bootstrap-phase
description: Run one landing-zone bootstrap phase (00-15) through ./lz. Use when provisioning or repairing a single layer.
allowed-tools: Bash(./lz *) Read
---

# Run a bootstrap phase

`$ARGUMENTS` is a two-digit phase number. List them with `./lz phases`.

Steps:
1. `./lz phases` — confirm the number and what it does.
2. `./lz bootstrap --only $ARGUMENTS`
3. Report success/failure with the relevant log lines. Never paste secret values.

Every phase is idempotent. To resume a failed bootstrap: `./lz bootstrap --from <NN>`.
