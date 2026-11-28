---
status: accepted
---

# Use Beeper `platform-imessage` as the sole Messages Swift package

GrannySwift keeps System Integrity Protection enabled across every capability and needs full Messages reads, writes, targeted replies, reactions, and live events. We link `beeper/platform-imessage` (`IMessage` + `PlatformSDK`) as our sole Messages Swift package inside an isolated `GrannyMessages` module, paired with `GrannyCore`'s `ContactResolver` and a narrow read-only system `SQLite3` helper for Scheduled Messages and indexed GUID/metadata pre-filtering.

## Considered Options

- **Link `beeper/platform-imessage` alone + narrow read-only system `SQLite3` helper (chosen):** Preserves one upstream Messages adapter, one set of decoded message/attachment/reaction models, and zero third-party SQLite dependency while covering the specific read gaps Beeper omits.
- **Link `IMsgCore` (`openclaw/imsg`) alongside `beeper/platform-imessage`:** Rejected because `IMsgCore`'s plain SIP-on tier still requires Beeper for targeted writes, duplicates `GrannyCore`'s contact resolution, splits reads across two overlapping `chat.db` adapters, and fails to compile beside `beeper/platform-imessage` under SwiftPM because both package graphs declare a target named `SQLite`.
- **Build a full custom `chat.db` read engine on `SQLite3`:** Rejected to avoid re-implementing and maintaining Apple's `attributedBody`, attachment path, reaction, and unread decoding outside the vendor package.

## Consequences

- `PlatformSDK` types, Swift 5 isolation, single-instance `PlatformAPI` lifecycle, and `beeper/platform-imessage`'s exact `swift-syntax` pin stay encapsulated behind `GrannyMessages`'s `Sendable` interface and an internal live/fixture adapter seam.
- Ordinary reads, rich decoding, live events, and SIP-on writes run through Beeper; the read-only `SQLite3` helper stays strictly scoped to Scheduled Messages (`date >= now` with an `attributedBody` text fallback) and indexed GUID/date/handle/row-ID pre-filtering.
