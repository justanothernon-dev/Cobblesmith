---
status: accepted
---

# Rename the package, modules, CLI, and Permission Host to Cobblesmith

Cobblesmith originated under the working name `GrannySwift` (`granny` CLI, `Granny.app` Permission Host, `GrannyCore`, and `Granny<Domain>` modules). Before adding upcoming core storage/scope foundations and additional Apple domains, we cut over cleanly to the settled public identity **Cobblesmith**: package and Permission Host `Cobblesmith` (`Cobblesmith.app`, bundle identifier `dev.cobblesmith.Cobblesmith`), CLI executable `cobble`, zero-heavy-dependency foundation module `SmithCore`, sibling domain modules `Cobble<Domain>` (`CobbleMessages`, `CobbleTranscription`, `CobbleCalendar`, `CobbleContacts`, `CobbleReminders`, `CobblePhotos`), and setup Shipped Skill `skills/cobblesmith-setup/`.

## Considered Options

- **Complete single-PR identity cutover to `Cobblesmith` / `SmithCore` / `Cobble<Domain>` / `cobble` with one-time TCC re-grant (chosen):** Establishes one consistent brand across the Swift package, macOS privacy prompts (*"Cobblesmith would like to access..."*), CLI paths (`~/.config/cobble/`, `~/.local/state/cobble/`, `~/.local/opt/cobble/`), environment variables (`COBBLE_*`), plugin manifest, and Shipped Skills before new modules and scope tokens ship, avoiding a second rename or double macOS TCC reset later.
- **Keep legacy `Granny*` module or path compatibility shims alongside `Cobblesmith`:** Rejected because dual bundle identifiers, config paths, socket paths, and environment prefixes complicate Permission Host lifecycle safety and leave stale names across docs and tests.
- **Publish an umbrella `Cobblesmith` library product re-exporting all domain modules:** Deferred because `CobbleMessages` links `beeper/platform-imessage` and `CobbleTranscription` links `FluidAudio` and `TSRP`; keeping per-domain library products prevents unrelated Swift callers from pulling heavy optional dependencies.

## Consequences

- `Package.swift` declares the `Cobblesmith` package with `SmithCore`, `CobbleMessages`, `CobbleTranscription`, `CobbleCalendar`, `CobbleContacts`, `CobbleReminders`, `CobblePhotos`, and executable `cobble`, alongside `SmithTestSupport` and matching test targets.
- `Packaging/Info.plist`, `Packaging/Cobblesmith.entitlements`, and `scripts/install-macos.sh` package `Cobblesmith.app` (`dev.cobblesmith.Cobblesmith`), signed with `Cobblesmith Local Code Signing`, and install `~/.local/bin/cobble` backed by `~/.local/opt/cobble/current/cobble`.
- Runtime configuration, warm Permission Host IPC, caches, Application Support data, and environment overrides move cleanly to `~/.config/cobble/config.json`, `~/.local/state/cobble/permission-host.{sock,json}`, `~/Library/Caches/Cobblesmith/transcripts/`, `~/Library/Application Support/Cobblesmith/messages/`, and `COBBLE_*` (preparing cleanly for `COBBLE_SCOPE_TOKEN` in future scope work).
- Existing machines upgrading from the pre-rename `Granny.app` install perform a one-time cutover: trust `Cobblesmith Local Code Signing` if prompted, run `cobble authorize` to grant macOS TCC permissions to `Cobblesmith.app`, and migrate any custom `~/.config/granny/config.json` to `~/.config/cobble/config.json`.
- Updates module, CLI, app, and skill naming across [ADR 0001](./0001-domain-routes-and-module-layout.md) through [ADR 0009](./0009-macos-27-deployment-floor.md) while keeping this record as the historical note for the `GrannySwift` to `Cobblesmith` transition.

## Changelog

- 2026-12-09: [ADR 0018](0018-core-pruning-schema-scope-retirement-and-hardened-host.md) retires **Scope Tokens**, so the cutover's "before new modules and scope tokens ship" no longer describes a live feature; `COBBLE_SCOPE_TOKEN` and `~/.config/cobble/scopes.json` are no longer read.
