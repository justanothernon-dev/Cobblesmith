---
status: accepted
---

# Keep watch state in the consumer, not in Cobblesmith

Cobblesmith supplies Messages operations and a single passive live event stream (`cobble messages watch`), while each external consumer owns its own subscriptions, expiry windows, conditions, checkpoints, deduplication, wake rules, and notifications. After machine sleep, process restarts, or database restores, the consumer reconciles missed changes using `cobble messages watch --after-rowid <N>` for new rows alongside timestamp-windowed `recent --since` / `thread --since` reads for edits, unsends, and read-state changes.

## Considered Options

- **Stateless NDJSON `watch` stream + consumer-owned checkpoints and reconciliation (chosen):** Keeps Cobblesmith free of persistent orchestration state, extra network dependencies (`SwiftNIO`), and standing daemons while giving every consumer deterministic row-ID replay for new messages and fast history reads for in-place mutations.
- **Embed subscription storage, wake rules, or a local HTTP wake server inside Cobblesmith:** Rejected because it duplicates orchestration logic already owned by callers, introduces a listening port and authentication surface, and binds Cobblesmith to one consumer's workflow model.

## Consequences

- `cobble messages watch` writes one compact JSON event per line to stdout (emitting a `ready` frame carrying `highWaterRowId` after any `--after-rowid` replay frames and startup warnings, before live events) and stores zero watch state on disk.
- Live events are treated as low-latency notifications rather than a durable replay log; consumers combine `--after-rowid` (new rows) with timestamped history reads (edits, unsends, and unread changes) to recover cleanly across downtime.

## Changelog

- 2026-12-05: `cobble messages watch` adopts the shared Message shapes from the CLI output contract (ADR 0012). `message.upserted` and `message.updated` carry the Message with `from` (`handle`, `name`, `isSelf` when true) and grouped `reactions` (`count`, `emoji`, `senders`); `reaction.upserted` and `reaction.deleted` carry `reaction: {emoji, sender}`; only `conversation.updated` keeps `participants`. Frames are encoded with the same Foundation `JSONEncoder` as every other command, so default-false Message flags are omitted while `unread`, `muted` and `pinned` keep a meaningful `false` on `conversation.updated`. The frame grammar, the nine event types, `--after-rowid` replay and the consumer-owned state decision are unchanged, and `watch` has no `--view` flag.
- 2026-12-07: [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md) narrows "Keeps Cobblesmith free of persistent orchestration state, extra network dependencies (`SwiftNIO`), and standing daemons" and "introduces a listening port and authentication surface" to `cobble` and the Permission Host. The separate, opt-in `cobble-ml` executable links `SwiftNIO` and serves a loopback-only, compute-only Model Listener; watch state stays with the consumer.
