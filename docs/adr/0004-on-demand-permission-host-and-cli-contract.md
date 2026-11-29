---
status: accepted
---

# Own macOS permissions through an on-demand `Granny.app` bundle and non-blocking JSON CLI

When coding agents or automation shells spawn a bare command-line executable on macOS, TCC attributes Contacts, Calendars, Full Disk Access, Accessibility, and Automation checks to the parent host application; hardened-runtime hosts that omit Contacts or Calendars entitlements are silently denied access with no consent prompt. GrannySwift packages `granny` inside an `LSUIElement` `Granny.app` bundle invoked on demand for permissioned commands, keeps everyday commands strictly non-blocking, and standardizes all outputs on one plain JSON envelope. For Messages writes, `Granny.app` holds an on-demand, auto-expiring write host over a local Unix socket (configurable idle timeout, default 2 hours, zero `launchd`) so consecutive writes reuse the hidden secondary `Messages.app` instance instead of repeating its ~15 s cold launch.

## Considered Options

- **On-demand `Granny.app` trampoline + auto-expiring write host + persistent signing + non-blocking `{meta, results}` / `{error}` JSON (chosen):** Runs zero-permission commands (`granny transcribe <file>`) directly in-process, launches `Granny.app` on demand for TCC-protected reads and streaming, keeps a warm auto-expiring write host only after a Messages write (with `granny messages stop-host` to exit early and `--direct` for callers that already own grants), separates interactive setup into `granny authorize`, and emits compact plain-key JSON omitting empty fields and deduplicating repeated entities by `id`.
- **Persistent background `launchd` daemon over a local socket:** Rejected for v1 to avoid operating and upgrading a standing background daemon when on-demand LaunchServices execution, an auto-expiring write host, and `--direct` cover one-shot, write, and streaming workloads.
- **Bare command-line binary or inline permission prompts:** Rejected because unentitled parent apps silently fail Contacts/Calendars checks, and inline GUI prompts stall unattended runs.
- **Schema.org JSON-LD (`@context`, `@id`, `@graph`):** Rejected because `@`-prefixed keys complicate shell `jq` pipelines and Schema.org lacks native vocabulary for conversational turns, reactions, and degraded-permission metadata.

## Consequences

- Permission grants bind once to `Granny.app` (signed locally with a persistent code-signing certificate by default, or with Developer ID + hardened-runtime entitlements for notarized releases) and work identically across terminals and AI coding agents (see [permission-host-flow.svg](../diagrams/permission-host-flow.svg)).
- Messages reads continue running directly against `chat.db` without launching Messages, while concurrent writes serialize cleanly through the single warm write host (~0.35 s warm vs. ~15 s cold) and release the secondary `Messages.app` when idle.
- Unattended callers never hang on offscreen dialogs and parse one consistent `{meta, results}` / `{error}` shape across every subcommand.
