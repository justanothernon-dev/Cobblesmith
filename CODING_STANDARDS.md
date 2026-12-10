# Coding standards

Judgement calls that code reviewers check in Cobblesmith alongside `AGENTS.md`, `GLOSSARY.md`, and the automated SwiftLint and test suites.

## Error translation at adapter boundaries

- **Classify upstream errors where they originate.** Translate SQLite, AppleScript, TCC, write-host, and upstream Swift package failures into typed `SmithError` or module-owned error values inside the owning adapter (following `Sources/CobbleVoiceMemos/LiveTSRPVoiceMemosStore.swift`). Avoid matching raw upstream or localized error wording inside shared models, modules / facades, or CLI commands.
- **Preserve truthful Write Receipts.** Once a write reaches Apple Messages, treat post-dispatch readback or transport failures as an Uncertain Write (`retrySafe: false`, non-zero exit) rather than converting them into pre-dispatch permission or retry-safe errors (`Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+Writes.swift`, `LiveBeeperMessagesEngine+AdvancedWrites.swift`).

## Human-shaped CLI, JSON, and Shipped Skills

- **Hide macOS and vendor plumbing inside domain modules.** Keep SQLite queries, `PlatformSDK` types, LaunchServices trampolines, and Accessibility details encapsulated behind `Sendable` domain facades. CLI flags, JSON envelopes, and `skills/` descriptions expose only what callers need, using the ubiquitous language in `GLOSSARY.md`.
- **Follow the missing-key rule with Foundation-native encoding.** A missing boolean key means `false`. A missing array key means `[]`. A missing optional key means absent (`nil`), never conflated with an explicit empty string (`""`, such as silent-recording `text`). Never omit a `true`-default boolean key. Model omit-when-false flags as `Bool?` (`nil` when false) and meaningful falses as non-optional `Bool` so Foundation `JSONEncoder` emits them natively without global tree compaction.
- **Keep every tracked file public-safe.** Omit personal names, real Handles, local home paths, private tracker IDs, and private tool references from source files, test titles, fixtures, ADRs, and Shipped Skills.
- **Keep Apple Maps transit behind the read-only bridge.** `departures` and free `transit` use `CGeoServices` without API keys. Validate private selector signatures at the adapter boundary and keep doctor probes network-free. Public MapKit verbs must remain usable when the bridge is unavailable.
- **Show the effect of Contacts writes through receipts.** Use a compact summary for inspection and save directly after validation. Return the readable pre-delete `card` on successful deletion. `ContactsService` owns cache invalidation after a saved change.
- **Apply Screen capture policy to background windows.** Resolve on-screen and offscreen windows through the same exclusion policy and recheck exclusions at replay export. Keep recording and replay video-only and keep display metadata out of the single-window capture contract.

## Passive hot paths, locks, and single ownership

- **Keep read and `doctor` paths strictly passive.** Read-only commands, `watch`, and `cobble doctor` never launch Messages UI, send read receipts, or trigger macOS permission prompts (`Sources/SmithCore/LiveSystemEnvironment.swift`). Only interactive-TTY `cobble authorize` may request OS consent prompts.
- **Target single records and containers directly.** Single-ID reads and single-container writes must query only the target record or container (by identifier, UUID, or primary key) rather than scanning entire stores, except where a small in-memory container tree (such as Apple Notes folders) is cheaper and simpler to load in one query than running recursive lineage lookups.
- **Serialize writes per Apple app domain (Write Lane).** Passive reads, previews on verbs that support `--dry-run`, and `watch` streams run concurrently without blocking; mutating commands serialize within their owning Apple app's **Write Lane** so writes to the same app never race, while writes targeting different Apple apps run in parallel.
- **Keep locks short and non-blocking.** Never hold `NSLock` or `NSCondition` across async OS, IPC, or Accessibility awaits (`Sources/SmithCore/PermissionHostServer.swift`). Bound waits and drains explicitly so a stalled macOS call cannot freeze the Permission Host indefinitely.
- **Write durable files atomically and fail closed.** Persist state and exports via atomic writes or temp-file-and-rename (`Sources/CobbleMessages/SecondaryInstance/MessagesHostCoordinator.swift`, `Sources/SmithMLContract/TranscriptExporter.swift`), and refuse writes into protected Apple containers or across symlink boundaries.
- **One owner per shared helper or rule.** Extract repeated helpers and classification rules into one shared owner rather than copy-pasting them across commands, modules / facades, or test suites (for example, shared readback matching in `CobbleMessages` or CLI test runners across `Tests/`).

## Live verification on macOS

- **Verify TCC-gated rendering and writes through the signed Permission Host before closing out.** Unsigned debug binaries cannot exercise macOS `PhotoKit`, `EventKit`, or `Contacts` approvals. When a change modifies TCC-gated exports or writes, inspect at least one real output (including visual inspection for rendered media) through the signed Permission Host before closing out the work.
- **Validate reverse-engineered Apple store rules against live records before locking synthetic tests.** Before committing unit tests for a `Photos.sqlite`, `chat.db`, Reminders, or Voice Memos schema rule, coordinate transform, or status code, run one read-only check against real records on macOS so synthetic fixtures encode live OS behavior rather than stale upstream assumptions.

## Dependencies and upstream borrowing

- **Keep model code out of `cobble`.** `cobble` and the Permission Host link no third-party model weights, `CoreML`, `FluidAudio`, `SwiftNIO`, or `MLAudioTTS` ([ADR 0013](docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md)); Apple OS frameworks (`Speech`, `Vision`, `AVSpeechSynthesizer`, `FoundationModels`, `NaturalLanguage`) are allowed. Model code belongs in `cobble-ml`'s `CobbleMLRuntime` target (`Sources/CobbleMLRuntime/`), types both executables need belong in `Sources/SmithMLContract/`, and `Sources/cobble/` reaches models only through `MLBridge` and never branches on `#if MLAudioTTS`.
- **Prefer Apple frameworks and small borrowed patterns over fragile SwiftPM dependencies.** Add an external Swift package only when it encapsulates heavy, actively maintained internals Apple does not expose (such as `beeper/platform-imessage` or `FluidInference/FluidAudio`) and compiles cleanly under Swift 6 strict concurrency. When an upstream repository only wraps Apple frameworks or lags our toolchain, build directly on native frameworks (`PhotoKit`, `EventKit`, `Contacts`, `SQLite3`, `CryptoKit`), adapt the proven patterns cleanly under our own module seam, and preserve MIT/Apache attribution in `THIRD_PARTY_NOTICES.md`.
