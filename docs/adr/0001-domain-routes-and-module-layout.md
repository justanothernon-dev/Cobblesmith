---
status: accepted
---

# Split domain engines into sibling modules above a slim `GrannyCore`

GrannySwift integrates macOS capabilities with System Integrity Protection enabled across three routes: direct Apple frameworks and runtime-loaded system frameworks (`Contacts`, `EventKit`, `CoreLocation`, `PhotoKit`, `AVFoundation`, `ImageIO`, `CryptoKit`, read-only `SQLite3`, and dynamically loaded `ReminderKit` behind `CReminderKit`), linked open-source Swift packages where Apple has no public framework or heavy ML internals exist (`beeper/platform-imessage`, `FluidInference/FluidAudio`, `mattt/TSRP`), and standalone external tools with zero pass-through Swift wrapper where upstream tools already cover rich workflows (`sweetrb/apple-notes-mcp`). Within the Swift package (`swift-tools-version: 6.2`, macOS 15.1+), one `granny` executable links slim `GrannyCore` alongside isolated domain modules (`GrannyMessages`, `GrannyTranscription`, `GrannyCalendar`, `GrannyContacts`, `GrannyPhotos`, and `GrannyReminders`).

## Considered Options

- **One `Package.swift` and `granny` executable with slim `GrannyCore` + sibling domain modules (chosen):** Keeps shared identity resolution (`ContactResolver`), JSON envelopes, and permission checks in `GrannyCore` while isolating `PlatformSDK`/`swift-syntax`, `FluidAudio` Core ML/C++, and `TSRP` behind domain module interfaces.
- **Place audio, Voice Memos, and Calendar dependencies directly inside `GrannyCore`:** Rejected because every target and test suite importing `GrannyCore` would compile and link Core ML and domain frameworks unnecessarily.
- **Split into separate packages and executables per domain:** Rejected because callers would manage multiple binaries and grant duplicate Full Disk Access permissions across Messages and Voice Memos.

## Consequences

- `GrannyCore` stays fast to compile and test with invented fixtures, and each domain module hides its upstream package types and concurrency model behind a `Sendable` interface.
- `FluidAudio` links with Swift 6.2 `traits: ["Diarizer"]` so text-to-speech copyleft resources and prebuilt Rust binaries never enter the build, and `PhoneNumberKit`'s metadata resource bundle ships alongside the executable inside `Granny.app`.

## Changelog

- Added the `GrannyCalendar` and `GrannyContacts` sibling modules for `granny calendar` and `granny contacts`. They own their EventKit and Apple Contacts operations, respectively, and reuse shared Contact Resolution and Permission Host routing from `GrannyCore`.
- Moved Apple Photos from standalone external `osxphotos` into a native `GrannyPhotos` sibling module (`granny photos`) combining read-only `SQLite3` reads with `PhotoKit` exports and mutations through the `Granny.app` Permission Host (see [ADR 0007](./0007-split-photos-between-sqlite-reads-and-photokit-writes.md)).
- Moved Apple Reminders from standalone external `viticci/remctl` into a native `GrannyReminders` sibling module (`granny reminders`) paired with an internal `CReminderKit` Objective-C target, combining read-only `SQLite3` reads with two-phase `EventKit` and runtime-loaded `ReminderKit` mutations through the `Granny.app` Permission Host (see [ADR 0008](./0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md)).
