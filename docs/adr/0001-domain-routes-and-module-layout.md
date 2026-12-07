---
status: accepted
---

# Split domain engines into sibling modules above a zero-dependency `SmithCore`

Cobblesmith integrates macOS capabilities with System Integrity Protection enabled across two routes: direct Apple frameworks and runtime-loaded system frameworks (`Contacts`, `EventKit`, `CoreLocation`, `PhotoKit`, `AVFoundation`, `ImageIO`, `CryptoKit`, `Security`, read-only `SQLite3`, and dynamically loaded `ReminderKit` behind `CReminderKit`), and linked open-source Swift packages where Apple has no public framework or heavy internals exist (`beeper/platform-imessage`, `FluidInference/FluidAudio`, `mattt/TSRP`, `marmelroy/PhoneNumberKit`, `swiftlang/swift-subprocess`). No domain remains on a standalone external tool or MCP wrapper. Within the Swift package (`swift-tools-version: 6.2`, macOS 27+), one `cobble` executable links a zero-external-dependency `SmithCore` alongside focused shared infrastructure modules (`SmithSQLite`, `SmithIdentity`, `SmithSubprocess`) and isolated domain modules (`CobbleMessages`, `CobbleTranscription`, `CobbleCalendar`, `CobbleContacts`, `CobblePhotos`, `CobbleReminders`, and `CobbleNotes`).

## Considered Options

- **One `Package.swift` and `cobble` executable with zero-dependency `SmithCore`, focused shared modules (`SmithSQLite`, `SmithIdentity`, `SmithSubprocess`), and sibling domain modules (chosen):** Keeps neutral JSON envelopes (`SmithJSON` / `SmithJSONModel`), `DomainDescriptor` / `DomainRegistry`, Permission Host v2 socket/peer/scope transport, and `SubprocessRunner` in `SmithCore` (`dependencies: []`); places shared read-only WAL-aware SQLite in `SmithSQLite`, **Contact Resolution** (`ContactResolver`) + `PhoneNumberKit` in `SmithIdentity`, and `swift-subprocess` execution in `SmithSubprocess`; and isolates `PlatformSDK`/`swift-syntax`, `FluidAudio` Core ML/C++, and `TSRP` behind domain module interfaces.
- **Keep `PhoneNumberKit`, `EventKit`, `Photos`, or `swift-subprocess` directly inside `SmithCore`:** Rejected because domains that do not resolve Contacts Handles (`CobblePhotos`, `CobbleTranscription`) or tests exercising core CLI/host contracts would compile and link unrelated frameworks and packages.
- **Split into separate packages and executables per domain:** Rejected because callers would manage multiple binaries and grant duplicate Full Disk Access and TCC permissions across Apple apps.

## Consequences

- `SmithCore` compiles with zero external package or domain-framework dependencies, while domains opt into only the shared infrastructure they actually use (`SmithSQLite` for `CobbleMessages`, `CobblePhotos`, and `CobbleReminders`; `SmithIdentity` for `CobbleMessages`, `CobbleContacts`, `CobbleCalendar`, and `CobbleReminders`; `SmithSubprocess` for `CobblePhotos` and `cobble`).
- `FluidAudio` links with Swift 6.2 `traits: ["Diarizer"]` so text-to-speech copyleft resources and prebuilt Rust binaries never enter the build, and `PhoneNumberKit`'s metadata resource bundle ships alongside the executable inside `Cobblesmith.app`.

## Changelog

- Added the `CobbleCalendar` and `CobbleContacts` sibling modules for `cobble calendar` and `cobble contacts`. They own their EventKit and Apple Contacts operations, respectively, and reuse shared Contact Resolution and Permission Host routing.
- Moved Apple Photos from standalone external `osxphotos` into a native `CobblePhotos` sibling module (`cobble photos`) combining read-only `SQLite3` reads with `PhotoKit` exports and mutations through the `Cobblesmith.app` Permission Host (see [ADR 0007](./0007-split-photos-between-sqlite-reads-and-photokit-writes.md)).
- Moved Apple Reminders from standalone external `viticci/remctl` into a native `CobbleReminders` sibling module (`cobble reminders`) paired with an internal `CReminderKit` Objective-C target, combining read-only `SQLite3` reads with two-phase `EventKit` and runtime-loaded `ReminderKit` mutations through the `Cobblesmith.app` Permission Host (see [ADR 0008](./0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md)).
- Extracted `SmithSQLite` (shared read-only WAL-aware SQLite across `CobbleMessages`, `CobblePhotos`, `CobbleReminders`, and `CobbleMail`), `SmithIdentity` (`ContactCatalog`, `ContactResolver`, `LiveContactStore`, and `PhoneNumberKit`), and `SmithSubprocess` (deadline-bounded `swiftlang/swift-subprocess` runner), and moved domain permission probes and config hooks onto `DomainDescriptor` / `DomainRegistry` so `SmithCore` has zero external dependencies.
- Added the `CobbleMail` sibling module (`cobble mail`) for strictly passive read-only `Envelope Index` queries on `SmithSQLite`, local `.emlx`/MIME body and cached attachment decoding, and a Keychain-keyed contentless SQLite FTS5 full-body index under mandatory Permission Host v2 per-account Scope Token isolation (see [ADR 0011](./0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)).
- 2026-12-07: Added the `SmithVision` shared module (bounded Apple Vision document recognition), the internal `CNotesScriptingBridge` Objective-C target, and the `CobbleNotes` sibling module. See [ADR 0014](./0014-split-notes-between-sqlite-reads-and-public-notes-writes.md).
- 2026-12-07: `cobble notes` (`CobbleNotes` and `CNotesScriptingBridge`, [ADR 0014](./0014-split-notes-between-sqlite-reads-and-public-notes-writes.md)) replaced the standalone `sweetrb/apple-notes-mcp`. Zero domains remain on standalone external MCP wrappers.
