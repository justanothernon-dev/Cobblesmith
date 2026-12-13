---
name: messages
description: Reads, searches and watches Apple Messages Conversations (text, iMessage, SMS, RCS) and sends, replies, reacts, edits, unsends and changes read or mute state through the cobble messages CLI on macOS. Use when the user asks to check unread texts, see who they owe a reply, read or search a Messages Conversation, find someone's Conversations, send or reply to a text, react to a Message, or watch for new Messages. Not for Apple Notes, Reminders, Calendar, Contacts card edits, or Call History and Voicemail.
---

# Messages

- **One JSON document per command.** Line 1 opens with any non-default run keys (`nextCursor`, `warnings`, `contactsAccess`, `reactionsOmitted`) before `"results":[`, then one item per line. A fatal error prints `{"error": {...}}` instead.
- **Conversation, Turn, Message.** Reads return each **Conversation** with its latest 3 **Turns** (one sender's run of **Messages**), at most 50 **Messages** a page.
- **Read first, then write by ID.** Write to the **Conversation ID** you just read, so the write lands where the user was looking. Run `cobble messages <verb> --help` for full flags.

## Safety Boundary

- Reads and `watch` are passive: nothing is marked read and nothing is sent.
- Before any send or mutation, confirm the target and the exact text with the user. There is no preview mode, and a sent text cannot be reliably taken back.
- Writes need an unlocked Mac. A locked screen exits `4` with `screen_locked` and `retrySafe: true`; retry once the user unlocks it.

## Triage & Catch-up

```bash
cobble messages unread                # up to 15 unread Conversations of any age, every sender
cobble messages owe                   # 15 Conversations where someone else spoke last
cobble messages recent --since today  # today's activity, every sender
```

`owe` skips automated 1:1 senders (short codes, business senders) and reports the count in line-1 `warnings`; `unread` and `recent` never skip them. Follow `nextCursor` with `--cursor` for the next page.

## Reading a Conversation & Finding People

```bash
cobble messages who "Alex Rivera"                             # Conversations for a Contact Card name or Handle
cobble messages thread "iMessage;+;chat123" --turns 5         # the latest 5 Turns
cobble messages thread "iMessage;+;chat123" --cursor <olderCursor>  # page further back
cobble messages search "dinner"                               # Message bodies, every Conversation
cobble messages search "dinner" --in "iMessage;+;chat123"     # one Conversation, Reactions included
```

- A target is a **Conversation ID**, a **Handle** (phone number or email), a **Contact Card** name, or a group's exact title. Always quote a **Conversation ID**: its `;` ends an unquoted shell command.
- A clipped **Conversation** carries `truncated: true` and `olderCursor`. `thread` with `--since` or `--before` and no `--turns` pages the whole window through `nextCursor`.
- `search` matches **Message** bodies only; read the `thread` to see rich-card `links` and `buttons`.

## Sending, Replying & Reacting

```bash
# Send, blocked if anything arrived after the Message you read
cobble messages send --to "iMessage;+;chat123" --text "See you at 7" --expect-latest <id>
# File first, then the text, as separate Messages
cobble messages send --to "iMessage;+;chat123" --file /tmp/photo.png --text "From Saturday"
# Start a Conversation (reuses an existing one-to-one Conversation)
cobble messages new --to "+15550101" --text "Hi, it's Alex"
# Threaded reply: one item, so either a text or a file
cobble messages reply "iMessage;+;chat123" --message <id> --text "Yes, works for me"
# Reaction: heart, like, dislike, laugh, emphasize, question, or one literal emoji
cobble messages react "iMessage;+;chat123" --message <id> --reaction heart
cobble messages unreact "iMessage;+;chat123" --message <id> --reaction heart
cobble messages edit "iMessage;+;chat123" --message <id> --text "See you at 8"
cobble messages undo-send "iMessage;+;chat123" --message <id>
# State changes take one or more targets
cobble messages mark-read "iMessage;+;chat123"
cobble messages mark-unread "iMessage;+;chat123"
cobble messages mute "iMessage;+;chat123"
cobble messages unmute "iMessage;+;chat123"
# Single-target actions
cobble messages notify-anyway "iMessage;+;chat123"                # deliver through the recipient's Focus
cobble messages load-attachment "iMessage;+;chat123" --message <id>  # download an offloaded file, returns its path
```

`--message` and `--expect-latest` take a **Message** `id` from read output. A skin-tone emoji **Reaction** exits `2` with `unsupported_reaction_modifier`; use the neutral emoji. No verb sends at a later time.

## Compact Output & Safety Rules

- **Missing keys mean the default.** A missing boolean (`unread`, `truncated`, `isSelf`) is `false`; a missing `attachments`, `reactions`, `links` or `buttons` is empty.
- **`memberPreview`** names up to 8 other group members, then `, +N`. It is display-only and never a target. `thread` and `who` list every member in `participants`.
- **`latestMessageId`** is the newest **Message**, ready for `reply`, `react` or `--expect-latest` without another read.
- **Global `search` omits Reactions.** Line 1 says `reactionsOmitted: true`; search with `--in` or read the `thread` to see them.
- **Write Receipt.** Every write returns one receipt per item in `results[]`. Read `status` before telling the user anything went out: `verified` (read back from Messages, with `sentMessageId` on sends), `uncertain`, `not_sent` (never dispatched) or `failed`. Anything but `verified` exits `5`.
- **Uncertain Write.** `status: "uncertain"` carries `retrySafe: false`: the **Message** may already be on the recipient's phone. Run the receipt's `nextCommand` or `thread` and resend only what a complete exit-`0` read proves absent.
- **`--expect-latest`** (`send`, `reply`): if anything incoming arrived after that **Message**, the command exits `4` with `new_messages_arrived`, lists the unseen **Messages** in `error.newMessages` and sends nothing. Re-read and reconsider the draft.
- **`--mark-read` / `--no-mark-read`** exist only on `send`, `new`, `reply` and `react`. A verified write clears the unread badge by default (`markedRead` on the receipt); pass `--no-mark-read` to leave it.
- **SIP-on rejections.** Send-later, message effects, sticker Reactions, group renames and similar actions exit `2` with `unsupported_sip_on`. No other flag gets around it; tell the user to do it by hand in Messages.
- **Degraded Contacts access.** When line-1 `contactsAccess` is present (anything but granted), people show as **Handles** and a name target exits `4` with `contacts_permission_required`. Carry on with **Handles** or **Conversation IDs**; `cobble authorize` in the user's own terminal restores names.
- **Meaning-based search** across old **Conversations** and other Apple apps lives in `skills/search` (`cobble search`, `cobble classify`).

## Pitfalls

```bash
# Bad: the unquoted ; ends the command after "iMessage"
cobble messages thread iMessage;+;chat123
# Good
cobble messages thread "iMessage;+;chat123"

# Bad: memberPreview is display text, not a target
cobble messages send --to "Alex, Sam, +2" --text "Running late"
# Good: the Conversation id from the same read
cobble messages send --to "iMessage;+;chat123" --text "Running late"

# Bad: after an uncertain receipt, sending the same text again
cobble messages send --to "iMessage;+;chat123" --text "Running late"
# Good: inspect first, resend only if the Message is absent
cobble messages thread "iMessage;+;chat123" --turns 10
```

## Exit codes

| Exit | Meaning | Recovery |
| --- | --- | --- |
| `2` | Usage error, or an action unsupported with SIP on | Fix the command; never work around `unsupported_sip_on` |
| `3` | Target, **Message** or file not found | Re-read and correct the ID or path |
| `4` | Blocked by a guard or permission | Follow `hint`; receipts say what, if anything, went out |
| `5` | Runtime failure or an **Uncertain Write** | Inspect with `thread` before any retry |
| `10` | Ambiguous target | Show `candidates` to the user and let them pick |

A read that only partly covered its source still exits `0` with line-1 `warnings`.

## References

- Running `watch`, or catching up after a gap: read [references/watch-and-recovery.md](references/watch-and-recovery.md).
- Changing config defaults, a wedged **Permission Host** (`cobble stop-host`), the full SIP-on refusal list, or a **Reaction** readback that looks wrong: read [references/host-and-config.md](references/host-and-config.md).
