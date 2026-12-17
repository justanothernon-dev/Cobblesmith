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
cobble messages send 'iMessage;+;chat123' --text 'Seven works.' --text 'See you there.'
cobble messages send 'iMessage;+;chat123' --file ./photo.jpg --text 'Here it is.'
cobble messages send 'iMessage;+;chat123' --reply-to 'msg-7' --expect-latest 'msg-9' --text 'Seven works.'
cobble messages new --to +14155550199 --text 'Five minutes out.'
cobble messages react 'iMessage;+;chat123' --message 'msg-7' --reaction '❤️'   # --remove to undo
cobble messages edit 'iMessage;+;chat123' --message 'msg-8' --text 'Eight works.'
cobble messages unsend 'iMessage;+;chat123' --message 'msg-8'
cobble messages update 'iMessage;+;chat123' --read true                        # or --muted true (one field per call)
cobble messages load-attachment 'iMessage;+;chat123' --message 'msg-7'
```

## Notes

- **Before messaging other people:** inspect the thread with `get` (target its `id`, not `list`'s `memberPreview`), and confirm recipients or text when either wasn't explicitly specified. Proactive or automated updates to your own Self-Conversation send directly.
- **Handles for `new --to`:** pass phone or email Handles (find them via `list --with` or the contacts skill).
- **Stale-reply guard:** pass `--expect-latest <newest-msg-id>` when sending a drafted reply after a pause so `cobble` stops if newer texts arrived.
- **Uncertain writes:** if a receipt returns `status: "uncertain"`, check what landed with its `nextCommand` before retrying.
- **Read state:** `send`, `new`, `react`, and downloading an offline attachment via `load-attachment` mark the Conversation read by default (pass `--mark-read false` on sends or reactions to skip).

## References

- Streaming `watch` and gap catch-up: [references/watch-and-recovery.md](references/watch-and-recovery.md)
- Defaults, stuck host (`cobble stop-host`), and reaction/unmute quirks: [references/host-and-config.md](references/host-and-config.md)
- Semantic search across Messages and other Apple apps: the search skill (`cobble search "dinner"`).
