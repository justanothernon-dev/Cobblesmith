# Host, config and uncommon receipts

Read this when changing defaults, when a write hangs or the host seems stuck, when an `update` or `load-attachment` receipt needs interpreting, or when a **Reaction** readback disagrees with its receipt.

## Config

`~/.config/cobble/config.json` holds the user's defaults:

```json
{ "hostIdleTimeout": "2h", "messages": { "autoMarkRead": true, "secondaryIdleTimeout": "2h" } }
```

| Key | Default | Effect |
| --- | --- | --- |
| `hostIdleTimeout` | `"2h"` | Idle time before the **Permission Host** exits by itself |
| `messages.autoMarkRead` | `true` | Whether a fully verified `send`, `new` or applied `react` marks the Conversation read; `--mark-read true` or `false` overrides it per command. `react --remove` never marks read |
| `messages.secondaryIdleTimeout` | `"2h"` | Idle time before the hidden secondary `Messages.app` is released; a duration or `"never"` |

## Two clocks

- **Permission Host.** Reads, `watch` and writes share one warm `Cobblesmith.app` **Permission Host**. It starts on demand and exits after `hostIdleTimeout`.
- **Hidden secondary `Messages.app`.** Writes run in a hidden second Messages window, so the user's own window is never driven. It is released separately after `messages.secondaryIdleTimeout`.

Either clock expiring only makes the next command slower. For a host that seems stuck, run `cobble stop-host` (it waits up to 15 seconds for an active write); `cobble stop-host --force` handles a wedged host, and `--restart-messages` also quits and reopens the user's own Messages.app, so add it only when they want that. The `cobblesmith-setup` skill covers the details.

## Uncommon receipts

- **Unmute.** `update --muted false` returns `uncertain` with `unmute_unproved`: Messages cannot prove Hide Alerts is off. Ask the user to check it in the Conversation's details; do not run it again.
- **Read with nothing to send.** `update --read true` on a read Conversation, or one with no incoming Message, is `verified` with a `hint` and sends no read receipt. `update --read false` refuses a Conversation with no incoming Message (exit `4`).
- **Downloads.** `load-attachment` returns `downloaded: false` for files already on disk and `downloaded: true` with each verified `path` after a download. An `uncertain` receipt omits `downloaded`: re-read with `get` before trying again.
- **Unsend.** A failed or still-sending Message cannot be unsent (exit `4`); Messages would only delete it on this Mac.

## Multi-Reaction readback caveat

When one person has several **Reactions** on a **Message**, Beeper's mapping can show the wrong one as removed on a later scoped read (`get`, or `search --in`). The `react` **Write Receipt** is checked against `chat.db`, so trust the receipt over that readback.
