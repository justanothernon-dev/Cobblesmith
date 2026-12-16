---
status: accepted
---

# Use Beeper `platform-imessage` as the sole Messages Swift package

Cobblesmith keeps System Integrity Protection enabled across every capability and needs full Messages reads, writes, targeted replies, reactions, and live events. We link `beeper/platform-imessage` (`IMessage` + `PlatformSDK`) as our sole Messages Swift package inside an isolated `CobbleMessages` module, paired with `SmithIdentity`'s `ContactResolver` and a narrow read-only system `SQLite3` helper for indexed Handle/title/GUID narrowing, unread/latest-message checks, and proof of writes that Beeper cannot confirm by itself.

## Considered Options

- **Link `beeper/platform-imessage` alone + narrow read-only system `SQLite3` helper (chosen):** Preserves one upstream Messages adapter, one set of decoded message/attachment/reaction models, and zero third-party SQLite dependency while covering the specific read gaps Beeper omits.
- **Link `IMsgCore` (`openclaw/imsg`) alongside `beeper/platform-imessage`:** Rejected because `IMsgCore`'s plain SIP-on tier still requires Beeper for targeted writes, duplicates `SmithCore`'s contact resolution, splits reads across two overlapping `chat.db` adapters, and fails to compile beside `beeper/platform-imessage` under SwiftPM because both package graphs declare a target named `SQLite`.
- **Build a full custom `chat.db` read engine on `SQLite3`:** Rejected to avoid re-implementing and maintaining Apple's `attributedBody`, attachment path, reaction, and unread decoding outside the vendor package.

## Consequences

- `PlatformSDK` types, Swift 5 isolation, single-instance `PlatformAPI` lifecycle, and `beeper/platform-imessage`'s exact `swift-syntax` pin stay encapsulated behind `CobbleMessages`'s `Sendable` interface and an internal live/fixture adapter seam.
- Ordinary reads, rich decoding, live events, and SIP-on writes run through Beeper; the read-only `SQLite3` helper stays strictly scoped to indexed GUID/date/Handle/title/row-ID narrowing, unread and latest-sender checks, write verification (Conversation membership, reaction rows, newer incoming Messages), and the Semantic Index scan.
- Note on upstream read-open behavior: Cobblesmith's own `SQLiteChatStore` strictly opens `chat.db` with `SQLITE_OPEN_READONLY` and `PRAGMA query_only = ON`, and no read or `watch` verb ever touches Messages UI or read receipts. Pinned upstream `beeper/platform-imessage` (`0.26.6`) calls `IMDatabase(createIndexes: true)` on first open to ensure its helper indexes exist (`CREATE INDEX IF NOT EXISTS`).

## Changelog

- Dropped Apple Messages Scheduled Message (`Send Later`) listing from Wave 1 `CobbleMessages`; when a delayed send is needed it is scheduled through an external scheduler. This narrows the read-only `SQLite3` helper (`SQLITE_OPEN_READONLY` + `PRAGMA query_only = ON`) strictly to PNG local path fallback, indexed GUID/date/handle/row-ID pre-filtering, and fast unread/latest-message checks; it no longer reads Scheduled Messages (`date >= now` with an `attributedBody` text fallback).
- 2026-12-08: Moved the exact pin from `0.26.3` to `0.26.6` (BetterSwiftAX `0.3.0` → `0.5.0` transitively). The upstream read-open note above still holds: `PlatformAPIDatabase` opens `IMDatabase(createIndexes:)` on first use. (Upstream's own `MacPermissions.validateDatabaseAccess()` also opens it with `createIndexes: true`, but Cobblesmith never calls it; `cobble doctor` keeps its own passive Full Disk Access probe.)
- 2026-12-08: The read-only `SQLite3` helper also pre-filters by Conversation title (`chat.display_name`, the source of Beeper's `title`) so group-title targets never list every Conversation, and the fast latest-message check now reports who sent the newest visible non-reaction row so `owe` can drop Conversations answered with rows Beeper cannot map (such as Apple Cash).
- 2026-12-09: Reads, search and watch are Beeper-first. Every search runs through Beeper's `searchMessages`, list reads page `getThreads` lazily, and the SQLite PNG path fallback is replaced by decoding the file path from Beeper's own hex-encoded `asset://` URL, so the helper no longer reads attachments. `watch` is live-only and keeps no SQLite replay reader. Writes verify through Beeper's returned Messages plus read-only `chat.db` proof for reactions and Conversation membership.
- 2026-12-16: The read-only `SQLite3` helper gains one bounded selection for `cobble messages list --before`: each Conversation's latest original join date inside `[since, before)`, with legacy Cocoa-seconds and nanosecond dates normalized before the maximum and Recently Deleted Conversations excluded. Beeper's thread date is the newest Message overall, so a Conversation answered after the bound would otherwise sort by, or hide behind, activity outside the window. Beeper still hydrates the selected Conversations in batches of 25 and decodes every Message. Edit and retraction change predicates use the same two-encoding range. Measured on one live store: `EXPLAIN QUERY PLAN` uses `chat_message_join_idx_message_date_only` for both encodings; a one-day window took about 4 ms and an all-history `--before` scan about 0.45 s. Writes to an existing Conversation now resolve its exact Conversation ID only.
