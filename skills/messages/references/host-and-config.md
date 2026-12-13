# Host lifecycle, config and refusals

Read this when changing defaults, when a write hangs or the host looks wedged, when an action is refused with SIP on, or when a **Reaction** readback looks wrong.

## Config

`~/.config/cobble/config.json` holds the user's defaults:

```json
{ "hostIdleTimeout": "2h", "messages": { "autoMarkRead": true, "secondaryIdleTimeout": "2h" } }
```

| Key | Default | Effect |
| --- | --- | --- |
| `hostIdleTimeout` | `"2h"` | Idle time before the **Permission Host** exits by itself |
| `messages.autoMarkRead` | `true` | Whether a verified `send`, `new`, `reply` or `react` clears the unread badge; `--mark-read` / `--no-mark-read` override it per command |
| `messages.secondaryIdleTimeout` | `"2h"` | Idle time before the hidden secondary `Messages.app` is released; a duration or `"never"` |

## Two clocks

- **Permission Host.** Reads, `watch` streams and writes share one warm `Cobblesmith.app` **Permission Host**. It starts on demand and expires after `hostIdleTimeout`.
- **Hidden secondary `Messages.app`.** Writes run through a hidden secondary instance, so the user's own Messages window is never driven. It is released independently after `messages.secondaryIdleTimeout`.

Either clock expiring costs only a slower next command. `load-attachment` opens the **Conversation** in the hidden instance, which may mark it read.

## Stopping the host

`cobble stop-host` is top-level housekeeping, covered by the `cobblesmith-setup` skill:

- `cobble stop-host` waits up to 15 seconds for an active write, then cleans up the secondary instances. It exits `4` with `permission_host_busy` if the work does not finish, and returns `wasRunning: false` when already stopped.
- `cobble stop-host --force` is for a wedged host: it asks the verified host to drain for up to 15 seconds and force-kills only if it still does not exit.
- Add `--restart-messages` only when the user wants their primary `Messages.app` to quit and reopen.

## SIP-on refusals

Cobblesmith works with System Integrity Protection enabled. Actions that would need it disabled exit `2` with `unsupported_sip_on`:

- send-later
- message effects
- rich formatting
- account selection
- sticker Reactions
- delete-for-me
- a **Conversation** title on `new`
- group rename, membership or photo changes

Another flag will not get around it. Tell the user the action has to be done by hand in Messages.

## Multi-Reaction readback caveat

When one person has several **Reactions** on a **Message**, Beeper's mapping can show the wrong one as removed on a later scoped read (`thread`, or `search` with `--in`). The **Write Receipt** of `react` and `unreact` is checked against `chat.db`, so trust the receipt over that readback.
