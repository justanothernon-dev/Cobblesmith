---
status: accepted
---

# Keep watch state in the consumer, not in GrannySwift

GrannySwift supplies Messages operations and a single passive live event stream (`granny messages watch`), while each external consumer owns its own subscriptions, expiry windows, conditions, checkpoints, deduplication, wake rules, and notifications. After machine sleep, process restarts, or database restores, the consumer reconciles missed changes using `granny messages watch --after-rowid <N>` for new rows alongside timestamp-windowed `recent --since` / `thread --since` reads for edits, unsends, and read-state changes.

## Considered Options

- **Stateless NDJSON `watch` stream + consumer-owned checkpoints and reconciliation (chosen):** Keeps GrannySwift free of persistent orchestration state, extra network dependencies (`SwiftNIO`), and standing daemons while giving every consumer deterministic row-ID replay for new messages and fast history reads for in-place mutations.
- **Embed subscription storage, wake rules, or a local HTTP wake server inside GrannySwift:** Rejected because it duplicates orchestration logic already owned by callers, introduces a listening port and authentication surface, and binds GrannySwift to one consumer's workflow model.

## Consequences

- `granny messages watch` writes one compact JSON event per line to stdout (emitting a `ready` frame carrying `highWaterRowId` after any `--after-rowid` replay frames and startup warnings, before live events) and stores zero watch state on disk.
- Live events are treated as low-latency notifications rather than a durable replay log; consumers combine `--after-rowid` (new rows) with timestamped history reads (edits, unsends, and unread changes) to recover cleanly across downtime.
