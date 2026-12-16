# Watch and gap recovery

Read this when running `cobble messages watch` or catching up after downtime.

## Live-only stream

```bash
cobble messages watch                                   # every Conversation, every event type
cobble messages watch --in 'iMessage;+;chat123' --events message.upserted,reaction.upserted
```

`watch` is passive and live-only. It prints one JSON object per line until interrupted, `ready` first, and replays nothing from before `ready`. No watch state is kept on disk, so the consumer owns checkpoints and deduplication. `ready` and `warning` always pass an `--events` filter.

## Event frames

Every frame carries `type` and `timestamp`; all but `ready` and `warning` carry `conversationId`.

```json
{"type":"ready","timestamp":"2026-12-01T09:00:00Z","contactsAccess":"granted"}
{"type":"message.upserted","timestamp":"2026-12-01T09:00:05Z","conversationId":"iMessage;+;chat123","rowId":4211,"message":{"id":"msg-1","at":"2026-12-01T09:00:05Z","from":{"handle":"+15550101","name":"Alex Rivera"},"text":"Dinner at 7?"}}
{"type":"reaction.upserted","timestamp":"2026-12-01T09:00:09Z","conversationId":"iMessage;+;chat123","messageId":"msg-1","reaction":{"emoji":"heart","sender":{"handle":"+15550101","name":"Alex Rivera"}}}
{"type":"conversation.updated","timestamp":"2026-12-01T09:00:10Z","conversationId":"iMessage;+;chat123","unread":true,"muted":false,"pinned":false,"participants":[{"handle":"+15550101","name":"Alex Rivera"}]}
{"type":"warning","timestamp":"2026-12-01T09:05:00Z","code":"watch_buffer_overflow","message":"..."}
```

| Type | Payload |
| --- | --- |
| `ready` | `contactsAccess`; a `contacts_degraded` warning follows when it is not `granted` |
| `message.upserted`, `message.updated` | `message`, exactly as `get` returns it, with `from`, grouped `reactions` (`emoji`, `senders`), `links` and `buttons` |
| `reaction.upserted`, `reaction.deleted` | `messageId` and `reaction: {emoji, sender}` |
| `conversation.updated` | `unread`, `muted`, `pinned`, `title` and `participants`; the only frame with `participants` |
| `warning` | `code` and `message` |

`message.deleted` (with `messageId`) and `conversation.deleted` complete the nine event types.

## Catching up after a gap

1. Start `cobble messages watch` and buffer every line from `ready` on.
2. Read `cobble messages list --since 2026-12-01T09:00:00Z` to its last page (no other filters, so nothing is skipped), then `cobble messages get 'iMessage;+;chat123' --since 2026-12-01T09:00:00Z` for each **Conversation** it lists, following `nextCursor` through the 50-**Message** pages to the end. Use the same absolute time on every call and overlap the last checkpoint slightly.
3. Apply that snapshot first, then the buffered lines in arrival order, matching **Messages** by `id` so a **Message** in both counts once and the later line wins.

## Gap limits

Catch-up cannot recover:

- **Conversations** deleted during the gap.
- Mute, pin, read or title changes.
- A reaction-only or attachment-only change on an older **Message** with no other activity.

## Warnings and exits

- `watch_buffer_overflow`: a watcher more than 256 frames behind gets this one `warning` and exits `5`. A lost **Permission Host** connection also exits `5`. Restart and catch up as above.
- `unkeyed_reaction_removal`: a **Reaction** was removed but which one is unknown; re-read that **Message** with `get`.
