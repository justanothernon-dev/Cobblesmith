---
status: accepted
---

# Split Apple Notes between `SmithSQLite` reads and writes owned by `Notes.app`

Apple Notes was the last domain served by an external tool ([ADR 0001](0001-domain-routes-and-module-layout.md)). That Node.js server held its own privacy grants and bypassed the **Permission Host**, **Scope Tokens**, and **Write Lanes**. Notes becomes a native sibling domain, `CobbleNotes` (`cobble notes`, `allowDirect: false`, **Write Lane** `notes`), delivered in slices; [the design](../designs/cobble-notes.md) holds the command surface and limits.

- **Reads use one `SmithSQLite` snapshot of `NoteStore.sqlite`.** The note, table, and schema decoders are adapted from the MIT-licensed `mattt/TopoText`, so scope checks, write preconditions, and body decoding see the same transaction. Reads never launch `Notes.app`.
- **A cleanly closed store may be read with `immutable=1`, under guard.** Only when `Notes.app` is not running, `-shm` is absent, `-wal` is absent or empty, and the file is unchanged before and after the snapshot. Any other missing `-shm` fails closed as `notes_store_not_ready`. This departs from [ADR 0011](0011-split-mail-between-sqlite-reads-and-mail-app-writes.md), where Mail refuses `immutable=1`: people quit Notes and expect an agent to still read their **Notes**, and the guard rules out hiding uncommitted WAL frames.
- **`Notes.app` is the only writer.** Basic creates, updates, moves, and trashes go through the public scripting dictionary in an internal `CNotesScriptingBridge` target. A closed `Notes.app` is launched hidden before the **Write Lane** is taken, and each **Write Receipt** is proven by reading the write-ahead log back; an unproven write is an **Uncertain Write**.
- **Rich operations are opt-in Shortcuts.** Markdown, pinning, attachments, checklists, tables, tags, **Note Links**, and PDF export use macOS 27 App Intents through one helper Shortcut that the user installs deliberately and that is invoked only by its recorded UUID. Pinning uses `PinNotesLinkAction`; native tables and **Note Links** are HTML converted by `is.workflow.actions.getrichtextfromhtml` and appended with `AppendToNoteLinkAction`; PDF export uses `is.workflow.actions.makepdf`. The `notes` queued-writer wait is `25,000 ms` (`writeLaneWaitMilliseconds`). macOS 27 keeps `SetChecklistItemCheckedLinkActionv2` out of the public Shortcuts action drawer, so changing a **Checklist Item** state fails closed with `notes_intent_unavailable`.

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
