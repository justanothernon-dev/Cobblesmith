---
name: texting
description: Reads, searches and watches Apple Messages Conversations, and sends, replies, reacts, edits, unsends and changes read or mute state, through the `cobble messages` CLI on macOS. Use to check unread or unanswered texts, read or search a Conversation, find someone's Conversations, or send or change a Message. Not for Apple Notes, Reminders, Calendar or editing Contacts cards.
---

# Texting

`cobble messages <verb> --help` lists every flag; this file holds what the help leaves out. Each command prints one JSON envelope on stdout: `meta` plus `results` on success, `{"error": {...}}` on a fatal error. `watch` prints one JSON object per line instead.

## Verbs

- **Read (7, passive: nothing is marked read):** `unread`, `recent`, `owe` (Conversations where someone else sent the newest Message), `thread`, `search`, `who` (Conversations for a Contact Card name or Handle) and `watch` (live events until interrupted).
- **Write (12):** `send`, `reply`, `react`, `unreact`, `edit`, `undo-send`, `new`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`.
- **Housekeeping (top-level):** `cobble stop-host`.

That is the whole surface. For today's activity use `recent --since today`; for the latest Message use `thread <target> --lines 1`. No verb lists Send Later messages or sends at a later time, so tell the user a delayed send has to be arranged outside this CLI.

`unread` and `owe` hide automated senders by default and keep manually marked-unread Conversations. Use `--include-automated` when looking for a code or business reply. `recent` includes automated senders by default. Use `recent --no-automated` to hide them. A nonzero `meta.automatedHidden` counts hidden Conversations.

## Targets and IDs

- A target is a Conversation ID, a Handle (phone number or email) or a Contact Card name. Read first, then write with the `id` of the Conversation you read, so the write lands in the Conversation the user saw.
- A name that matches several Conversations or Contact Cards exits `10` with `candidates`. Unless prior context in the session uniquely identifies one candidate, show the candidates to the user and ask them to pick before writing; choosing silently can text the wrong person.
- `--message` and `--expect-latest` take a Message `id` from `thread` or `search` output.

## Exit codes

| Exit | Meaning | What to do |
| --- | --- | --- |
| `0` | Done; writes are proven | Read the receipts |
| `2` | Usage error or an action unsupported with SIP on | Fix the command; see SIP-on rejections |
| `3` | Target, Message or file not found | Re-read and correct the ID or path |
| `4` | Blocked by a guard or permission | Follow `hint`; receipts say what, if anything, went out |
| `5` | Runtime failure or an Uncertain Write | Inspect before any retry (below) |
| `10` | Ambiguous target | Choose one candidate |

On a read, exit `5` with `meta.partial: true` means some Conversations failed to load (see `meta.warnings`); the other results are still good.

## Writes

Every write returns a **Write Receipt** per item in `results[]`. Read `status` on each receipt before telling the user anything was sent:

- `verified`: the write was read back from Messages (for `notify-anyway`, Messages accepted the Focus override action because `chat.db` stores no persisted flag for it). `sentMessageId` is the new Message.
- `uncertain`: the write reached Messages but could not be proven.
- `not_sent`: this item was never dispatched, usually because an earlier item stopped the run.
- `failed`: this target of a multi-target verb (`mark-read`, `mark-unread`, `mute`, `unmute`) failed. Each target has a 15-second timeout. Read its `error` and check the remaining receipts.
- `dry_run`: a preview; nothing was dispatched.

**Uncertain Write.** When a write command returns any receipt with `status: "uncertain"` (which exits `5`; partial reads also exit `5` with no write receipts), the Message may already be on the recipient's phone. Run the receipt's `nextCommand` (which shell-quotes Conversation IDs containing `;`, or runs `cobble messages recent` after `new`) and inspect the Conversation before deciding anything. Never retry an Uncertain Write blind: a duplicate text to a real person cannot be reliably taken back. Before concluding an item did not send, confirm the inspection read exited `0` without `meta.partial: true`, pass `--lines 20` or `--all` if newer traffic could push the item past the default two-Turn window, and for `reply` check whether the Message landed on the wrong `threadRootId` (never resend an already-delivered reply; report it to the user instead). Only resend items that a complete exit-`0` read proves are absent.

- **`--dry-run`** resolves the target and returns `dry_run` receipts without dispatching or launching a secondary Messages instance. Use it when the target came from a name or the user has not seen the exact text. `meta.dryRun: true` on a real attempt means the user's config previews by default; pass `--no-dry-run` once they confirm.
- **`--expect-latest <messageId>`** (`send`, `reply`) takes the newest Message you read. If anything incoming arrived after it, the command exits `4` with `new_messages_arrived` and the unseen Messages in `error.newMessages`, and sends nothing. Pass it whenever the draft answers what you read, then re-read and reconsider the draft when it blocks, because the reply may no longer fit.
- **Ordered send.** `send --file <path> --text A --text B` delivers the file first, then each text in order, as separate Messages with one receipt each. The run stops at the first `uncertain` item and marks the rest `not_sent`.
- **`reply` sends one item.** `--file` together with `--text` exits `2`; send two `reply` commands, because one threaded reply can carry only one item.
- **Unread badge.** A verified `send`, `reply` or `react` also clears the Conversation's unread badge (`markedRead` on the receipt). Pass `--no-mark-read` when the user wants it left unread.
- **Unlocked screen.** Writes need the Mac unlocked. A locked screen exits `4` with `screen_locked` and `retrySafe: true`; retry after the user unlocks it.

### Permission Host

Reads, `watch` streams, and writes share one warm `Cobblesmith.app` Permission Host that starts on demand and expires by itself after two idle hours (`hostIdleTimeout`, default `"2h"` in the user's config). Writes reuse a hidden secondary Messages instance that releases independently after 30 idle minutes (`messages.secondaryIdleTimeout`, default `"30m"`). `cobble stop-host` waits up to 15 seconds for an active write and cleans up its secondary Messages instances (exiting `4` with `permission_host_busy` if active work does not finish within 15 seconds, and returning `wasRunning: false` when already stopped). Use `cobble stop-host --force` for a wedged host (it signals the verified host to drain for up to 15 seconds and force-kills only if it still does not exit), and add `--restart-messages` only when the user wants primary Messages.app to quit and reopen.

### SIP-on rejections

Cobblesmith works with System Integrity Protection enabled, so actions that would need it disabled exit `2` with `unsupported_sip_on`: send-later, message effects, rich formatting, account selection, sticker reactions, delete-for-me, a Conversation title on `new`, and group rename, membership or photo changes. Another flag will not get around it; tell the user the action has to be done by hand in Messages.

## Contacts access on reads

Reads work without Contacts access and report it in `meta.contactsAccess` (`granted`, `not_determined`, `denied` or `restricted`); `watch` reports it on its `ready` line with a `contacts_degraded` warning. When it is anything but `granted`, participants show as Handles without names, and a name target exits `4` with `contacts_permission_required`. Carry on with Handles or Conversation IDs, and tell the user that running `cobble authorize` in their own interactive terminal restores names (it exits `4` from an agent shell by design).
