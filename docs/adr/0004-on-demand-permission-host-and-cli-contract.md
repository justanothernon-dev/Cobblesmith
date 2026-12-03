---
status: accepted
---

# Own macOS permissions through an on-demand `Cobblesmith.app` bundle and non-blocking JSON CLI

When coding agents or automation shells spawn a bare command-line executable on macOS, TCC attributes Contacts, Calendars, Full Disk Access, Accessibility, and Automation checks to the parent host application; hardened-runtime hosts that omit Contacts or Calendars entitlements are silently denied access with no consent prompt. Cobblesmith packages `cobble` inside an `LSUIElement` `Cobblesmith.app` bundle started on demand as one unified, auto-expiring warm Permission Host over `$HOME/.local/state/cobble/permission-host.sock` (zero `launchd`), keeps everyday commands strictly non-blocking, and standardizes all outputs on one plain JSON envelope.

The unified Permission Host stays warm across permissioned commands (`hostIdleTimeout`, default `"2h"`), shares Contacts, Calendar, and Messages read/watch caches in-process, serializes Messages writes on a dedicated write lane while letting passive reads and `watch` streams run concurrently, and releases any spawned secondary `Messages.app` instance independently when writes go idle (`messages.secondaryIdleTimeout`, default `"30m"`). Callers check the running host's build commit on connect and auto-rotate stale hosts without interrupting active writes, or stop the host explicitly with `cobble stop-host` (`--force`, `--restart-messages`).

## Considered Options

- **Unified on-demand warm `Cobblesmith.app` Permission Host + persistent signing + non-blocking `{meta, results}` / `{error}` JSON (chosen):** Runs zero-permission commands (`cobble transcribe <file>`) directly in-process, starts one auto-expiring `Cobblesmith.app` Permission Host over `$HOME/.local/state/cobble/permission-host.sock` on the first permissioned command (`hostIdleTimeout` default `"2h"`, `messages.secondaryIdleTimeout` default `"30m"`, `--direct` for callers that already own grants, `cobble stop-host` to exit early), separates interactive setup into `cobble authorize`, and emits compact plain-key JSON omitting empty fields and deduplicating repeated entities by `id`.
- **Per-command LaunchServices trampoline plus a separate Messages-only socket host:** Earlier v1 design; replaced because LaunchServices cold-starts added latency to every read, Contacts/Calendar/Messages caches could not be shared across commands, and maintaining two separate host lifecycles duplicated socket, signal, and upgrade logic.
- **Persistent background `launchd` daemon over a local socket:** Rejected to avoid operating and upgrading a standing background daemon when an on-demand, auto-expiring Permission Host and `--direct` cover one-shot, write, and streaming workloads.
- **Bare command-line binary or inline permission prompts:** Rejected because unentitled parent apps silently fail Contacts/Calendars checks, and inline GUI prompts stall unattended runs.
- **Schema.org JSON-LD (`@context`, `@id`, `@graph`):** Rejected because `@`-prefixed keys complicate shell `jq` pipelines and Schema.org lacks native vocabulary for conversational turns, reactions, and degraded-permission metadata.

## Consequences

- Permission grants bind once to `Cobblesmith.app` (signed locally with a persistent code-signing certificate by default, or with Developer ID + hardened-runtime entitlements for notarized releases) and work identically across terminals and AI coding agents (see [permission-host-flow.svg](../diagrams/permission-host-flow.svg)).
- Reads, `watch` streams, and Messages writes share one warm Permission Host (~0.35 s warm Messages writes vs. ~15 s cold), while `messages.secondaryIdleTimeout` releases the hidden secondary `Messages.app` instance after 30 idle minutes without tearing down the rest of the host.
- Commit-checked auto-rotation replaces an older host automatically after an upgrade while protecting active writes from interruption; `cobble stop-host` provides explicit teardown.
- Accepted upstream limitation (Beeper `platform-imessage` 0.26.2): because `disposeCachedMessagesController()` is internal, switching from a live `--primary-instance` write back to the hidden secondary `Messages.app` while primary `Messages.app` is still running requires running `cobble stop-host` first so a fresh Permission Host starts with a clean controller cache.
- Unattended callers never hang on offscreen dialogs and parse one consistent `{meta, results}` / `{error}` shape across every subcommand.

## Changelog

- **Unified warm Permission Host cutover:** Replaced the per-command LaunchServices trampoline and the separate Messages-only socket host (`cobble messages stop-host` / `messages-write-host.sock`) with one unified, auto-expiring warm Permission Host over `$HOME/.local/state/cobble/permission-host.sock` (`hostIdleTimeout` default `"2h"`, `messages.secondaryIdleTimeout` default `"30m"`, commit-checked auto-rotation protecting active writes, top-level `cobble stop-host`, and documented Beeper 0.26.2 primary-to-secondary switch limitation).
