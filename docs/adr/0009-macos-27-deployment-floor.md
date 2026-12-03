---
status: accepted
---

# Raise deployment and CI floor to macOS 27

Cobblesmith targets modern macOS 27 hosts and native Apple frameworks without carrying legacy compatibility branches. Raising `Package.swift`, `Packaging/Info.plist`, `scripts/install-macos.sh`, and GitHub Actions CI (`xcode-27` runner) directly to macOS 27 removes macOS 15 and macOS 26 fallback code paths, eliminates `#if compiler(>=6.4)` and `@available(macOS 27, *)` guards in `CobblePhotos`, makes macOS 27 APIs (such as PhotoKit extended metadata and stock macOS 27 App Intents) unconditionally available across domain modules and CI tests, and sets a clean macOS 27 baseline for adopting Swift packages such as `swift-subprocess` in follow-up work. This decision supersedes the macOS 15.1 deployment floor, Swift 6.2 installer prerequisite, and conditional PhotoKit guard notes in [ADR 0001](./0001-domain-routes-and-module-layout.md), [ADR 0006](./0006-install-and-skill-delivery.md), [ADR 0007](./0007-split-photos-between-sqlite-reads-and-photokit-writes.md), and [ADR 0008](./0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md).

## Considered Options

- **Raise `Package.swift` and CI directly to macOS 27 (`xcode-27`) (chosen):** Removes runtime version gates and dead compatibility branches, guarantees macOS 27 APIs compile and run in CI without conditional compilation, and simplifies upcoming domain modules.
- **Keep `Package.swift` on macOS 15.1 or macOS 26 with runtime `#available` branches:** Rejected because conditional `#if compiler(...)` and `@available(macOS 27, *)` gates complicate PhotoKit and App Intents integration, leave macOS 27 code paths untested on older CI runners, and add maintenance overhead for OS releases Cobblesmith no longer targets.

## Consequences

- `Package.swift` and `Packaging/Info.plist` declare a macOS 27.0 platform floor, `scripts/install-macos.sh` requires macOS 27, the macOS 27 SDK, and Swift 6.4 or later, and `.github/workflows/ci.yml` runs on the macOS 27 (`xcode-27`) GitHub Actions runner.
- `CobblePhotos` removes obsolete `< 26` guards, `#if compiler(>=6.4)` gates, and runtime `supportsMacOS27ExtendedEdits` branching, while retaining schema support where Photos libraries carry older database layouts.
- Older macOS 15 and macOS 26 hosts are no longer supported deployment targets.
