---
name: texting
description: Reads, searches and watches Apple Messages Conversations, and sends, replies, reacts, edits, unsends and changes read or mute state, through the `cobble messages` CLI on macOS. Use to check unread or unanswered texts, read or search a Conversation, find someone's Conversations, or send or change a Message. Not for Apple Notes, Reminders, Calendar or editing Contacts cards.
---

# Texting

`cobble messages <verb> --help` lists every flag; this file holds what the help leaves out. Each command prints one JSON document on stdout: line 1 opens it with any non-default run keys (`nextCursor`, `warnings`, `contactsAccess` when not `granted`, `reactionsOmitted` when true) before `"results":[`, then one item per line. A fatal error prints `{"error": {...}}` instead. `watch` prints one JSON object per line.

## Verbs

- **Read (7, passive: nothing is marked read):** `unread`, `recent`, `owe` (Conversations where someone else sent the newest Message), `thread`, `search`, `who` (Conversations for a Contact Card name or Handle) and `watch` (live events until interrupted).
- **Write (13):** `send`, `reply`, `react`, `unreact`, `edit`, `undo-send`, `new`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`, `load-attachment`.
- **Housekeeping (top-level):** `cobble stop-host`.

That is the whole surface. For today's activity use `recent --since today`; for the latest exchange use `thread <target> --turns 1`. For meaning-based search across historic Conversation slices and other Apple apps (or on-device classification), use `skills/search` (`cobble search`, `cobble classify`). No verb lists Send Later messages or sends at a later time, so tell the user a delayed send has to be arranged outside this CLI.

`unread`, `recent` and `owe` include every sender, codes and businesses too. `unread` returns up to 15 Conversations of any age, manually marked-unread ones included.

`unread`, `recent`, `owe` and `thread` return the latest 3 Turns of each Conversation; `thread <target> --turns <n>` asks for more. Every page holds at most 50 Messages per Conversation, shared across its Turns. `thread --since` or `--before` without `--turns` covers every Turn in the window, 50 Messages a page; follow `nextCursor` to the end. `owe` returns 15 Conversations by default and skips automated 1:1 senders (Apple Business Handles, 3-6 digit short codes, lettered SMS sender IDs such as `UBER`) before loading them, reporting `Skipped <N> automated 1:1 Conversations.` in line-1 `warnings`; `unread` and `recent` never skip them. A clipped Conversation carries `truncated: true` and `olderCursor`; run `thread <id> --cursor <olderCursor>` to read further back.

`search` matches Message bodies, so a word that appears only in a rich card's title is not a hit; read the Conversation with `thread` to see its `links` and `buttons`.

## Reading output

- **Missing keys mean the default.** A missing boolean (`unread`, `markedUnread`, `truncated`, `isDeleted`, `voiceNote`, `loading`, `isSelf`) is `false`; a missing `attachments`, `reactions`, `links` or `buttons` is empty.
- **One shape everywhere.** Every read returns the same Message shape: attachments carry `id`, `type`, `fileName`, `fileSize`, `path` (when the file is on disk), `voiceNote`, `loading`, and a Message carries `links` (`url`, `title`) and `buttons` (`label`, `url`; rich business cards) whenever it has them. `thread` and `who` list every member in `participants`; `unread`, `recent`, `owe` and `search` leave it out, so read `thread` or `who` when you need a member list.
- **Conversations.** `participantCount` counts everyone including the user. `title` appears only when the Conversation has a real title; every group, titled or not, gets a `memberPreview` (up to 8 other members, then `, +N`), which is for display only and never a command target. `latestMessageId` is the newest Message, ready for `reply`, `react` or `--expect-latest` without another `thread` read. `turns` can be empty, so check before reading the last Turn.
- **Turns and Messages.** Each Turn carries its sender once in `from` (`handle`, `name` when known). Messages outside a Turn (`search` hits, `watch` frames) carry their own `from`. `reactions` are grouped as `{"count", "emoji", "senders"}` with sender names, or Handles when unnamed. A classic tapback's `emoji` is its key (`heart`, `like`, `dislike`, `laugh`, `emphasize`, `question`), a custom reaction is the literal emoji (`😂`, `❤️`), and and a sticker reaction (`"sticker": "🖼️"`) arrives with `emoji` set to `🖼️`.
- **Global `search` omits reactions.** Without `--in`, line 1 says `reactionsOmitted: true`, so a hit with no `reactions` proves nothing; search with `--in` or read the `thread` to see them.
- **Attachment `path`.** Present when the file is readable on disk, PNG images included. An attachment still offloaded has none (see `load-attachment`), and Digital Touch, Handwriting and sticker content has no file to open.
- **`watch` frames.** `message.*` frames carry the Message with `from` and grouped `reactions`; `reaction.*` frames carry `reaction: {emoji, sender}`; only `conversation.updated` carries `participants`. Messages render exactly as `thread` returns them, `links` and `buttons` included.

## Watch and catching up

`watch` is live-only: it prints `ready` first and replays nothing from before it. To cover a gap since your last run:

1. Start `watch` and buffer every line from `ready` on.
2. Read `recent --since <last-seen-time>`, following `nextCursor` to the end, then `thread <id> --since <last-seen-time>` for each Conversation it lists, following its `nextCursor` to the end.
3. Apply that snapshot first, then the buffered lines in arrival order, matching Messages by `id` so a Message in both counts once and a later line wins.

This cannot recover Conversations deleted during the gap, mute, pin, read or title changes, or a reaction or attachment change on an older Message with no other activity.

A watcher that falls more than 256 frames behind gets one `warning` with `code: "watch_buffer_overflow"` and exits `5`; a lost Permission Host connection also exits `5`. In both cases restart and catch up as above. An `unkeyed_reaction_removal` warning means a reaction was removed but which one is unknown; re-read that Message.

## Targets and IDs

- A target is a Conversation ID, a Handle (phone number or email), a Contact Card name, or a group Conversation's exact title (any case). Read first, then write with the `id` of the Conversation you read, so the write lands in the Conversation the user saw.
- A name that matches several Conversations or Contact Cards exits `10` with `candidates`, including a group title that is also a Contact Card name or another group's title. A Contact Card candidate with no Conversation carries its Handle as `id` and is reachable only through `new --to`. Unless prior context in the session uniquely identifies one candidate, show the candidates to the user and ask them to pick before writing; choosing silently can text the wrong person.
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

A read that could only partly cover its source still exits `0`: line 1 carries `warnings` (and `contactsAccess` when Contacts is degraded), and the other results are still good. Exit `5` on a write command means a batch partial failure or an Uncertain Write; its root has `results`, while a fatal error has `error`.

## Writes

Every write returns a **Write Receipt** per item in `results[]`. Read `status` on each receipt before telling the user anything was sent:

- `verified`: the write was read back from Messages (for `notify-anyway`, Messages accepted the Focus override action because `chat.db` stores no persisted flag for it). `sentMessageId` is the new Message.
- `uncertain`: the write reached Messages but could not be proven.
- `not_sent`: this item was never dispatched, usually because an earlier item stopped the run.
- `failed`: a target of a multi-target verb (`mark-read`, `mark-unread`, `mute`, `unmute`) could not be resolved. Read its `error` and check the remaining receipts.

Any receipt other than `verified` exits `5` with every receipt in `results`. Multi-target verbs run one target at a time: an `uncertain` one stops the run and the rest are `not_sent`. A missing `markedRead`, `created` or `retrySafe` is absent, while an explicit `false` is meaningful.

**Uncertain Write.** When a write command returns any receipt with `status: "uncertain"` (which exits `5` with `results`), the Message may already be on the recipient's phone. Run the receipt's `nextCommand` (which shell-quotes Conversation IDs containing `;`, or runs `cobble messages recent` after `new`) and inspect the Conversation before deciding anything. Never retry an Uncertain Write blind: a duplicate text to a real person cannot be reliably taken back. Before concluding an item did not send, confirm the inspection read exited `0` with no line-1 `warnings`, pass `--turns 10` if newer traffic could push the item past the default 3-Turn window, and for `reply` check whether the Message landed on the wrong `threadRootId` (never resend an already-delivered reply; report it to the user instead). Only resend items that a complete exit-`0` read proves are absent.

- **Confirm before sending.** There is no preview mode. When the target came from a name or the user has not seen the exact text, show them both first.
- **`--expect-latest <messageId>`** (`send`, `reply`) takes the newest Message you read. If anything incoming arrived after it, the command exits `4` with `new_messages_arrived` and the unseen Messages in `error.newMessages`, and sends nothing. Pass it whenever the draft answers what you read, then re-read and reconsider the draft when it blocks, because the reply may no longer fit.
- **Ordered send.** `send --file <path> --text A --text B` delivers the file first, then each text in order, as separate Messages with one receipt each. The run stops at the first `uncertain` item and marks the rest `not_sent`.
- **`reply` sends one item.** `--file` together with `--text` exits `2`; send two `reply` commands, because one threaded reply can carry only one item.
- **Reactions.** `--reaction` takes `heart`, `like`, `dislike`, `laugh`, `emphasize`, `question`, or one literal emoji. Skin-tone variants exit `2` with `unsupported_reaction_modifier`; use the neutral emoji. Sticker reactions are refused. Beeper's mapping can show the wrong reaction as removed on a later scoped read when one person has several on a Message; the receipt is checked against `chat.db`, so trust it.
- **`new`.** A recipient who already has a one-to-one Conversation gets an ordinary send there (`created: false`). A new group that cannot be read back is `uncertain`.
- **`load-attachment <target> --message <id>`** downloads an offloaded attachment and returns its `attachments` with `path`. `downloaded: false` means it was already on disk and Messages was not touched. Downloading opens the Conversation in the hidden Messages instance, which may mark it read.
- **`mark-unread`** needs at least one incoming Message; otherwise it exits `4` with `cannot_verify_unread_state`.
- **Unread badge.** A verified `send`, `reply` or `react` also clears the Conversation's unread badge (`markedRead` on the receipt). Pass `--no-mark-read` when the user wants it left unread.
- **Unlocked screen.** Writes need the Mac unlocked. A locked screen exits `4` with `screen_locked` and `retrySafe: true`; retry after the user unlocks it.

### Permission Host

Reads, `watch` streams, and writes share one warm `Cobblesmith.app` Permission Host that starts on demand and expires by itself after two idle hours (`hostIdleTimeout`, default `"2h"` in the user's config). Writes reuse a hidden secondary Messages instance that releases independently after two idle hours. `--direct` is refused for every `messages` command (exit `4`, `direct_not_allowed`). `cobble stop-host` waits up to 15 seconds for an active write and cleans up its secondary Messages instances (exiting `4` with `permission_host_busy` if active work does not finish within 15 seconds, and returning `wasRunning: false` when already stopped). Use `cobble stop-host --force` for a wedged host (it signals the verified host to drain for up to 15 seconds and force-kills only if it still does not exit), and add `--restart-messages` only when the user wants primary Messages.app to quit and reopen.

### Config

`~/.config/cobble/config.json` holds the user's Messages defaults:

```json
{ "messages": { "autoMarkRead": true, "secondaryIdleTimeout": "2h" } }
```

`autoMarkRead` sets whether a verified write clears the unread badge; `secondaryIdleTimeout` takes a duration or `"never"`.

### SIP-on rejections

Cobblesmith works with System Integrity Protection enabled, so actions that would need it disabled exit `2` with `unsupported_sip_on`: send-later, message effects, rich formatting, account selection, sticker reactions, delete-for-me, a Conversation title on `new`, and group rename, membership or photo changes. Another flag will not get around it; tell the user the action has to be done by hand in Messages.

## Contacts access on reads

Reads work without Contacts access and report it as line-1 `contactsAccess` plus a warning whenever it is not `granted` (`not_determined`, `denied` or `restricted`; absent means granted); `watch` reports it on its `ready` line with a `contacts_degraded` warning. When it is anything but `granted`, participants show as Handles without names, and a name target exits `4` with `contacts_permission_required`. Carry on with Handles or Conversation IDs, and tell the user that running `cobble authorize` in their own interactive terminal restores names (it exits `4` from an agent shell by design).
