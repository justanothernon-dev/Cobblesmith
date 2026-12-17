---
name: messages
description: Reads, searches, and watches Apple Messages Conversations (texts, iMessage, SMS, RCS) and sends, replies, reacts, edits, unsends, and updates read or mute state via cobble messages. Use when the user asks to check unread texts, find who is waiting on a reply, read a thread, look up a login code, send or answer a text, or react to a Message. Not for Call History or Voicemails (the phone skill); for meaning search across apps, use the search skill.
---

# Messages

`cobble messages` has four reads (`list`, `get`, `search`, `watch`) and seven writes (`send`, `new`, `react`, `edit`, `unsend`, `update`, `load-attachment`). Each verb's `--help` (for example `cobble messages react --help`) lists its flags, defaults, Reaction names and invalid combinations.

Each one-shot command prints one JSON document: line 1 holds non-default run keys (`nextCursor`, `warnings`, `contactsAccess`, `reactionsOmitted`), then one result per line. `watch` is the exception: it streams one JSON event per line.

## What needs the user's go

Reads and `watch` are passive. For an existing Conversation, read it first and use its quoted `id`. For `new`, check the exact recipient Handles against the recipients the user named. A draft stays in chat.

For a send, new Conversation, Reaction change, edit, or unsend to another person, use the exact destination and effect the user authorized. If either is missing, show the proposed recipients, Message, text, and files and get approval before acting. An exact request already supplies that approval. Proactive or automated updates to the user's own Self-Conversation send directly without pausing for confirmation.

Apply requested read and mute changes directly. Marking read can send a read receipt, and by default `send`, `new` and an applied Reaction mark the Conversation read once every item is verified; `--mark-read false` skips that step, though opening the Conversation can still mark it read. Writes need an unlocked Mac.

## Choosing a read

- `list` returns the newest 15 Conversations, each with its latest 3 Turns. Filters combine: `--unread`, `--owe` (someone else sent the last Message), `--with` (a Handle or Contact Card name, direct and group Conversations), `--no-groups`, `--since` and `--before`.
- `--owe` skips automated one-to-one senders such as short codes and counts them in `warnings`. Plain `list` or `--unread` keeps them, which is what a login-code lookup needs.
- `get` returns one Conversation with its current `participants` and full Messages; use it to check a group's members or the newest Message before replying. `memberPreview` on `list` is display text, never a target.
- Times: `--since` is inclusive, `--before` exclusive, and a date-only `--before 2030-05-15` includes that whole day.
- `nextCursor` on line 1 continues the same command. On `list`, a clipped preview's `olderCursor` continues that Conversation with `get ID --cursor`.

```bash
# Include short codes when looking for a login code
cobble messages list --unread

# Narrow reply triage to unread Conversations with this person
cobble messages list --unread --owe --with "Alex Rivera" --since 2d

# Check the roster and the current Message before choosing a reply
cobble messages get 'iMessage;+;chat123'

# Find matching text, with Reaction evidence, in one Conversation
cobble messages search "dinner" --in 'iMessage;+;chat123'
```

Quote every Conversation ID in single quotes: its `;` ends an unquoted shell command.

## Writing

```bash
# Answer one Message, stopping if newer incoming Messages arrived after the one the user saw
cobble messages send 'iMessage;+;chat123' --reply-to 'msg-7' --expect-latest 'msg-9' --text 'Seven works.'

# Apply one state change to two existing Conversations
cobble messages update 'iMessage;+;chat123' 'iMessage;+;chat456' --muted true
```

- `send` takes the Conversation ID only. It sends `--file` first, then each `--text` in order; with `--reply-to` every item answers the same Message.
- `new --to` takes phone or email Handles. Find a person's Handle with `list --with` first; if no Conversation exists yet, look up their phone or email with the contacts skill. Several existing Conversations with exactly those members stop with `candidates`; send to the one the user means by ID.
- `update` sets one field per call: `--read true|false` or `--muted true|false`. Run a second `update` for the other field.
- `load-attachment` returns an already-local file without opening Messages. Downloading opens the Conversation in a hidden Messages window, which may mark it read; if the user needs it to stay unread, pause before downloading.

## Reading Write Receipts

Check for a root `error` first. Otherwise inspect each Write Receipt in order, including the cleanup fields on the last one (`markedRead`, `warning`). Report only the effect a receipt proves: `verified`, `not_sent` (never dispatched, `retrySafe: true`), `failed` (that ID never resolved) or `uncertain`.

After an Uncertain Write, run the receipt's `nextCommand` and page through the attempt, checking `warnings` and `nextCursor`. Keep unresolved items uncertain. Never automatically replay a send or a batch. If `new_messages_arrived` blocked a send, read the Messages in `error.newMessages` and reconsider the draft with the user.

Exit codes: `2` usage, `3` not found, `4` permission or guard (follow `hint`), `5` runtime failure or an uncertain or partial write (receipts in `results`), `10` ambiguous (show `candidates` and let the user pick). A read with coverage gaps exits `0` with `warnings`. When line 1 carries `contactsAccess`, people appear as Handles and names cannot resolve; carry on with Handles or IDs, or ask the user to run `cobble authorize`.

## References

- Running `watch`, or catching up after a gap: read [references/watch-and-recovery.md](references/watch-and-recovery.md).
- Changing defaults, a host that seems stuck (`cobble stop-host`), an unmute or download receipt to interpret, or a Reaction readback that disagrees with its receipt: read [references/host-and-config.md](references/host-and-config.md).
- Searching by meaning across Messages and other apps: use the search skill (`cobble search`).
