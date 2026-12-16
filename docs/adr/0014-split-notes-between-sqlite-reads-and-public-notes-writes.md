---
status: accepted
---

# Split Apple Notes between `SmithSQLite` reads and writes owned by `Notes.app`

Apple Notes was the last domain served by an external tool ([ADR 0001](0001-domain-routes-and-module-layout.md)). That Node.js server held its own privacy grants and bypassed the **Permission Host**, **Scope Tokens**, and **Write Lanes**. Notes becomes a native sibling domain, `CobbleNotes` (`cobble notes`, `allowDirect: false`, **Write Lane** `notes`), delivered in slices; [the design](../designs/cobble-notes.md) holds the command surface and limits.

- **Reads use one `SmithSQLite` snapshot of `NoteStore.sqlite`.** The note, table, and schema decoders are adapted from the MIT-licensed `mattt/TopoText`, so scope checks, write preconditions, and body decoding see the same transaction. Reads never launch `Notes.app`.
- **A cleanly closed store may be read with `immutable=1`, under guard.** Only when `Notes.app` is not running, `-shm` is absent, `-wal` is absent or empty, and the file is unchanged before and after the snapshot. Any other missing `-shm` fails closed as `notes_store_not_ready`. This departs from [ADR 0011](0011-split-mail-between-sqlite-reads-and-mail-app-writes.md), where Mail refuses `immutable=1`: people quit Notes and expect an agent to still read their **Notes**, and the guard rules out hiding uncommitted WAL frames.
- **`Notes.app` is the only writer.** Basic creates, updates, moves, and trashes go through the public scripting dictionary in an internal `CNotesScriptingBridge` target. The Apple Event launches Notes when needed. Each **Write Receipt** is proven by reading the write-ahead log back. An unproven write is an **Uncertain Write**.
- **Rich operations are opt-in Shortcuts.** Markdown, pinning, attachments, checklists, tables, tags, **Note Links**, and PDF export use macOS 27 App Intents through one helper Shortcut that the user installs deliberately and that is invoked only by its recorded UUID. Pinning uses `PinNotesLinkAction`; the v2 workflow adds native tables and **Note Links** through its `append-markdown` step using `AppendToNoteLinkAction`; PDF export uses `is.workflow.actions.makepdf`. The `notes` queued-writer wait is `40,000 ms` (`writeLaneWaitMilliseconds`).

## Considered Options

- **`SmithSQLite` reads plus public writes owned by `Notes.app` (chosen):** One permission identity and one scope model, with `Notes.app` keeping ownership of Core Data and iCloud sync.
- **Write through the private `NotesShared` Core Data framework:** Rejected. It opens a competing context on the live store without Notes' CloudKit entitlements, which risks stale views, stalled sync, and rebuilt tables, on selectors Apple may change.
- **Link `mattt/TopoText` as a package:** Rejected because it opens its own connection, falls back to `immutable=1` unconditionally, and keeps its document types internal.
- **Keep `sweetrb/apple-notes-mcp`:** Rejected for the permission, scope, and write-serialization gaps above.

## Consequences

- `sweetrb/apple-notes-mcp` was retired in stages: it stayed configured beside `cobble notes` until reads, basic writes, and the Shipped Skill were in place, and was then removed in one change.
- The SQLite schema and App Intent identifiers are Apple internals. Missing safety columns or actions fail closed instead of guessing.
- Whole-body updates are refused on **Notes** with native objects, and every write is refused on **Locked Notes** and shared **Notes**.
- Rich operations are unavailable until the user installs the helper Shortcut.
- `SmithVision` adds bounded Apple Vision document recognition for scanned attachments; `cobble` still links no model package and no `CoreML` framework directly.

## Pruning update

Cold writes check a guarded snapshot inside the **Write Lane** and let Apple Events or Shortcuts start Notes on dispatch. Interactive authorization retains its hidden launch. Shortcut v2 adds a host-side uniqueness check and requires a success marker for each mutation. The SQLite reader requires the verified safety columns, and `folder update` (rename) and `folder trash` refuse shared folders with `folder_shared`.

## Changelog

- 2026-12-09. The Mail comparison in this decision is historical following the retirement of `CobbleMail` in [ADR 0011](0011-split-mail-between-sqlite-reads-and-mail-app-writes.md).
- 2026-12-16. The CLI surface slims to `accounts`, `folders`, `tags`, `list` (which absorbs `search`), `get`, `create`, `update`, `append`, `move`, `trash`, `pin`, `tag`, `checklist`, `export-pdf`, `attachment inspect|export|add`, `folder create|update|trash`, and `shortcuts status|install|uninstall`. Tables and **Note Links** are written with `append --markdown`, and only `update` and `trash` keep `--if-revision`; [ADR 0012](0012-slim-single-json-output-contract.md) records the payload changes.
