---
status: accepted
---

# Keep watch state in the consumer, not in Cobblesmith

Cobblesmith supplies Messages operations and a single passive live event stream (`cobble messages watch`), while each external consumer owns its own subscriptions, expiry windows, conditions, checkpoints, deduplication, wake rules, and notifications. The stream is live-only. After machine sleep, process restarts, or database restores, the consumer reconciles missed changes with timestamp-windowed `list --since` / `get --since` reads.

## Considered Options

- **Stateless NDJSON `watch` stream + consumer-owned checkpoints and reconciliation (chosen):** Keeps Cobblesmith free of persistent orchestration state, extra network dependencies (`SwiftNIO`), and standing daemons while giving every consumer fast history reads to recover what it missed.
- **Embed subscription storage, wake rules, or a local HTTP wake server inside Cobblesmith:** Rejected because it duplicates orchestration logic already owned by callers, introduces a listening port and authentication surface, and binds Cobblesmith to one consumer's workflow model.

## Consequences

- `cobble messages watch` writes one compact JSON event per line to stdout, with `ready` first, and stores zero watch state on disk. Nothing from before `ready` is replayed.
- Live events are low-latency notifications rather than a durable log. A consumer covers a gap in this order:
  1. Start `watch` and wait for `ready`, buffering every later line.
  2. Read `list --since <last-seen-time>` (no other filters) to the last page, then `get <id> --since <last-seen-time>` for each Conversation listed, following `nextCursor` through its 50-Message pages to the end.
  3. Merge by applying that snapshot first, then the buffered live frames in arrival order, keyed by Message `id`, so duplicates collapse and the later frame wins.
- Loss policy: this does not recover Conversations deleted during the gap, mute, pin, read or title state changes, or reaction-only and attachment-only changes to older Messages.
- Each subscriber has a bounded queue of 256 frames, filtered by `--in` and `--events` before queueing. Overflow drops the queued frames, emits one terminal `warning` with `code: "watch_buffer_overflow"`, and exits `5` without affecting other subscribers. A broken host connection also exits `5`.

## Changelog

- 2026-12-05: `cobble messages watch` adopts the shared Message shapes from the CLI output contract (ADR 0012). `message.upserted` and `message.updated` carry the Message with `from` (`handle`, `name`, `isSelf` when true) and grouped `reactions` (`count`, `emoji`, `senders`); `reaction.upserted` and `reaction.deleted` carry `reaction: {emoji, sender}`; only `conversation.updated` keeps `participants`. Frames are encoded with the same Foundation `JSONEncoder` as every other command, so default-false Message flags are omitted while `unread`, `muted` and `pinned` keep a meaningful `false` on `conversation.updated`. The frame grammar, the nine event types, `--after-rowid` replay and the consumer-owned state decision are unchanged, and `watch` has no `--view` flag.
- 2026-12-07: [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md) narrows "Keeps Cobblesmith free of persistent orchestration state, extra network dependencies (`SwiftNIO`), and standing daemons" and "introduces a listening port and authentication surface" to `cobble` and the Permission Host. The separate, opt-in `cobble-ml` executable links `SwiftNIO` and serves a loopback-only, compute-only Model Listener; watch state stays with the consumer.
- 2026-12-09: `watch` became live-only. `--after-rowid` replay and the `highWaterRowId` and `replayed` fields were removed, superseding the replay clauses of earlier entries; gap recovery is the sequence above. The nine event types and consumer-owned state are unchanged.
- 2026-12-12: The catch-up read became paged. `thread <id> --since <last-seen-time>` returns the window 50 Messages a page and the consumer follows `nextCursor` to the end, replacing the retired single-call flag that returned the whole window at once. The merge order and loss policy are unchanged.
- 2026-12-16: The Messages CLI cutover to 11 verbs renames the catch-up reads to `list --since` and `get --since` (both half-open `[since, before)`) and `watch --chat` to `watch --in`. Grouped `reactions` in `message.*` frames drop `count` (it always equalled `senders.length`). `watch` stays live-only: a `--since` replay flag was considered and left out, so this decision is unchanged.
