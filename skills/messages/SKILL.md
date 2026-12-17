---
name: messages
description: Read, search, watch, and send Apple Messages (iMessage, SMS, RCS) via cobble messages.
---

# Messages

Run `cobble messages send --help` (or any verb with `--help`) for all flags. Quote Conversation IDs in single quotes (`;` breaks unquoted shells). Writes need an unlocked Mac; reads and `watch` work locked.

## Read & search

```bash
cobble messages list --unread                          # includes short codes (login codes)
cobble messages list --unread --owe --since 2d         # threads waiting on your reply
cobble messages get "Alex Rivera" --limit 15           # ID, Handle, Contact name, or group title (default 3 turns)
cobble messages search "dinner" --in "Alex Rivera" --since 30d --media-only
```

## Send & manage

```bash
cobble messages send 'iMessage;+;chat123' --text 'Seven works.' --text 'See you there.'             # marks read (--mark-read false skips)
cobble messages send 'iMessage;+;chat123' --file ./photo.jpg --text 'Here it is.'                    # attach file + optional text
cobble messages send 'iMessage;+;chat123' --reply-to 'msg-7' --expect-latest 'msg-9' --text 'Seven works.'  # stops if newer texts arrived
cobble messages new --to +14155550199 --text 'Five minutes out.'                                    # phone/email Handle (list --with or contacts skill)
cobble messages react 'iMessage;+;chat123' --message 'msg-7' --reaction '❤️'                         # --remove to undo; --mark-read false skips read
cobble messages edit 'iMessage;+;chat123' --message 'msg-8' --text 'Eight works.'
cobble messages unsend 'iMessage;+;chat123' --message 'msg-8'
cobble messages update 'iMessage;+;chat123' --read true                                             # or --muted true (one field per call)
cobble messages load-attachment 'iMessage;+;chat123' --message 'msg-7'                              # opens thread (may mark read)
```

## Notes

- **Before messaging other people:** inspect the thread with `get` (target its `id`, not `list`'s `memberPreview`), and confirm recipients or text when either wasn't explicitly specified. Proactive or automated updates to your own Self-Conversation send directly.
- **Uncertain writes:** if a write returns `status: "uncertain"`, check what landed with its `nextCommand` before retrying.
- **References:** streaming `watch` and catch-up: [references/watch-and-recovery.md](references/watch-and-recovery.md) · defaults, stuck host (`cobble stop-host`), and quirks: [references/host-and-config.md](references/host-and-config.md) · cross-app search: the search skill (`cobble search "dinner"`).
