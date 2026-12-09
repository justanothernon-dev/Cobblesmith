# Notes Domain Pruning, Native Shortcut Consolidation, and Safety Hardening (`CobbleNotes`)

- **Author:** justanothernon-dev
- **Status:** Review resolved (ready for implementation)
- **Date:** 2026-12-09

---

## Overview

`CobbleNotes` (`cobble notes`) integrates Apple Notes through the signed `Cobblesmith.app` **Permission Host** (domain terms follow [GLOSSARY.md](../../GLOSSARY.md)): passive SQLite reads open `NoteStore.sqlite` directly under Full Disk Access without launching `Notes.app`; basic CRUD writes (`create`, `update`, `move`, `trash`, `folder`) send Apple Events through `CNotesScriptingBridge` on the serialized `notes` **Write Lane**; and rich operations (`create --markdown`, `append`, `pin`/`unpin`, `attach`, `checklist`, `table`, `tag`, `link`, `export-pdf`) invoke one opt-in, UUID-pinned macOS 27 helper Shortcut (`Cobblesmith Notes Bridge`) backed by Apple Notes App Intents, verifying every write via SQLite readback.

At commit `a4853c9efae2` (`7,943` production lines plus `3,052` test lines across `CobbleNotes`, `CNotesScriptingBridge`, `SmithVision`, and `Sources/cobble/Notes*.swift`), the domain carries redundant wrappers, dead commands, a Shortcut HTML workaround, raw HTML input flags superseded by native Markdown, and verified schema/readback/export bugs. This design simplifies `CobbleNotes` and `SmithVision` in **one cohesive pull request** (~**960–1,050 net production lines** removed after accounting for ~80 lines of targeted durability fixes, deleting **6 production files**), updating [ADR 0014](../adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md) in place per the [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md).

### Concrete End Results

- **Zero pre-warm round-trip or write launcher:** Pre-write guards read `NoteStore.sqlite` with `requireWAL: false`; both `CNotesScriptingBridge` and Shortcuts auto-launch `Notes.app` when closed, deleting `NotesHiddenAppLauncher.swift` and hidden `notes prepare-write` (moving only a ~15-line hidden launch helper into `NotesDomainDescriptor.swift` for interactive `cobble authorize`).
- **Simplified write dispatch without `NotesSerialExecutor` or raw HTML inputs:** Deletes `NotesSerialExecutor.swift` (shielding all 4 serialized write/export entry points with an uncancelled `Task { ... }.value` hop), deletes `LiveNotesBridgeController.swift` (passing `NotesPreparedWrite.Mutation` directly through one `internal` `NotesBridgeSending.send(_:)` seam), deletes `NotesWriteTargets.swift`, `NotesSmokeReaper.swift`, `NotesHTMLFormatter.swift` (inlining a ~10-line plain-text `<div>` helper inside `NotesWriteCoordinator.swift`), all **15** single-use request structs, `--dry-run`, `--html-file`/`--html-body`, and dead `checklist --state`.
- **Pure-Markdown Shortcut v2 (zero `append-html`):** Routes `table create` and `link add` through `append-markdown` using one shared 6-line Markdown literal escaper, deleting `append-html` (`getrichtextfromhtml`), `tableHTML`, `linkHTML`, and the duplicate HTML escaper.
- **Unbounded SQL tags:** Replaces the 500-**Note** body-decoding loop in `notes tags` with one `SELECT DISTINCT` SQL query plus Swift Unicode case-folding, removing the 500-**Note** decode cap.
- **Single-pass Vision extraction with zero protocol breakage:** Deletes the `openat`/`O_NOFOLLOW` container walk, `NotesService.readContainedAttachment`, and `LiveDocumentVisionExtractor.extractDocument(from: Data)` so `NotesService` calls `DocumentVisionExtractor.extractDocument(from: URL)` directly, enables `RecognizeDocumentsRequest.barcodeDetectionOptions.enabled = true`, and deletes the redundant second `DetectBarcodesRequest` pass.
- **Targeted durability fixes:** Fail-closed SQLite safety columns (`ZSERVERSHAREDATA` on notes and folders), host-side Shortcut uniqueness check before dispatch, whitespace-normalized title verification, bounded `-1728` retry on non-default Markdown folder moves (with `requiredWriteLaneWaitMilliseconds = 40_000`), immediate **Locked Note** refusal on readback, batch export filename reservation with existing `warnings` + omit-when-false `preview: true`, `SUM(a.Z_OPT)` attachment revision aggregate, `10_000`-cell table cap, and structured-field `--wrap-untrusted` fencing in `NotesService.swift`.
- **Zero `Sources/SmithSQLite/` edits & cross-domain coordination:** Folding `NotesImmutableConnection` onto a shared `SmithSQLite` `immutable` URI opener stays deferred to the [End-of-Charter Cross-Domain Pass](./architecture-pruning-charter.md#end-of-charter-cross-domain-pass). Per Charter Rule 11, **Scope Tokens** (`COBBLE_SCOPE_TOKEN`) are being retired in Calendar/Phone/Core, so Notes adds zero new scope-token plumbing (keeping existing `ScopePolicy` call sites compiling against `main` until Core removes them). `Sources/CobbleSchemas` updates are conditional on whether `Sources/CobbleSchemas` still exists on `origin/main` when this PR builds.

## The Problem

An architecture audit and live macOS 27.2.1 probes against real Apple **Notes** identified four concrete problems:

1. **Redundant wrappers, write ceremony, and shipped test scaffolding.**
   - `NotesProtobufWire.swift` duplicates `SmithCore`'s `SmithProtobufWireReader`, `NotesClock` duplicates `ContinuousClock`, and HTML escaping is duplicated across two files.
   - `NotesWriteTargets.swift` (~60 lines) runs a recursive partial folder query on writes even though full `cobble notes folders` completes in `~51 ms` end-to-end across a 15-folder library — and passing an empty target set on Markdown creation loads zero **Notes Folders**, causing real Markdown **Write Receipts** to emit empty `folderId`/`folderPath` fields.
   - Every write makes two **Permission Host** round-trips through hidden `notes prepare-write` and the 122-line `NotesHiddenAppLauncher.swift`. Live macOS 27.2.1 testing confirmed both write engines auto-launch `Notes.app` when cleanly quit: ScriptingBridge (`SBApplication` default `launchFlags` `0x100300`: hidden, non-activating, no recents) completed a cold create in `~1.6 s` (`hidden=1`, `active=0`, frontmost app unchanged), and `/usr/bin/shortcuts run` auto-launched `Notes.app` and completed `create-markdown` in `~1.3 s` with SQLite seeing the new **Note** in `~216 ms`.
   - Seven write verbs repeat across five dispatch layers (`CNotesScriptingBridge.m` -> `NotesWriteProtocols` -> `LiveNotesBridgeController` -> `NotesPreparedWrite.Mutation` -> switch), `NotesSerialExecutor` wraps a second serializer around `PermissionHostServer`'s FIFO **Write Lane** (only its uncancelled-task shield is needed), **15** single-use public request structs (7 in `NotesWriteModels.swift`, 8 in `NotesShortcutsModels.swift`) are each constructed and unpacked once, `--dry-run` spans 16 commands (~110 lines), `--html-file`/`--html-body` retain an `XMLDocument` title-dedup parser that is superseded by native Markdown (`create --markdown`, `append --markdown`), `checklist --state` unconditionally throws `notes_intent_unavailable` (~60 prod + ~40 test lines), `notes reap-smoke` and `COBBLE_NOTES_TEST_STORE_ROOT` ship inside production `cobble`, and `DocumentVisionExtractor` runs a redundant second `DetectBarcodesRequest` pass because `RecognizeDocumentsRequest().barcodeDetectionOptions.enabled` defaults to `false`.
2. **Shortcut HTML workaround, cross-process move lag, and text-only targeting.**
   - Today's helper Shortcut keeps an `append-html` (`getrichtextfromhtml` + `AppendToNoteLinkAction`) branch solely for `table` and `link`. Live macOS 27.2.1 testing proved `append-markdown` natively creates both real `com.apple.notes.table` tables (14/14 lossless cell round-trip plus escaped table captions) and real native **Note Links** with escaped custom labels.
   - `CreateNoteLinkAction` executes inside `com.apple.mobilenotes.SharingExtension` (out-of-process), writing to `NoteStore.sqlite` immediately while `Notes.app`'s ScriptingBridge context lags behind (`-1728` `errAENoSuchObject`). Because `NotesShortcutsBridge+CreateAndExport.swift:59` maps every move error directly to `uncertain_write`, non-default `--folder` Markdown creates fail live with *"the Note was not moved"*.
   - Shortcut target selection filters live **Notes** by title plus one body line (`scopeText`, a 120-character prefix of a decoded line), risking a cross-**Notes Account** mismatch if another account holds a matching **Note**, and Shortcut execution checks only `_REFUSED` rather than an explicit success marker.
3. **Verified SQLite schema, readback, export, and decoding defects.**
   - **Fail-open SQLite schema fallbacks:** All nine `ZACCOUNT*` columns coexist on macOS 27.2.1 with different meanings, so `ZACCOUNT8 -> ZACCOUNT4 -> ZACCOUNT` fallbacks silently mis-bind account filtering on schema drift. Missing share (`ZSERVERSHAREDATA`), deletion (`ZMARKEDFORDELETION`), and folder-type/smart-query columns silently default to "not shared", "live", or "regular **Notes Folder**", and folder mutations skip folder-level sharing checks (`NotesFolderRecord` does not yet carry `isShared`).
   - **False `uncertain_write` on normalized titles:** Live testing `--title "  Trim   Space  "` showed Apple Notes stores `"Trim Space"`, causing exact-string readback (`NotesPreparedWrite.swift:74`) to stall for `8 s` and fail with `uncertain_write` (`retrySafe: false`) on a succeeded create.
   - **Readback, export, and decoding gaps:** Rich readback does not fail fast on **Locked Notes** inside `pollReadback`; multi-step tag/checklist runs throw `notes_shortcut_refused` ("nothing changed") even after earlier steps wrote, and `tag remove` invokes `CreateTagLinkAction` (which Shortcuts needs to turn a tag name into a Tag entity before removal) even for tags already absent from the **Note**; batch **Note Attachment** export can overwrite an earlier file under `--overwrite` via unreserved ID-prefixed fallback names, presents preview derivatives as originals, and silently skips offline entries in mixed batches; immutable WAL sidecar checks map unreadable `stat` failures to size `0`; revision tokens use `MAX(Z_OPT)` instead of `SUM(a.Z_OPT)` over attachments; `NotesTableDecoder` lacks a logical cell cap and read/preservation paths swallow decode failures via `try?`; `list`/`search` check only a folder's own trash flag rather than ancestors; and `--wrap-untrusted` leaves structured fields (**Checklist Items**, table cells, **Note Links**, transcript segments) unfenced.

## Goals

- **Prune dead, redundant, and ceremonial layers (~960–1,050 net prod lines, 6 production files deleted):**
  - Delete `NotesWriteTargets.swift`, `NotesHiddenAppLauncher.swift`, `LiveNotesBridgeController.swift`, `NotesSerialExecutor.swift`, `NotesSmokeReaper.swift`, and `NotesHTMLFormatter.swift` (inlining a ~10-line plain-text `<div>` helper inside `NotesWriteCoordinator.swift`).
  - Remove hidden `notes prepare-write`, hidden `notes reap-smoke`, `COBBLE_NOTES_TEST_STORE_ROOT`, dead `checklist --state`, `--dry-run` across all Notes write commands (Charter Rule 9), raw `--html-file`/`--html-body` CLI inputs on `create`/`update`, `openat`/`O_NOFOLLOW` container path walk (retaining output-side `SmithPathSafety`/`SmithPublishedFile`), `NotesService.readContainedAttachment`, `LiveDocumentVisionExtractor.extractDocument(from: Data)`, unused `attach` `filePath` branch, and all **15** single-use public request structs (Charter Rule 2).
  - Read pre-write guards with `requireWAL: false` and rely on `SBApplication` and Shortcuts auto-launching `Notes.app`, moving only the ~15-line hidden launch helper into `NotesDomainDescriptor.swift` for interactive `cobble authorize`.
  - Shield all four in-flight write/export entry points (`perform`, `performRich`, `createMarkdown`, `exportPDF`) from caller disconnect via an uncancelled `Task { ... }.value` hop.
  - Share `SmithProtobufWireReader` for wire traversal; use `ContinuousClock` directly instead of `NotesClock`; keep the two existing caller-side file-forwarding helpers without adding a new rewriter file; retire historical doc-prose cutover checks while keeping the `install-macos.sh` test.
  - Replace the 500-**Note** body-decode loop in `notes tags` with one `SELECT DISTINCT` SQL query plus Swift Unicode case-folding.
- **Consolidate Shortcut v2 onto pure native Apple Notes intents (delete `append-html`):**
  - Route `table create` and `link add` through `append-markdown` using one shared 6-line Markdown literal escaper; delete `append-html` (`getrichtextfromhtml`), `tableHTML`, `linkHTML`, and the duplicate HTML escaper.
  - Add the host-side SQLite uniqueness check before Shortcut dispatch, require `COBBLE_NOTES_BRIDGE_V2_OK` on all non-PDF Shortcut actions, add bounded `-1728` retry in Swift on non-default `--folder` Markdown moves, and raise `requiredWriteLaneWaitMilliseconds` from `30_000` to `40_000`.
- **Single-pass Vision extraction with zero protocol churn:**
  - Call existing `DocumentVisionExtractor.extractDocument(from: URL)` directly from `NotesService.swift`, replace 10 file extensions with `UTType` (`typeUTI`), enable `request.barcodeDetectionOptions.enabled = true`, and delete the second `DetectBarcodesRequest` pass.
- **Apply minimal durability fixes:**
  - Fail closed on verified SQLite safety columns (`ZSERVERSHAREDATA`, `ZACCOUNT8`, `ZACCOUNT7`, `ZMARKEDFORDELETION`, `ZFOLDERTYPE`, `ZSMARTFOLDERQUERYJSON`) and refuse shared **Notes Folders** (`folder_shared`); normalize whitespace on title/name verification (skipping exact title equality on `create`); rethrow `note_locked` immediately out of `pollReadback`; reserve unique batch export filenames with existing `warnings` + omit-when-false `preview: true`; throw `uncertain_write` naming confirmed items on partial multi-step tag/checklist failure and skip absent tags pre-dispatch; distinguish `ENOENT` vs. unreadable WAL sidecars; switch attachment revision aggregate to `SUM(a.Z_OPT)`; enforce the `10_000`-cell table cap on decode and CSV parse; walk ancestor folders for `list`/`search` trash exclusion; and fence structured fields in `NotesService.swift` under `--wrap-untrusted`.
- **Update ADR 0014 in place, schemas, `CODING_STANDARDS.md`, `docs/designs/cobble-notes.md`, `README.md`, and `skills/notes/SKILL.md`** in the same pull request.

## Non-Goals

Every exclusion below states whether it is a verified technical constraint, Charter rule, or scope boundary:

- **No replacement of passive SQLite reads or `NotesGzip` *(technical constraint)*:** No public macOS API reads **Checklist Items**, CRDT tables, **Note Tags**, **Note Links**, or **Embedded Transcripts** without launching Apple Notes. `NotesGzip` (68 lines over `zlib`) stays because Apple's `Compression` framework (`COMPRESSION_ZLIB`) implements raw DEFLATE without gzip headers or CRC trailers.
- **No migration of `attach`, `create --markdown`, or `table` to broken native routes *(technical constraint)*:** Live macOS 27.2.1 probes proved ScriptingBridge and AppleScript `make new attachment with data` embed one `ICAttachment` twice as duplicate visible cards on screen, HTML-only `create --markdown` drops Apple Notes' quote bar, magenta inline-code pill, clickable `- [ ]` **Checklist Items**, and collapsible heading styles, and `CreateTableLinkAction` fails Shortcuts.app import (*"features not supported on this device"*).
- **No title-only rename on rich Notes *(technical constraint)*:** Live testing `[note setName:]` on a rich **Note** (containing a **Checklist Item**, table, and file **Note Attachment**) showed it preserves the native objects (~3 s flush) **but** only updates SQLite `ZTITLE1` while leaving line 1 of the **Note** body unchanged, desyncing title from body. Keep `rich_content_protected` on `update --title` for rich **Notes**.
- **No `--dry-run` preview mode or `--force` on `folder trash` *(Charter Rule 9 & owner decision)*:** `--dry-run` is removed across write commands; pre-write guards still fail closed before any mutation runs, and `trash` / `folder trash` move items to Apple Notes' recoverable Recently Deleted.
- **No raw HTML authoring on `create`/`update` *(owner decision)*:** `--html-file` and `--html-body` are removed because native Markdown (`create --markdown`, `append --markdown`) produces higher-fidelity Notes formatting and eliminates the `XMLDocument` title-dedup pass. (`create` and `update` continue accepting plain text via `--body` / `--body-file`; `create --markdown` targets iCloud **Notes Accounts** only and returns `markdown_account_unsupported` on local `"On My Mac"` accounts.)
- **No Vision PDF text-layer skipping (`PDFPage.string`) *(technical constraint)*:** Vision runs only on explicit `cobble notes attachments inspect --extract-document` calls for image and PDF **Note Attachments** (never on normal **Note** reads). Skipping Vision via `PDFPage.string` would add PDFKit branching while dropping structured `tables`, `lists`, embedded scans, and barcodes on digital PDFs.
- **No speculative riders without measured pain *(Charter Rule 8)*:** Do not add a `NotesAppIntentsProbe` cache (~1 ms parse cost vs. 500–1,600 ms writes), do not add a `NotesFileArgRewriter.swift` wrapper over the two existing caller-side file forwarders, do not make `cobble doctor` shell out to `/usr/bin/shortcuts` (violates passive `doctor` in `CODING_STANDARDS.md`), do not add `completed: [String]` or `sourceKind` schema wrappers where existing `warnings` / error messages suffice, and keep `NotesShortcutsManifestStore` creating its `0600` temp file before atomic rename.
- **No new Scope Token plumbing *(Charter Rule 11)*:** Scope Tokens (`COBBLE_SCOPE_TOKEN`) are slated for full removal in Calendar/Phone/Core. Do not add new scope-token checks or hardening in Notes; keep existing call sites compiling against `main` until Core deletes `ScopePolicy`.
- **No edits to shared `Sources/SmithSQLite/` *(scope boundary)*:** Folding `NotesImmutableConnection` onto a shared `SmithSQLite` `immutable` URI opener stays deferred to the [End-of-Charter Cross-Domain Pass](./architecture-pruning-charter.md#end-of-charter-cross-domain-pass).

## Critical User Journeys (CUJs)

### CUJ 1: Cold-Start and Warm Direct Apple Events CRUD Without Pre-Warm Ceremony
- **Given:** `Cobblesmith.app` holds Full Disk Access and Apple Notes Automation consent, and `Notes.app` is either running or cleanly quit.
- **When:** A caller runs `cobble notes create` (plain text, including a title with extra whitespace), `update`, `move`, `trash`, or `folder create|rename|trash`.
- **Then:** Pre-write guards read `NoteStore.sqlite` with `requireWAL: false`, `CNotesScriptingBridge` dispatches through the internal `NotesBridgeSending.send(_:)` seam (auto-launching `Notes.app` hidden without stealing focus under an `8 s` unified deadline), an uncancelled `Task` shields the in-flight write and readback from client disconnect, and SQLite readback confirms action-specific postconditions.

### CUJ 2: Pure-Markdown Shortcut v2 for Tables, Note Links, and Native Markdown Notes
- **Given:** The user has installed the `Cobblesmith Notes Bridge` v2 helper Shortcut, and for `create --markdown` targets an iCloud **Notes Account** (local `"On My Mac"` accounts fail closed with `markdown_account_unsupported`).
- **When:** An agent runs `cobble notes create --markdown` (default or non-default `--folder`), `cobble notes table create` (with optional `--name` caption and CSV containing special characters or newlines), or `cobble notes link add --target <uuid> --label "Project Spec"`.
- **Then:** `create --markdown` runs Apple Notes' native Markdown importer (`CreateNoteLinkAction`, retrying `-1728` in Swift up to `4 s` on post-create `move` for non-default folders); `table` and `link` both route through `append-markdown` using the shared 6-line literal escaper; the host-side uniqueness check blocks cross-account Shortcut mismatches pre-dispatch; and host-side readback verifies `COBBLE_NOTES_BRIDGE_V2_OK`, decoded table cells / target **Note Link**, and **Locked Note** / preservation guards.

### CUJ 3: Fail-Closed SQLite Schema, Scoped Reads & Unbounded SQL Tags
- **Given:** `cobble notes` reads `NoteStore.sqlite` (live WAL or cleanly quit guarded `immutable=1`).
- **When:** A safety-critical column (`ZACCOUNT8`, `ZACCOUNT7`, `ZSERVERSHAREDATA`, `ZMARKEDFORDELETION`, `ZFOLDERTYPE`, `ZSMARTFOLDERQUERYJSON`) is missing, a WAL sidecar is unreadable (not `ENOENT`), or `cobble notes tags` runs across a large library.
- **Then:** Missing safety columns fail closed (`notes_schema_unsupported`), unreadable WAL sidecars fail closed (`notes_store_not_ready`), and `notes tags` counts live tags via one SQL `SELECT DISTINCT` query with Swift case-folding and no 500-**Note** decode limit.

### CUJ 4: Collision-Free Attachment Export & Single-Pass Vision Extraction
- **Given:** A **Note** holds multiple **Note Attachments** with colliding fallback filenames, an offline cloud-only attachment, and a mixed PDF containing text and a 1D/2D barcode.
- **When:** An agent runs `cobble notes attachments export` and `cobble notes attachments inspect --extract-document`.
- **Then:** Export reserves unique final destinations across the batch before staging (zero overwrites under `--overwrite`), marks derivative exports with `preview: true` (omitted when false), reports skipped offline attachment IDs in `warnings` (exiting `attachment_not_downloaded` when all requested items are offline), and extracts PDF text, tables, lists, and 1D/2D barcodes in one `RecognizeDocumentsRequest` pass with `barcodeDetectionOptions.enabled = true` via `DocumentVisionExtractor.extractDocument(from: URL)`.

### CUJ 5: Clean Production Surface Without Test Scaffolding or Dead Commands
- **Given:** A release `cobble` binary built from `main`.
- **When:** A user inspects `cobble notes --help`, `cobble schema`, `cobble doctor`, or `skills/notes/SKILL.md`.
- **Then:** Hidden `notes reap-smoke`, hidden `notes prepare-write`, `COBBLE_NOTES_TEST_STORE_ROOT`, `--dry-run`, `--html-file`/`--html-body`, and dead `checklist --state` flags are gone; `cobble notes attach` stays on `AddFileAttachmentLinkAction`; and both live smoke suites clean up their own created **Notes Folder** IDs.

## Technical Plan (Architecture)

Each behavioral rule is specified once in this section and referenced by name in later sections.

### High-Level Data Flow

`CobbleNotes` operates across three layers inside the signed `Cobblesmith.app` **Permission Host** (shared modules `SmithCore`, `SmithSQLite`, and `SmithVision` provide IPC/paths, SQLite access, and Vision OCR):

```text
                          cobble notes <subcommand>
                                      │
          (existing caller-side file forwarders for --body-file / --file / --csv-file)
                                      │
                        Permission Host (Cobblesmith.app)
             ┌────────────────────────┴────────────────────────┐
             │                                                 │
       Passive Reads                                   Serialized Writes
  (Full Disk Access; no launch)                  (notes Write Lane, 40s wait,
             │                                    uncancelled Task shield)
             ▼                                                 │
     NotesSQLiteReader                            ┌────────────┴────────────┐
  • SmithSQLite (WAL) + guarded                   │                         │
    immutable=1 clean-quit path          Primary Engine              Exception Engine
  • Fail-closed safety columns         CNotesScriptingBridge       Shortcut Bridge v2
    (ZSERVERSHAREDATA on notes         • Internal send(_ mutation) • Pure native App Intents
     & folders)                          seam over CNSB* (8s         (no append-html branch)
  • Full folder load (~51ms; no          unified deadline;         • Host SQLite uniqueness
    NotesWriteTargets)                   default hidden launch       check before dispatch
  • Shared SmithProtobufWireReader       flags 0x100300)           • create --markdown (+ Swift
  • NotesGzip + 10k-cell table cap     • create (plain), update,     -1728 move retry <= 4s)
  • One SQL SELECT DISTINCT tags         move, trash, folder CRUD  • append-markdown (also
  • SUM(a.Z_OPT) attachment rev        • Inline 10-line plain-text   handles table + link)
  • SmithVision 1-pass OCR+barcode       <div> helper (no          • attach (1 clean card)
    via existing URL protocol            NotesHTMLFormatter.swift) • pin, tag, checklist --add,
                                                                     export-pdf
                                                  │                         │
                                                  └────────────┬────────────┘
                                                               ▼
                                                    SQLite Readback Verification
                                                  • Action-specific postconditions
                                                  • Normalized title check (skipped on create)
                                                  • Immediate note_locked refusal + cell proof
                                                               │
                                                               ▼
                                                         Write Receipt
```

### 1. SQLite Read, Decoding & Schema Safety Consolidation

- **Guarded `immutable=1` & WAL sidecar safety (no `SmithSQLite` edits):** Keep `NotesImmutableConnection` and its clean-quit fingerprint guard in `NotesStoreLocator.swift` until the end-of-charter shared `SmithSQLite` pass. Delete `COBBLE_NOTES_TEST_STORE_ROOT`, and distinguish `ENOENT` (absent WAL sidecar) from unreadable `stat` failures (`notes_store_not_ready`) instead of mapping all failures to size `0`.
- **Delete `NotesWriteTargets.swift`:** Always load all **Notes Folders** in `NotesSQLiteReader` on reads and writes (`~51 ms` measured end-to-end across a 15-folder library), eliminating the empty-folder Markdown **Write Receipt** bug. Amend `CODING_STANDARDS.md:19` to read: *"Single-ID reads and single-container writes must query only the target record or container (by identifier, UUID, or primary key) rather than scanning entire stores, except where a small in-memory container tree (such as Apple Notes folders) is cheaper and simpler to load in one query than running recursive lineage lookups."*
- **Fail-closed schema resolution & shared folders:** Remove multi-column `ZACCOUNT*` fallbacks (`ZACCOUNT8 -> ZACCOUNT4 -> ZACCOUNT`, `ZACCOUNT7 -> ZACCOUNT3 -> ZACCOUNT`) in `NotesSchemaResolver.swift`. Lock every safety-critical key to one verified macOS 27 column — `ZACCOUNT8` (folder account), `ZACCOUNT7` (note account), `ZSERVERSHAREDATA` (share marker, matching `NotesSchemaResolver.swift:96`), `ZMARKEDFORDELETION` (deletion marker), `ZFOLDERTYPE`, and `ZSMARTFOLDERQUERYJSON` — and fail closed with `notes_schema_unsupported` when absent. Add `isShared: Bool` (derived from `ZSERVERSHAREDATA IS NOT NULL`) to `NotesFolderRecord` in the folder SQL query, and refuse folder mutations (`renameFolder`, `trashFolder`) on shared folders with `NotesErrors.folderShared` (code `folder_shared`).
- **Shared protobuf wire reader & bounded table decoding:** Rebase `NotesProtobufWire.swift` onto `SmithCore`'s `SmithProtobufWireReader`, keeping thin Notes message accessors. Keep `NotesGzip.swift` unchanged (`zlib`). Add a `10_000`-cell logical cap (`rows * columns <= 10_000`) in `NotesTableDecoder.swift` and propagate decode errors cleanly (replacing `try?` at `NotesTableDecoder.swift:220`). Fix `NotesService.hydrate` (`NotesService.swift:185,196`) by adding a `failClosed: Bool` mode (and returning `warnings: [String]` when `failClosed == false`): on read commands (`get`/`list`), omit a failed table or **Embedded Transcript** and append a `warnings` entry; when called from `richState` (pre-write/readback preservation), pass `failClosed: true` so a decode failure throws `rich_content_protected`. In `NotesSearchEngine.swift:47` (whole-body rendering for search snippets), skip undecodable bodies with a page warning rather than failing the whole search.
- **Unbounded SQL tags, revision aggregate, ancestor trash, fencing & export fixes:**
  - Replace the 500-**Note** body-decode loop in `NotesSearchEngine.swift` (`tags`) with one SQL query: `SELECT DISTINCT n.Z_PK, t.ZALTTEXT, t.ZTOKENCONTENTIDENTIFIER, n.ZACCOUNT7` over `ZICCLOUDSYNCINGOBJECT t JOIN ZICCLOUDSYNCINGOBJECT n ON n.Z_PK = t.ZNOTE1` filtering `t.ZTYPEUTI1 = 'com.apple.notes.inlinetextattachment.hashtag'`, `COALESCE(t.ZMARKEDFORDELETION, 0) = 0`, `COALESCE(n.ZMARKEDFORDELETION, 0) = 0`, `COALESCE(n.ZISPASSWORDPROTECTED, 0) = 0`, and permitted **Notes Account** primary keys; filter out Notes whose folder is trashed via the loaded in-memory ancestor-folder map, then normalize (`ZALTTEXT`, else `"#" + ZTOKENCONTENTIDENTIFIER.lowercased()`), Unicode case-fold, and count distinct `n.Z_PK` values per tag in Swift (so a **Note** holding both `#Work` and `#work` counts once, matching existing semantics). Remove the 500-**Note** scan cap and its `"Reached content decode limit (500)."` warning (`NotesSearchEngine.swift:204`, leaving `stoppedEarly` on `search` untouched).
  - Align `list`/`search` trashed-folder exclusion to walk ancestor **Notes Folders** in memory using the loaded folder map (matching write guards).
  - Change the attachment-version subquery at `NotesSQLiteReader.swift:291` from `MAX(a.Z_OPT)` to `SUM(a.Z_OPT)` over non-deleted attachments (`SUM` returns SQLite `INTEGER`, or `NULL` when no attachments exist so existing `row.int64("attachmentOpt") ?? 0` at `NotesModels.swift:317` works unchanged; unlike `TOTAL()`, which returns `REAL` and would coerce to `0`). Update `NotesSchemaFixtures.swift` for the one-time revision token change.
  - In `NotesService.swift`, extend the `--wrap-untrusted` fencing helper (~10 lines) to fence **Checklist Item** `text`, each table cell string, **Note Link** `text` (leaving `targetNoteId`, `url`, `status` unfenced), and **Embedded Transcript** segment `text`, keeping internal readback at `wrapUntrusted: false` and updating CLI help text at `NotesCommand.swift:119`.
  - Remove the component-wise `openat`/`O_NOFOLLOW` container path walk in `NotesAttachmentResolver.swift` and delete the now-unused `NotesService.readContainedAttachment` (`NotesService.swift:118-133`), retaining output-side `SmithPathSafety`/`SmithPublishedFile`. Reserve all unique final destinations (including `<id-prefix>-<basename>` collision fallbacks, incrementing `-2`, `-3` if still occupied) across the batch before staging so `--overwrite` never clobbers an earlier file. Omit `preview` when exporting originals and emit `preview: true` only for preview derivatives; report skipped cloud-only attachment IDs in `warnings` (exiting `attachment_not_downloaded` when all requested attachments are offline).

### 2. Apple Events Write Path Simplification (`CNotesScriptingBridge` & `CobbleNotes/Writes`)

- **Delete `NotesHiddenAppLauncher.swift` and hidden `notes prepare-write`:**
  - Read pre-write guards with `requireWAL: false` (live WAL when `Notes.app` is open, guarded `immutable=1` when cleanly quit). Both ScriptingBridge (`~1.6 s` cold, hidden, zero focus steal) and Shortcuts (`~1.3 s` cold) auto-launch `Notes.app` when closed, and the post-write readback loop retries until the WAL opens.
  - Raise all three deadline points in `CNotesScriptingBridge.m` from `4 s` (`240` ticks) to one unified `8 s` (`480` ticks) deadline (`app.timeout = 480`, `delegate.deadline = uptime + 8.0`, `MIN(480, remainingTicks)`).
  - Move the ~15-line hidden launch helper from `NotesHiddenAppLauncher.swift:51` into `NotesDomainDescriptor.swift` strictly for interactive `cobble authorize`, replacing `launcher: (any NotesAppLaunching)? = nil` on `CobbleNotesDomain.makeDescriptor` with `launchHiddenForAuthorization: (@Sendable () throws -> Void)? = nil` so the existing authorize unit test (`NotesWriteCoordinatorUnitTests.swift:171-187`) stays injected without launching real `Notes.app`.
- **Collapse write-dispatch layers & drop `NotesSerialExecutor.swift`:**
  - Delete `LiveNotesBridgeController.swift`. Reuse internal `NotesPreparedWrite.Mutation` as the single 7-case enum passed directly to internal `NotesBridgeSending.send(_ mutation: NotesPreparedWrite.Mutation) throws -> String`, implemented by internal `LiveNotesBridgeSender` calling the seven `CNSB*` Objective-C bridge functions directly.
  - Delete `NotesSerialExecutor.swift`, remove `makeWarmService: { _ in NotesSerialExecutor() }` (`NotesDomainDescriptor.swift:71`) and all `host.service(NotesSerialExecutor.self, ...)` lookups (`NotesWriteCommands.swift:14,70,81-84`, `NotesRichCommands.swift:18-19`), and shield all four serialized write/export entry points — `NotesWriteCoordinator.perform`, `NotesShortcutsBridge.performRich`, `NotesShortcutsBridge.createMarkdown` (`+CreateAndExport.swift:30`), and `NotesShortcutsBridge.exportPDF` (`+CreateAndExport.swift:101`) — via an uncancelled `Task { ... }.value` hop.
  - Delete `NotesClock` / `LiveNotesClock`; use `ContinuousClock` directly across `NotesWriteCoordinator`, `NotesShortcutsBridge` (including `importedShortcutUUID` at `NotesShortcutsBridge.swift:139-147`), and `-1728` move retry.
- **Remove `--dry-run`, all 15 Request structs, `--html-file`/`--html-body`, `NotesHTMLFormatter.swift`, and `reap-smoke`:**
  - Remove `--dry-run` across all Notes write commands, coordinators, Shortcut execution paths, schemas, and `skills/notes/SKILL.md`, routing via `CommandRoute.write(to: CobbleNotesDomain.descriptor, dryRun: false, ...)` (`NotesDomainDescriptor.swift:34`, `CommandRoute.swift:107`).
  - Replace all **15** single-use public request structs (7 in `NotesWriteModels.swift`, 8 in `NotesShortcutsModels.swift`) with direct typed method parameters while retaining existing public typealiases (`Page`, `WritePage`, `PDFPage`), `--account` on folder rename/trash, `--title` on `createMarkdown`, and all output receipt/report structs. Move `maxInlineAttachmentBytes` (`25 * 1024 * 1024`, formerly `NotesAttachRequest.maxInlineBytes` at `NotesShortcutsModels.swift:102`) onto `NotesShortcutsBridge`, and delete the unused `filePath` attach branch (`+Operations.swift:52-64`) and its test (`NotesShortcutsBridgeTests.swift:30`).
  - Remove `--html-file` and hidden `--html-body` from `NotesBodyOptions` (`NotesWriteCommands.swift`), `create`, `update`, and `createMarkdown`; delete `NotesHTMLFormatter.swift` completely and inline a ~10-line `private static func plainTextHTML(title: String?, text: String?) -> String` helper inside `NotesWriteCoordinator.swift` (escaping `& < > " '` and wrapping lines in `<div>...</div>` for ScriptingBridge's HTML `body` property).
  - Delete `NotesSmokeReaper.swift`, `trashFolder(_:requiringSmokePrefix:)` (`NotesWriteCoordinator+Folders.swift:34`), and hidden `cobble notes reap-smoke`; move smoke folder cleanup into `Tests/CobbleNotesTests/NotesSmokeCleanup.swift` for both opt-in live suites.
- **Readback verification fixes:**
  - Skip exact title equality on `create` (the returned Core Data ID + account + folder prove creation) and normalize horizontal whitespace (trim + collapse runs of spaces/tabs) when verifying titles/names on `update` and `folder rename`, keeping action-specific folder/trash/body postconditions.
  - Exclude deleted attachment rows (`ZMARKEDFORDELETION = 1`) from `NotesPreservationVerifier.swift` (which already refuses any live attachment before table decoding), and keep `rich_content_protected` on rich `update --title`.

### 3. Shortcut Bridge v2 Consolidation (Pure Native Intents, Zero `append-html`)

- **Delete `append-html` (`getrichtextfromhtml`) branch & dead `checklist --state`:**
  - Define one 6-line shared helper `NotesRichContent.escapeMarkdownLiteral(_ text: String) -> String`: replace `&` → `&amp;`, backslash-escape `\ | * _ ~ \` [ ] # < >` (not `(` or `)`), replace `:` → `&#58;`, and replace `\r\n`/`\r`/`\n` → `&#10;`.
  - Route `cobble notes table create` through `append-markdown`: reject CSV tables exceeding `10_000` cells (`rows.count * cols > 10_000`) inside `parseCSV` with existing `invalid_csv` (keeping `parseCSV`'s existing ragged-row `invalid_csv` rejection — no ragged-row padding); emit optional caption `name` (when non-empty) as `escapeMarkdownLiteral(name) + "\n\n"` above the Markdown table; emit row 0 as the Markdown header row with every cell escaped via `escapeMarkdownLiteral`. Delete `tableHTML` and the `append-html` Shortcut branch (`NotesShortcutsWorkflowGenerator.swift:154-161`).
  - Route `cobble notes link add` through `append-markdown` as `"[\(escapeMarkdownLiteral(label ?? linked.title))](applenotes:note/\(identifier))"` (keeping the `linked.title` default when `label == nil` and verifying the target **Note Link** on readback). Delete `linkHTML` and the duplicate HTML escaper.
  - Delete the always-failing `checklist --state` CLI flags, `NotesChecklistStateChange`, `NotesRichOperation.checklistState` (`NotesShortcutsModels.swift:41`), and `changeChecklistState`.
  - Retain `create --markdown` (`CreateNoteLinkAction` with `interpretAsMarkdown: true`), `attach` (`AddFileAttachmentLinkAction`), `pin`/`unpin` (`PinNotesLinkAction`), `checklist --add` (`CreateChecklistItemLinkAction`), `tag add|remove` (`CreateTagLinkAction` + `AddTagsToNotesLinkAction` / `RemoveTagsFromNotesLinkAction`), rich `append`, and `export-pdf` (`makepdf`).
- **Host-side uniqueness guard, explicit v2 markers, `exportPDF` & `-1728` move retry:**
  - Bump `NotesShortcutsManifest.currentWorkflowVersion` to `2`, update the workflow comment and deterministic UID namespace in `NotesShortcutsWorkflowGenerator.swift:64,298` (`"Cobblesmith Notes Bridge v2"`, `"cobblesmith/notes-bridge/v2/"`), emit `COBBLE_NOTES_BRIDGE_V2_OK` on every non-PDF action success and `COBBLE_NOTES_BRIDGE_V2_REFUSED` on target refusal (`export-pdf` outputs raw PDF bytes verified by `%PDF` prefix). Missing or unexpected output on any non-PDF action fails as `uncertain_write`.
  - **Host-side uniqueness check (shared by `performRich` and `exportPDF`):** Before dispatching each Shortcut step inside the serialized **Write Lane**, read all non-trashed **Notes** across all accounts in `NoteStore.sqlite` (excluding `COALESCE(ZMARKEDFORDELETION, 0) = 1` and Notes under any trashed folder or trashed ancestor folder where `ZFOLDERTYPE = 1` or `COALESCE(ZMARKEDFORDELETION, 0) = 1`, matching Apple's live-verified `filter.notes` behavior). Match exact `title == state.title` and decoded body containing `state.scopeText`; count any same-title **Locked Note** or undecodable body as a match (fail closed). Refuse pre-dispatch with `notes_shortcut_refused` (without naming other **Notes Accounts**) unless the match count equals `1`. Retain the existing in-Shortcut `selectTarget` plist conditionals as defense-in-depth.
  - Update `exportPDF` (`NotesShortcutsBridge+CreateAndExport.swift:101-147`) to drop `ensureNotesReady()`, read its in-lane snapshot with `requireWAL: false`, run inside an uncancelled `Task { ... }.value` hop, and execute the shared host-side uniqueness check before dispatching `export-pdf`.
  - In `NotesShortcutsBridge+CreateAndExport.swift:59`, when moving a newly created Markdown **Note** to a non-default `--folder`, retry `NotesBridgeError` where `appleEventStatus == -1728 && !mutationAcknowledged` (where `mutationAcknowledged` means the Apple Event reply did not confirm the move) every `250 ms` up to `moveRetryTimeoutMilliseconds` (default `4_000 ms`, configurable on `internal init` for fast unit tests). Raise `NotesShortcutsBridge.requiredWriteLaneWaitMilliseconds` from `30_000` to `40_000` so the worst-case lane budget (`20,000 ms` Shortcut + `2,000 ms` create readback + `4,000 ms` retry window + `8,000 ms` final move Apple Event + `2,000 ms` move readback = `36,000 ms`) stays within the queued-writer wait limit without adding a per-call timeout to the C bridge.
  - Update `NotesAppIntentsProbe.swift`: delete `checklistStateSupportedInBridge` (`:18-26`), requirement row `:78`, and `"SetChecklistItemCheckedLinkActionv2"` from `knownActions` (`:14`); update `.tableCreate` and `.linkAdd` requirements (`:79-80`) to require `AppendToNoteLinkAction: ["entity", "text", "interpretAsMarkdown"]`. Keep `NotesAppIntentsProbe` uncached (~1 ms parse), keep `NotesShortcutsManifestStore`'s `0600` temp-file-before-atomic-rename writes, and keep `cobble doctor` strictly passive.
  - In `pollReadback` (`NotesShortcutsBridge+Execution.swift:200`), catch `NotesErrors.noteLocked` explicitly and rethrow immediately (bypassing the `try?` retry loop so a newly locked **Note** fails immediately with `note_locked` instead of timing out as `uncertain_write`).
  - On multi-step `mutateTags` / `checklist`: for `tag remove`, filter out tags already absent from the target **Note** on the host before dispatch so Shortcuts never invokes `CreateTagLinkAction` for absent tags (when every requested tag is already absent, return a confirmed no-op receipt with `0` Shortcut steps). If any step fails after ≥1 earlier step succeeded, throw `uncertain_write` naming the already-confirmed items in the error message (no new schema fields, per-step receipts, resume, or rollback).

### 4. Vision Single-Pass Extraction & Existing CLI File Forwarders

- **`Sources/SmithVision/DocumentVisionExtractor.swift` & `Sources/CobbleNotes/NotesService.swift`:**
  - Delete the `LiveDocumentVisionExtractor` downcast in `NotesService.swift:106-111` and call `configuration.visionExtractor.extractDocument(from: file.url)` directly (zero changes to `DocumentVisionExtractor` protocol and zero `CobbleScreenTests` edits). Delete the now-unreferenced `LiveDocumentVisionExtractor.extractDocument(from: Data)` (`DocumentVisionExtractor.swift:42-51`).
  - Replace the 10-extension check in `NotesService.swift:170-174` with `UTType` (`typeUTI`) conformance (`.image`, `.pdf`).
  - Set `request.barcodeDetectionOptions.enabled = true` on `RecognizeDocumentsRequest` and delete the redundant second `DetectBarcodesRequest` fallback pass (`DocumentVisionExtractor.swift:211-213`).
- **`Sources/cobble/NotesWriteCommands.swift` & `NotesRichCommands.swift`:**
  - Keep the two existing caller-side file-forwarding helpers (`NotesBodyOptions.forwardFiles` in `NotesWriteCommands.swift`, simplified after removing `htmlFile`/`htmlBody`, and `forwardingFile` in `NotesRichCommands.swift`) rather than introducing a new rewriter file.

## Open Questions

None open. Every key behavioral boundary was verified live on macOS 27.2.1:
- **Cold-launch auto-launch:** With `Notes.app` cleanly quit, cold ScriptingBridge create completed in `~1.6 s` (`hidden=1`, `active=0`, frontmost app unchanged), and cold `/usr/bin/shortcuts run` auto-launched `Notes.app` and completed `create-markdown` in `~1.3 s` with SQLite visibility in `~216 ms`.
- **Pure-Markdown `table`, caption & `link` lossless round-trip:** Using `escapeMarkdownLiteral`, all **14/14** table torture-test cells (tags, emphasis, links, bare URLs with parens, pipes, commas, backslashes, `< > &`, empty cells, `&#10;` newlines), an escaped table caption (`#notatag **notbold** https://example.com/a:b [x]`), and an escaped **Note Link** label (`[A|B] #notatag **nb** https://x.com/a:b`) round-tripped verbatim with `0` mismatches, `1` native table, `1` native **Note Link**, and `0` minted **Note Tags**.
- **Shortcut trashed-Note filter behavior:** Running `Cobblesmith Notes Bridge` (`export-pdf`) targeting a trashed **Note** in `Recently Deleted` (`ZFOLDERTYPE = 1`) returned `COBBLE_NOTES_BRIDGE_V1_REFUSED` (identical to a nonexistent **Note**), confirming `is.workflow.actions.filter.notes` excludes trashed **Notes**.
- **Apple Notes 27.2.1 hard limits:** ScriptingBridge and AppleScript `make new attachment with data` embed one `ICAttachment` twice on screen; `CreateTableLinkAction` fails Shortcuts.app import (*"features not supported on this device"*); `[note setName:]` on rich **Notes** updates `ZTITLE1` while leaving line 1 of the body out of sync; GUI tag deletion sets `ZMARKEDFORDELETION = 1` and Shortcut tag removal deletes the row (live SQL parity matched `3` distinct tags / `11` links); and `RecognizeDocumentsRequest` with `barcodeDetectionOptions.enabled = true` extracts both QR and 1D Code128 barcodes in one pass.

## Alternatives Considered

### Alternative A: Move `create --markdown` to Swift `AttributedString(markdown:)` HTML + Apple Events
- **Pros:** Runs directly via ScriptingBridge (~200–400 ms) and works on local `"On My Mac"` accounts.
- **Cons:** Requires a ~100-line custom HTML walker, and live `cobble screen` comparison snapshots proved Apple Notes' HTML importer drops the quote bar, magenta inline-code pill, clickable `- [ ]` **Checklist Items**, and collapsible headings — while the Shortcut remains required anyway for `attach`, `pin`, `tag`, `checklist --add`, rich `append`, and `export-pdf`.
- **Reason for Rejection:** Visual fidelity loss without retiring the Shortcut dependency.

### Alternative B: Move `attach` to Native ScriptingBridge `make new attachment with data`
- **Pros:** Removes the Shortcut `add-file` branch and 25 MiB base64 forwarding.
- **Cons:** Live `cobble screen` snapshots and AppleScript checks proved an Apple Notes 27.2.1 bug that embeds the same `ICAttachment` **twice** in the visible **Note** body (`initWithProperties:@{@"contents": url}` fails with `-10000`).
- **Reason for Rejection:** Cannot ship duplicate visible attachment cards; keep `attach` on `AddFileAttachmentLinkAction`.

### Alternative C: Replace CSV-to-Table with `CreateTableLinkAction` or Keep `append-html`
- **Pros:** `CreateTableLinkAction` accepts raw CSV in metadata; keeping `append-html` avoids a Markdown escaper.
- **Cons:** macOS 27.2.1 Shortcuts.app refuses importing `CreateTableLinkAction` (*"features not supported on this device"*), and keeping `append-html` retains `getrichtextfromhtml`, `tableHTML`, `linkHTML`, and duplicate HTML escaping even though `escapeMarkdownLiteral` passed all 14 cell cases plus caption and link-label tests live.
- **Reason for Rejection:** `CreateTableLinkAction` is blocked at import; `append-markdown` retires `append-html` with lossless round-trip fidelity.

### Alternative D: Keep `NotesHiddenAppLauncher` / `prepare-write`, `--dry-run`, or `--html-file`
- **Pros:** Pre-warms `Notes.app` outside the **Write Lane**, exposes `--dry-run` preview receipts, and allows raw HTML body overwrites on `update`.
- **Cons:** Retains ~300 production lines (including `NotesHTMLFormatter.swift`'s `XMLDocument` parser) and an extra host IPC round-trip on every write even though both write engines auto-launch `Notes.app`, Charter Rule 9 retires `--dry-run`, and native Markdown supersedes raw HTML authoring.
- **Reason for Rejection:** Deletes three redundant layers while retaining hidden cold-start behavior and recoverable Recently Deleted protection.

### Alternative E: Keep `openat`/`O_NOFOLLOW` Container Walk
- **Pros of keeping:** Guards against a symlink planted inside `~/Library/Group Containers/group.com.apple.notes/` pointing outside the Notes container.
- **Cons of keeping:** Planting a symlink inside Apple's protected Notes group container already requires Full Disk Access, and keeping the walk forces a `Data` downcast bypass around `DocumentVisionExtractor`'s `URL` protocol seam.
- **Reason for Rejection:** Output-side `SmithPathSafety` / `SmithPublishedFile` and Vision's `readRegularFileNoFollow` remain intact; removing the container walk removes ~55 lines (`NotesAttachmentResolver` + `readContainedAttachment` + `extractDocument(from: Data)`) and removes the Vision protocol downcast.

### Alternative F: Replace `NotesGzip` with `Compression`, Skip Vision on Digital PDFs, or Strip `NotesShortcutsManifestStore` to Bare UUID Check
- **Pros:** Saves ~60 lines on gzip, avoids rasterizing digital PDFs, and trims manifest checks.
- **Cons:** `COMPRESSION_ZLIB` is raw DEFLATE (no gzip header/CRC); `PDFPage.string` drops structured `tables`, `lists`, embedded scans, and barcodes; bare UUID checks drop `workflowVersion` upgrade detection needed for v1->v2 refresh.
- **Reason for Rejection:** Verified technical constraints; keep `NotesGzip`, single-pass Vision on `--extract-document`, and `0600` atomic `workflowVersion` manifests.

## Risks & Mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Existing users still have helper Shortcut v1 installed | Rich commands fail until refreshed | `NotesShortcutsManifestStore` enforces `workflowVersion == 2` and fails closed (`notes_shortcut_invalid`) with remediation pointing to one-time `cobble notes shortcuts install`. |
| Rolling back PR via `git revert` after installing Shortcut v2 | v1 binary rejects v2 manifest/Shortcut | After `git revert` and reinstall, re-run `cobble notes shortcuts install` to restore v1. |
| Dirty-quit store (`-shm` absent with non-empty `-wal`) | `withSnapshot` throws `notes_store_not_ready` and nothing launches `Notes.app` to recover it | Same behavior as passive reads; error remediation instructs opening `Notes.app` once to flush WAL recovery. |
| Narrow staleness window between `immutable=1` pre-write read and cold launch | Another device's iCloud edit arrives right as `Notes.app` launches | `immutable=1` runs only when `Notes.app` is cleanly quit (`-shm` absent, `-wal` empty, fingerprint unchanged); `--if-revision` and post-write readback still validate final state. |
| Removal of `openat`/`O_NOFOLLOW` walk inside Notes group container | Symlink inside Apple's container could be followed on attachment export | Planting a symlink inside `~/Library/Group Containers/group.com.apple.notes/` requires Full Disk Access; Vision reads use `readRegularFileNoFollow` and output writes enforce `SmithPathSafety`/`SmithPublishedFile`. |
| One-time revision token change (`MAX(a.Z_OPT)` -> `SUM(a.Z_OPT)`) | Any cached `--if-revision` token from before upgrade mismatches once | Agents re-read the **Note** (`cobble notes get`) on `revision_conflict` and retry safely. |
| Out-of-process `SharingExtension` create not yet merged into `Notes.app` | Non-default `--folder` Markdown create `move` hits `-1728` | Swift retries `-1728` every `250 ms` up to `4 s`; `requiredWriteLaneWaitMilliseconds` rises to `40_000 ms` to cover the `36 s` worst-case lane budget. |
| Future macOS release renames a safety-critical `NoteStore.sqlite` column | Scoped reads or guarded writes could mis-scope | `NotesSchemaResolver` locks one verified column per safety key and fails closed (`notes_schema_unsupported`). |
| Removal of `--dry-run` without `--force` on `folder trash` | No preview receipt before trashing a folder | Apple Notes moves trashed **Notes** and **Notes Folders** to recoverable Recently Deleted, and pre-write guards fail closed before dispatch. |

## Intentional Contract Changes (Charter Rules 2 & 9 — All Updated in This PR)

| # | Contract Area | Before | After |
| --- | --- | --- | --- |
| 1 | `--dry-run` on Notes writes | Accepted on 16 write commands (`status: "dry_run"`, `"dryRun"` in schema `engine` enum) | Removed across all Notes write commands, coordinators, schemas, and `SKILL.md` |
| 2 | `--html-file` & `--html-body` on `create`/`update` | Accepted raw HTML files via `NotesHTMLFormatter` (`XMLDocument`) | Removed from CLI, coordinator, models, and `SKILL.md` (use `--markdown` for formatted writes or `--body`/`--body-file` for plain text) |
| 3 | `checklist --state` & `availableActions` | Flags accepted (always threw `notes_intent_unavailable`); `SetChecklistItemCheckedLinkActionv2` listed in `knownActions` | Dead `--item`/`--state` CLI flags, enum, dispatch, and `knownActions` entry removed (`shortcuts status` / `cobble doctor` no longer report the unused action) |
| 4 | Hidden `notes prepare-write` & `notes reap-smoke` | Shipped hidden CLI subcommands | Removed from shipped CLI |
| 5 | `COBBLE_NOTES_TEST_STORE_ROOT` | Production env var overriding SQLite store path | Deleted; tests inject `storeRootURL` explicitly |
| 6 | Helper Shortcut workflow version | `workflowVersion: 1` (`append-html` + `_REFUSED` check) | `workflowVersion: 2` (pure native intents, `append-markdown` for table/link, `COBBLE_NOTES_BRIDGE_V2_OK`, host uniqueness check; one-time `shortcuts install`) |
| 7 | Attachment export items | Preview derivatives unlabeled; silent offline skips | Adds omit-when-false `preview: true` boolean on preview items; lists skipped offline IDs in existing `warnings` (exits `attachment_not_downloaded` if all offline) |
| 8 | Multi-step tag / checklist partial errors & absent tag removal | Threw `notes_shortcut_refused` ("nothing changed"); `tag remove` ran `CreateTagLinkAction` for absent tags | Throws `uncertain_write` naming confirmed items in error message; absent tag removal skipped pre-dispatch (zero-step no-op receipt when all are absent) |
| 9 | `notes tags` | Body-decoded up to 500 **Notes** (`"Reached content decode limit (500)."` warning) | Unbounded SQL `SELECT DISTINCT` query with Swift Unicode case-folding; 500-**Note** decode-limit warning removed |
| 10 | **Note** revision token | `MAX(a.Z_OPT)` across attachments | `SUM(a.Z_OPT)` across non-deleted attachments (one-time `--if-revision` invalidation) |
| 11 | Ancestor trash exclusion & shared folders | `list`/`search` checked folder's own flag only; folder writes skipped folder-level sharing | `list`/`search` walk ancestor folders; folder writes refuse shared **Notes Folders** with `folder_shared` |
| 12 | Table decode cap, CSV cap & preservation errors | No cell cap; `try?` swallowed table/transcript errors | `10_000`-cell cap in decoder and `parseCSV` (`invalid_csv`); reads omit failed table/transcript and push `warnings`; `richState` preservation fails closed (`rich_content_protected`) |
| 13 | Safety-column fallbacks | Multi-column `ZACCOUNT8 -> ZACCOUNT4 -> ZACCOUNT` fallbacks | Single verified column per safety key (`ZACCOUNT8`, `ZACCOUNT7`, `ZSERVERSHAREDATA`, `ZMARKEDFORDELETION`, `ZFOLDERTYPE`, `ZSMARTFOLDERQUERYJSON`); missing columns fail closed (`notes_schema_unsupported`) |
| 14 | `--wrap-untrusted` structured fields | Fenced aggregate body/transcript only | Also fences **Checklist Item** `text`, table cells, **Note Link** `text`, and transcript segment `text` (`NotesService.swift`) |
| 15 | `notes` **Write Lane** wait limit | `30_000 ms` | `40_000 ms` (`NotesShortcutsBridge.requiredWriteLaneWaitMilliseconds`, ADR 0014, `docs/designs/cobble-notes.md:66`) |

## Non-Functional Requirements

- **Security & Privacy:** All `cobble notes` commands remain `allowDirect: false` inside the signed `Cobblesmith.app` **Permission Host**. Removing multi-column `ZACCOUNT*` fallbacks and requiring safety columns closes fail-open bypasses; host-side Shortcut uniqueness checks close cross-account Shortcut mismatches without revealing other accounts; caller-side `--body-file`/`--file`/`--csv-file` reading keeps arbitrary paths outside the Full Disk Access host; output-side `SmithPathSafety`/`SmithPublishedFile` stay enforced; and Shortcut manifests keep `0600` temp-file-before-atomic-rename writes.
- **Performance & Latency:** Eliminating `prepare-write` removes one IPC round-trip per write; enabling `barcodeDetectionOptions.enabled = true` eliminates the second Vision pass; one SQL `SELECT DISTINCT` removes the 500-**Note** body-decode loop on `notes tags`; full folder loads measure `~51 ms` end-to-end across a 15-folder library.
- **macOS Compatibility & Release Hygiene:** Targets macOS 27 (`platforms: [.macOS("27.0")]`). Zero test-only production hooks remain once `COBBLE_NOTES_TEST_STORE_ROOT` is deleted.

## Additional Resources

- [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md)
- [GLOSSARY.md](../../GLOSSARY.md)
- [CODING_STANDARDS.md](../../CODING_STANDARDS.md)
- [ADR 0014 (updated in place in this PR)](../adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md)
- [docs/designs/cobble-notes.md](../designs/cobble-notes.md)
- [skills/notes/SKILL.md](../../skills/notes/SKILL.md)

## Future Improvements

- **End-of-Charter Shared `SmithSQLite` Pass:** Fold `NotesImmutableConnection` (~100 lines in `NotesStoreLocator.swift`) onto a shared `SmithSQLite` `immutable: Bool` URI opener alongside the other SQLite-backed domains.
- **Unified Semantic Index Adapter for Notes:** When Apple Notes is later wired into `SearchHostSources`, propagate partial/unreadable-store metadata matching Charter Rule 7 so degraded reads never prune indexed entries.
- **Native ScriptingBridge Attachment Re-Check:** Re-test `make new attachment with data` on future macOS 28 releases; if Apple fixes the duplicate-card embedding bug, `attach` can move off Shortcuts.
- **Future Shortcut Batching / Single-Step Create:** Evaluate passing plural tag lists in one Shortcut run and creating an empty **Note** in a target folder via ScriptingBridge followed by `append-markdown` if latency warrants it.

---

## Numbered Acceptance Scenarios

These scenarios define the checkable behavioral contract for acceptance tests:

1. **Guarded immutable reads, WAL sidecar errors & env cleanup:** Cleanly quit `NoteStore.sqlite` reads succeed through `NotesImmutableConnection` with before/after file fingerprinting; unreadable WAL sidecars fail closed (`notes_store_not_ready`) distinct from `ENOENT`; and `COBBLE_NOTES_TEST_STORE_ROOT` is removed.
2. **Fail-closed SQLite safety columns & shared folders:** Removing `ZACCOUNT8`/`ZACCOUNT7` (while competing `ZACCOUNT*` columns remain) or omitting `ZSERVERSHAREDATA`, `ZMARKEDFORDELETION`, `ZFOLDERTYPE`, or `ZSMARTFOLDERQUERYJSON` fails closed (`notes_schema_unsupported`). Folder mutations refuse shared **Notes Folders** (`folder_shared`).
3. **Full folder loads, SQL tags & complete Markdown receipts:** With `NotesWriteTargets.swift` deleted, writes load all **Notes Folders**, `create --markdown` returns populated `folderId`/`folderPath`, and `notes tags` counts live tags via one SQL `SELECT DISTINCT` query with Swift Unicode case-folding (counting `#Work` + `#work` in one **Note** once, excluding `ZMARKEDFORDELETION = 1` and trashed ancestor folders, with no 500-**Note** decode cap).
4. **Cold-start and warm writes without `prepare-write`, `NotesHiddenAppLauncher`, `NotesSerialExecutor`, `NotesHTMLFormatter`, or Request structs:** Pre-write guards read with `requireWAL: false` so cold writes succeed when `Notes.app` is closed (both Apple Events and Shortcuts); CRUD verbs dispatch through internal `NotesBridgeSending.send(_:)` under an `8 s` unified bridge deadline; plain-text HTML formatting lives inline in `NotesWriteCoordinator.swift`; and all 15 single-use request structs plus `--html-file`/`--html-body` are removed while preserving `--account` on folder ops and `--title` on `createMarkdown`.
5. **Disconnect cancellation shielding:** Cancelling a caller's task mid-write across `perform`, `performRich`, `createMarkdown`, or `exportPDF` lets the in-flight operation and readback finish inside its uncancelled `Task` before releasing the `notes` **Write Lane** to the next writer.
6. **Whitespace-normalized title receipts & preserved rich-rename guard:** `create` confirms on returned Core Data ID + account + folder without stalling on title whitespace differences; `update` and `folder rename` normalize horizontal whitespace while verifying action-specific folder/trash/body postconditions; and title-only `update --title` on rich **Notes** remains protected by `rich_content_protected` (with deleted attachments excluded from the guard).
7. **Pure-Markdown Shortcut v2 for `table` & `link` (zero `append-html`):** `table create` rejects ragged or `>10_000`-cell CSV with `invalid_csv`, emits escaped caption (`name`) + escaped Markdown table cells via `escapeMarkdownLiteral` over `append-markdown`, and verifies decoded cells on readback; `link add` sends `[escapedLabel](applenotes:note/<UUID>)` (defaulting label to target title) over `append-markdown` and verifies target link readback; `append-html`, `tableHTML`, and `linkHTML` are removed.
8. **Host-side Shortcut uniqueness check, explicit v2 markers, immediate Locked Note refusal & partial-failure reporting:** Before Shortcut dispatch on `performRich` and `exportPDF`, the host-side uniqueness check refuses with `notes_shortcut_refused` unless exactly 1 non-trashed **Note** across all accounts matches exact title + body containing `scopeText` (counting locked/undecodable same-title Notes as matches without leaking other accounts); all non-PDF Shortcut actions require `COBBLE_NOTES_BRIDGE_V2_OK` (missing marker → `uncertain_write`); `NotesShortcutsManifestStore` enforces `workflowVersion == 2`; `pollReadback` rethrows `note_locked` immediately instead of timing out as `uncertain_write`; multi-step tag/checklist failure after ≥1 confirmed step throws `uncertain_write` naming confirmed items; and absent tag removal skips `CreateTagLinkAction` (returning a zero-step no-op receipt when all requested tags are already absent).
9. **Non-default Markdown folder `-1728` retry, 40 s lane budget & Shortcut `attach`:** Non-default `--folder` Markdown creates retry `-1728` (`!mutationAcknowledged`) every `250 ms` up to `4 s` before returning `uncertain_write`, `requiredWriteLaneWaitMilliseconds` is `40_000`, and `attach` uses `AddFileAttachmentLinkAction` with inline `Data` capped at `NotesShortcutsBridge.maxInlineAttachmentBytes` (`25 MiB`).
10. **Collision-free batch attachment export & warning/preview reporting:** Batch export reserves unique final destinations (including ID-prefixed collision fallbacks) before staging so `--overwrite` never clobbers an earlier export; derivative exports emit `preview: true` (omitted for originals); skipped offline IDs appear in `warnings` (and all-offline batches exit `attachment_not_downloaded`).
11. **Bounded table decoding, `SUM(a.Z_OPT)` revision, ancestor trash & structured `--wrap-untrusted`:** Tables exceeding `10_000` cells fail decode (`get`/`list` omit and push `warnings`; `richState` fails closed with `rich_content_protected`); `SUM(a.Z_OPT)` changes revision when any non-deleted attachment changes; `list`/`search` walk ancestor folders for trash exclusion; and `--wrap-untrusted` fences **Checklist Item** `text`, table cells, **Note Link** `text`, and transcript segment `text` in `NotesService.swift`.
12. **Single-pass Vision, clean CLI, schemas & migrated smoke suites:** `NotesService` calls `DocumentVisionExtractor.extractDocument(from: URL)` directly (no downcast), uses `UTType` (`typeUTI`), and `LiveDocumentVisionExtractor` sets `barcodeDetectionOptions.enabled = true` with the second `DetectBarcodesRequest` pass and `extractDocument(from: Data)` deleted; `--dry-run`, `--html-file`/`--html-body`, `checklist --state`, hidden `reap-smoke`, hidden `prepare-write`, and old doc-prose cutover checks are removed (keeping `install-macos.sh` testing and `NotesSmokeCleanup.swift`); and `ADR 0014`, `CODING_STANDARDS.md`, `docs/designs/cobble-notes.md`, `README.md`, `skills/notes/SKILL.md`, and schemas are updated consistently.

---

## Detailed Implementation Plan

All four slices below are **logical review groupings within one cohesive pull request**, validated by **one final build, lint, and test gate** (`swift build`, `swift build -c release`, `swift test`, `swiftlint lint --strict`). Do not introduce throwaway intermediate shims between slices.

### Interface Contracts

#### Objective-C Bridge (`Sources/CNotesScriptingBridge/include/CNotesScriptingBridge.h`)

The seven `CNSB*` C functions keep their existing signatures; `CNotesScriptingBridge.m` raises all three timeout points from `4 s` (`240` ticks) to `8 s` (`480` ticks: `app.timeout = 480`, `delegate.deadline = uptime + 8.0`, `MIN(480, remainingTicks)`).

#### Internal Bridge Seam & Public Coordinator / Shortcut Signatures (`Sources/CobbleNotes/`)

```swift
// Sources/CobbleNotes/Writes/NotesWriteProtocols.swift (internal: NotesPreparedWrite.Mutation is internal)
protocol NotesBridgeSending: Sendable {
    /// Executes one Apple Event mutation and returns the created or mutated object's Core Data ID.
    func send(_ mutation: NotesPreparedWrite.Mutation) throws -> String
}

/// Production implementation calling CNSB* directly (replaces LiveNotesBridgeController.swift).
struct LiveNotesBridgeSender: NotesBridgeSending { ... }

// Sources/CobbleNotes/NotesDomainDescriptor.swift
public enum CobbleNotesDomain {
    public static func makeDescriptor(
        storeRootURL: URL? = nil,
        launchHiddenForAuthorization: (@Sendable () throws -> Void)? = nil,
        shortcutsManifestStore: NotesShortcutsManifestStore? = nil,
        intentsProbe: NotesAppIntentsProbe? = nil
    ) -> DomainDescriptor
}

// Sources/CobbleNotes/Writes/NotesWriteCoordinator.swift (plain parameters; 7 write request structs deleted)
public struct NotesWriteCoordinator: Sendable {
    public typealias Page = SmithPage<EmptyOutcomeExtras, NotesWriteReceipt>

    public init(
        serviceConfiguration: NotesServiceConfiguration,
        readbackTimeoutMilliseconds: Int = 8_000
    )
    internal init(
        serviceConfiguration: NotesServiceConfiguration,
        bridge: any NotesBridgeSending = LiveNotesBridgeSender(),
        readbackTimeoutMilliseconds: Int = 8_000
    )
    public func create(title: String?, body: String?, folder: String?, account: String?) async throws -> Page
    public func update(id: String, title: String?, body: String?, ifRevision: String?) async throws -> Page
    public func move(id: String, folder: String, account: String?, ifRevision: String?) async throws -> Page
    public func trash(id: String, ifRevision: String?) async throws -> Page
    public func createFolder(name: String, parent: String?, account: String?) async throws -> Page
    public func renameFolder(target: String, name: String, account: String?) async throws -> Page
    public func trashFolder(target: String, account: String?) async throws -> Page
}

// Sources/CobbleNotes/Shortcuts/NotesShortcutsBridge.swift (plain parameters; 8 shortcut request structs deleted)
public struct NotesShortcutsBridge: Sendable {
    public static let defaultShortcutDeadlineMilliseconds = 20_000
    public static let defaultReadbackTimeoutMilliseconds = 2_000
    public static let requiredWriteLaneWaitMilliseconds = 40_000
    public static let maxInlineAttachmentBytes = 25 * 1024 * 1024

    public typealias WritePage = SmithPage<EmptyOutcomeExtras, NotesWriteReceipt>
    public typealias PDFPage = SmithPage<EmptyOutcomeExtras, NotesPDFExportReceipt>

    public init(
        serviceConfiguration: NotesServiceConfiguration,
        controller: any NotesShortcutsControlling = LiveNotesShortcutsController(),
        manifestStore: NotesShortcutsManifestStore = NotesShortcutsManifestStore(),
        probe: NotesAppIntentsProbe = NotesAppIntentsProbe(),
        temporaryDirectoryURL: URL? = nil,
        shortcutDeadlineMilliseconds: Int = Self.defaultShortcutDeadlineMilliseconds,
        readbackTimeoutMilliseconds: Int = Self.defaultReadbackTimeoutMilliseconds
    )
    internal init(
        serviceConfiguration: NotesServiceConfiguration,
        scriptingBridge: any NotesBridgeSending = LiveNotesBridgeSender(),
        controller: any NotesShortcutsControlling = LiveNotesShortcutsController(),
        manifestStore: NotesShortcutsManifestStore = NotesShortcutsManifestStore(),
        probe: NotesAppIntentsProbe = NotesAppIntentsProbe(),
        temporaryDirectoryURL: URL? = nil,
        shortcutDeadlineMilliseconds: Int = Self.defaultShortcutDeadlineMilliseconds,
        readbackTimeoutMilliseconds: Int = Self.defaultReadbackTimeoutMilliseconds,
        moveRetryTimeoutMilliseconds: Int = 4_000
    )
    public func createMarkdown(title: String?, body: String?, folder: String?, account: String?) async throws -> WritePage
    public func append(id: String, text: String, markdown: Bool, section: String?, prepend: Bool, ifRevision: String?) async throws -> WritePage
    public func setPinned(id: String, pinned: Bool, ifRevision: String?) async throws -> WritePage
    public func attach(id: String, fileData: Data, filename: String, ifRevision: String?) async throws -> WritePage
    public func checklist(id: String, addItems: [String], ifRevision: String?) async throws -> WritePage
    public func createTable(id: String, csv: String, name: String?, ifRevision: String?) async throws -> WritePage
    public func mutateTags(id: String, tags: [String], adding: Bool, ifRevision: String?) async throws -> WritePage
    public func addLink(id: String, targetNoteId: String, label: String?, ifRevision: String?) async throws -> WritePage
    public func exportPDF(id: String, outputPath: String, overwrite: Bool) async throws -> PDFPage
}

// Shortcut v2 constants (NotesShortcutsManifest.swift & NotesShortcutsWorkflowGenerator.swift)
// NotesShortcutsManifest.currentWorkflowVersion = 2
// okStatus = "COBBLE_NOTES_BRIDGE_V2_OK" (checked on all actions except "export-pdf")
// refusedStatus = "COBBLE_NOTES_BRIDGE_V2_REFUSED"
// Supported actions: "create-markdown", "append-markdown", "append-text", "set-pinned",
// "add-file", "create-checklist-item", "add-tag", "remove-tag", "export-pdf"

// Sources/CobbleNotes/Reads/NotesModels.swift
// NotesAttachmentExportItem adds `public var preview: Bool?` (nil for originals, true for preview derivatives)
// NotesFolderRecord adds `let isShared: Bool` (from ZSERVERSHAREDATA IS NOT NULL)
// Skipped offline attachment IDs emitted in SmithPage.warnings (no new extras struct)
```

### Slice 1 — Fail-Closed Read/Decode Layer, Shared Protobuf & Single-Pass Vision

#### 1. `Sources/CobbleNotes/SQLite/NotesStoreLocator.swift` & `Sources/CobbleNotes/SQLite/NotesSchemaResolver.swift` (Modify)
- **Changes:** Apply Section 1 store/schema rules (delete `COBBLE_NOTES_TEST_STORE_ROOT`, distinguish `ENOENT` vs. unreadable WAL sidecars, lock all six safety columns with zero multi-column fallbacks).

#### 2. `Sources/CobbleNotes/SQLite/NotesWriteTargets.swift` (Delete) & `Sources/CobbleNotes/Reads/NotesSQLiteReader.swift`, `NotesSearchEngine.swift`, `NotesModels.swift` (Modify)
- **Changes:** Delete `NotesWriteTargets.swift`; load all **Notes Folders** (selecting `ZSERVERSHAREDATA` onto `NotesFolderRecord.isShared`) in `NotesSQLiteReader`; walk ancestor folders in memory for `list`/`search` trash exclusion; change `NotesSQLiteReader.swift:291` from `MAX(a.Z_OPT)` to `SUM(a.Z_OPT)`; switch `NotesSearchEngine.tags` to the Section 1 `SELECT DISTINCT` SQL query + Swift case-folding (removing the 500-**Note** decode-limit warning) and handle `NotesSearchEngine.swift:47` decode failures with a page warning; add `preview: Bool?` to `NotesAttachmentExportItem`.

#### 3. `Sources/CobbleNotes/Decoding/NotesProtobufWire.swift`, `NotesTableDecoder.swift` (Modify)
- **Changes:** Rebase `NotesProtobufWire.swift` onto `SmithProtobufWireReader` (keeping `NotesGzip.swift` unchanged); enforce the `10_000`-cell cap in `NotesTableDecoder.swift` and propagate errors at `:220`.

#### 4. `Sources/CobbleNotes/Reads/NotesAttachmentResolver.swift`, `Sources/CobbleNotes/NotesService.swift`, `Sources/CobbleNotes/NotesErrors.swift`, `Sources/SmithVision/DocumentVisionExtractor.swift` (Modify)
- **Changes:** Remove `openat`/`O_NOFOLLOW` container walk in `NotesAttachmentResolver.swift`; reserve batch export filenames and emit `preview: true` / offline `warnings`; in `NotesService.swift`, delete `readContainedAttachment` (`:118-133`) and the `LiveDocumentVisionExtractor` downcast (`:106-111`), call `extractDocument(from: file.url)` directly, replace 10 extensions with `UTType` (`typeUTI`), add `failClosed` + `warnings` handling on `hydrate` (`:185`, `:196`), and extend `--wrap-untrusted` fencing (~10 lines); add `NotesErrors.folderShared` (`folder_shared`) in `NotesErrors.swift`; in `DocumentVisionExtractor.swift`, delete `extractDocument(from: Data)` (`:42-51`), set `request.barcodeDetectionOptions.enabled = true`, and delete `DetectBarcodesRequest` fallback (`:211-213`).

### Slice 2 — Apple Events Write Simplification & Dead-Layer Removal

#### 5. Deleted Production Files (Delete — 5 files here; 6 total with `NotesWriteTargets.swift`)
1. `Sources/CobbleNotes/Writes/NotesHiddenAppLauncher.swift`
2. `Sources/CobbleNotes/Writes/LiveNotesBridgeController.swift`
3. `Sources/CobbleNotes/Writes/NotesSerialExecutor.swift`
4. `Sources/CobbleNotes/Writes/NotesSmokeReaper.swift`
5. `Sources/CobbleNotes/Writes/NotesHTMLFormatter.swift`

#### 6. `Sources/CobbleNotes/NotesDomainDescriptor.swift` & `Sources/CNotesScriptingBridge/CNotesScriptingBridge.m` (Modify)
- **Changes:** Remove `makeWarmService: { _ in NotesSerialExecutor() }` (`NotesDomainDescriptor.swift:71`), move the ~15-line hidden launch helper from `NotesHiddenAppLauncher.swift:51` behind `launchHiddenForAuthorization` on `makeDescriptor`, keep `doctor` passive; update `CNotesScriptingBridge.m` to the unified `8 s` (`480` ticks) deadline.

#### 7. `Sources/CobbleNotes/Writes/` Retained Files (Modify)
- **Files:** `NotesWriteProtocols.swift`, `NotesWriteModels.swift`, `NotesPreparedWrite.swift`, `NotesWriteCoordinator.swift`, `NotesWriteCoordinator+Folders.swift`, `NotesWriteSnapshot.swift`, `NotesPreservationVerifier.swift`
- **Changes:**
  - `NotesWriteProtocols.swift`: Replace `NotesBridgeControlling`, `NotesAppLaunching`, and `NotesClock` with internal `NotesBridgeSending` / `LiveNotesBridgeSender`.
  - `NotesWriteModels.swift`: Delete all 7 write request structs (keeping `NotesWriteReceipt`).
  - `NotesWriteCoordinator.swift` & `+Folders.swift`: Read pre-write guards with `requireWAL: false`, wrap `perform` in an uncancelled `Task { ... }.value` hop, remove `--dry-run`, `--html-body`, and `trashFolder(_:requiringSmokePrefix:)` (`+Folders.swift:34`), inline the ~10-line `plainTextHTML(title:text:)` helper, use plain method parameters and `ContinuousClock`, and refuse shared folders with `folder_shared`.
  - `NotesPreparedWrite.swift`: Apply Section 2 title-readback rules (skip exact title on `create`, normalize horizontal whitespace on `update`/`folder rename`).
  - `NotesWriteSnapshot.swift`: Remove `NotesWriteTargets` parameter from `withWriteReader` and expose `folder.isShared` on folder snapshots.
  - `NotesPreservationVerifier.swift`: Exclude deleted attachments (`ZMARKEDFORDELETION = 1`), keep `rich_content_protected` on rich `update --title`.

### Slice 3 — Shortcut v2 Pure-Native Consolidation & Host Uniqueness Guard

#### 8. `Sources/CobbleNotes/Shortcuts/` (Modify)
- **Files:** `NotesShortcutsWorkflowGenerator.swift`, `NotesShortcutsBridge.swift`, `NotesShortcutsBridge+CreateAndExport.swift`, `NotesShortcutsBridge+Execution.swift`, `NotesShortcutsBridge+Operations.swift`, `NotesShortcutsBridge+Verification.swift`, `NotesAppIntentsProbe.swift`, `NotesShortcutsManifest.swift`, `NotesShortcutsModels.swift`
- **Changes:**
  - `NotesShortcutsModels.swift`: Delete all 8 shortcut request structs, `NotesChecklistStateChange`, and `NotesRichOperation.checklistState` (`:41`), keeping the report/receipt structs.
  - `NotesShortcutsBridge.swift`: Set `requiredWriteLaneWaitMilliseconds = 40_000`, add `maxInlineAttachmentBytes`, drop `launcher`/`executor`/`clock` stored properties, add the `internal init` overload, and switch `importedShortcutUUID` (`:139-147`) to `ContinuousClock`.
  - `NotesShortcutsWorkflowGenerator.swift` & `NotesShortcutsManifest.swift`: Bump `currentWorkflowVersion` to `2`, update comment/UID namespace (`:64,298`) to `v2`, emit `COBBLE_NOTES_BRIDGE_V2_OK` / `COBBLE_NOTES_BRIDGE_V2_REFUSED`, delete `append-html` branch (`:154-161`), and keep `0600` temp-file-before-atomic-rename manifest writes.
  - `NotesShortcutsBridge+Execution.swift` & `+Verification.swift`: Wrap `performRich` in an uncancelled `Task { ... }.value` hop; read pre-write guards with `requireWAL: false`; implement the Section 3 host-side uniqueness check; require `COBBLE_NOTES_BRIDGE_V2_OK` on non-PDF actions; catch and rethrow `NotesErrors.noteLocked` inside `pollReadback` (`:200`); call `hydrate(..., failClosed: true)` inside `richState`; remove `--dry-run`, `tableHTML`, `linkHTML`, and duplicate HTML escaping; add `escapeMarkdownLiteral` and the `10_000`-cell check in `parseCSV`.
  - `NotesShortcutsBridge+Operations.swift` & `+CreateAndExport.swift`: Route `createTable` and `addLink` through `append-markdown`; delete `changeChecklistState` and the unused `filePath` attach branch (`+Operations.swift:52-64`); wrap `createMarkdown` (`+CreateAndExport.swift:30`) and `exportPDF` (`:101`) in uncancelled `Task { ... }.value` hops, drop `ensureNotesReady()` and use `requireWAL: false` in `exportPDF`, and run the shared uniqueness check in `exportPDF`; add bounded `-1728` move retry at `+CreateAndExport.swift:59`; filter absent tags on the host before `remove-tag` (zero-step no-op when all absent); throw `uncertain_write` naming confirmed items on partial multi-step tag/checklist failure.
  - `NotesAppIntentsProbe.swift`: Remove `checklistStateSupportedInBridge` (`:18-26`), requirement `:78`, and `"SetChecklistItemCheckedLinkActionv2"` from `knownActions` (`:14`); add `"interpretAsMarkdown"` to `.tableCreate` and `.linkAdd` requirements (`:79-80`).

### Slice 4 — CLI, Docs, Schemas & Test Coverage Mapping

#### 9. `Sources/cobble/NotesCommand.swift`, `NotesWriteCommands.swift`, `NotesRichCommands.swift`, `NotesShortcutsCommands.swift` (Modify)
- **Changes:** Keep the two existing caller-side file-forwarding helpers (removing `htmlFile`/`htmlBody` from `NotesBodyOptions` in `NotesWriteCommands.swift`); remove hidden `prepare-write`, hidden `reap-smoke`, `host.service(NotesSerialExecutor.self, ...)` (`NotesWriteCommands.swift:14,70,81-84`, `NotesRichCommands.swift:18-19`), `--dry-run` (using `CommandRoute.write(to: CobbleNotesDomain.descriptor, dryRun: false, ...)`), `--html-file`/`--html-body`, and `checklist --state`; update `NotesShortcutsCommands.swift:17-21` (`NotesExportPDF`) to drop `dryRun:`/`warmsUp:`/`launchesNotes:` and pass plain parameters; update `--wrap-untrusted` help text at `NotesCommand.swift:119`.

#### 10. `Sources/CobbleSchemas/SchemaDescriptorsNotes.swift` *(if `Sources/CobbleSchemas` still exists on `origin/main`)*, `docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md`, `CODING_STANDARDS.md`, `docs/designs/cobble-notes.md`, `README.md`, `skills/notes/SKILL.md` (Modify)
- **Changes:**
  - `SchemaDescriptorsNotes.swift` *(conditional on `Sources/CobbleSchemas` still existing on `origin/main`)*: Remove `"dryRun"` from the `engine` enum (`:113`) and add optional `preview` boolean on `NotesAttachmentExportItem`. If Calendar/Phone/Core has already deleted `Sources/CobbleSchemas` and `Tests/CobbleSchemaContractTests` on `origin/main`, omit these schema edits and schema test updates.
  - `docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md`: Update in place — remove pre-lane hidden launch requirement, update lane wait from `30,000 ms` to `40,000 ms` (`:12`), replace `getrichtextfromhtml` with `append-markdown`, remove `checklist --state` note, and record Charter pruning update.
  - `CODING_STANDARDS.md`: Replace line 19 with the exact sentence specified in Section 1.
  - `docs/designs/cobble-notes.md`: Update the `30,000 ms` Write Lane figure (`:66`) to `40,000 ms`, remove `--dry-run`, `--html-file`, `prepare-write`, `reap-smoke`, `checklist --state`, and 500-**Note** tag cap references, and document Shortcut v2 and `folder_shared`.
  - `README.md` (`:117`): Update Notes feature summary to remove `--dry-run` / HTML-file references.
  - `skills/notes/SKILL.md`: Update line 6 ("previews"), line 31 (export offline/preview behavior), line 42 (closed Notes launch note), line 84 (partial-failure guidance), guard table (`folder_shared`), `--html-file` / `--dry-run` / `checklist --state` removals, unbounded tags, and structured `--wrap-untrusted` fencing.

#### 11. Test File Cleanups & New Helper
- **Created (1 test helper):** `Tests/CobbleNotesTests/NotesSmokeCleanup.swift` (trashes explicitly tracked smoke-created **Notes Folder** IDs via normal `folder trash`, replacing `reap-smoke` for `NotesHostedWriteAcceptanceTests.swift` and `NotesShortcutsBridgeTests+Preservation.swift`).
- **Existing test cleanups for deleted symbols (edit in place):**
  - `Tests/CobbleNotesTests/NotesPackagingAndCutoverAcceptanceTests.swift`: Trim historical doc-prose cutover checks while keeping `installerBundlesAndLinksNotesSkillInIsolatedHome` (`:82`).
  - `Tests/CobbleNotesTests/NotesDomainRegistrationTests.swift`: Remove the remaining `NotesSmokeReaper.swift` check in `glossaryAdr0014AndSmokePrefixReuseExist` (`:113-117`, or delete the test once Reminders' PR drops the `RemindersSmokeReaper.swift` check).
  - `Tests/CobbleNotesTests/NotesWriteCoordinatorUnitTests.swift`: Update S-18 authorize test (`:171-187`) to inject `launchHiddenForAuthorization`; remove `NotesSmokeReaper.validateSmokeName` (`:108-115`) and `NotesSerialExecutor` (`:140-168`) tests.
  - `Tests/CobbleNotesTests/NotesWriteMockBridge.swift`: Conform `MockNotesBridge` (`:57`) to internal `NotesBridgeSending`.
  - `Tests/CobbleNotesTests/NotesHostedWriteAcceptanceTests.swift`: Remove `NotesSmokeReaper.validateSmokeName` (`:30`) and the stale `"no smoke-prefixed folder remains"` check (`:24-25`) in favor of `NotesSmokeCleanup`; run CLI flag/error assertions through the existing `TestProcess` helper (no `"cobble"` dependency added to `Package.swift`).
  - `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift`: Remove the deleted `filePath` attach test (`:30`) and `checklist --state` tests.

#### 12. Acceptance Scenario -> Test Coverage Matrix (Editing Existing `S-NN` Cases In Place Where Present)

| Scenario | Exact Test Files | Required Assertions / Behavior Checked |
| --- | --- | --- |
| **1** | `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesReviewHardeningTests.swift` | Clean-quit `immutable=1` read succeeds with fingerprint check; unreadable WAL sidecar throws `notes_store_not_ready` distinct from `ENOENT`; `COBBLE_NOTES_TEST_STORE_ROOT` is ignored. |
| **2** | `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests+Fixtures.swift`, `Tests/CobbleNotesTests/NotesWriteCoordinatorUnitTests.swift` | Missing `ZACCOUNT8`/`ZACCOUNT7` (with competing `ZACCOUNT*` present) or missing `ZSERVERSHAREDATA`/`ZMARKEDFORDELETION`/`ZFOLDERTYPE`/`ZSMARTFOLDERQUERYJSON` throws `notes_schema_unsupported`; folder rename/trash on a shared folder throws `folder_shared`. |
| **3** | `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests+Fixtures.swift`, `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift` | `notes tags` SQL query excludes `ZMARKEDFORDELETION = 1` and trashed ancestor folders, counts `#Work` + `#work` in one Note once, and scales past 500 Notes without a cap warning; `create --markdown` receipt populates `folderId`/`folderPath`. |
| **4** | `Tests/CobbleNotesTests/NotesWriteCoordinatorUnitTests.swift`, `Tests/CobbleNotesTests/NotesWriteCoordinatorUnitTests+Doubles.swift`, `Tests/CobbleNotesTests/NotesWriteMockBridge.swift`, `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift`, `Tests/CobbleNotesTests/NotesHostedWriteAcceptanceTests.swift` | Cold Apple Event and cold Shortcut writes read pre-write guards with `requireWAL: false` and dispatch directly; CRUD verbs route through internal `NotesBridgeSending.send(_:)` under the `8 s` deadline; S-18 authorize test uses `launchHiddenForAuthorization`; folder rename/trash preserve `account`; `createMarkdown` preserves `title`. |
| **5** | `Tests/CobbleNotesTests/NotesWriteCoordinatorUnitTests.swift`, `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift` | Cancelling caller task mid-operation across `perform`, `performRich`, `createMarkdown`, and `exportPDF` lets the in-flight operation and readback finish inside its uncancelled `Task` before returning. |
| **6** | `Tests/CobbleNotesTests/NotesWriteCoordinatorUnitTests.swift`, `Tests/CobbleNotesTests/NotesReviewHardeningTests.swift` | `create` confirms without exact title equality when Notes normalizes whitespace; `update` and `folder rename` confirm under normalized horizontal whitespace; rich `update --title` still throws `rich_content_protected`; deleted attachments (`ZMARKEDFORDELETION = 1`) do not trip preservation guard. |
| **7** | `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift`, `Tests/CobbleNotesTests/NotesShortcutsBridgeTests+Doubles.swift`, `Tests/CobbleNotesTests/NotesShortcutsBridgeTests+Preservation.swift` | `table create` rejects ragged or `>10_000`-cell CSV with `invalid_csv`, escapes all 14 cell edge cases + caption via `escapeMarkdownLiteral` over `append-markdown`, and verifies decoded table cells on readback; `link add` sends `[escapedLabel](applenotes:note/<UUID>)` (defaulting to target title) over `append-markdown` and verifies target link readback; v2 workflow plist omits `append-html` and `getrichtextfromhtml`. |
| **8** | `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift`, `Tests/CobbleNotesTests/NotesReviewHardeningTests.swift` | Host-side uniqueness check on `performRich` and `exportPDF` excludes trashed Notes/folders, counts locked/undecodable same-title Notes as matches, and throws `notes_shortcut_refused` without leaking other accounts when match count != 1; missing `COBBLE_NOTES_BRIDGE_V2_OK` throws `uncertain_write`; v1 manifest rejected by v2 bridge; `pollReadback` rethrows `note_locked` immediately; partial multi-step tag/checklist failure throws `uncertain_write` naming confirmed items; absent tag removal skips `CreateTagLinkAction` (zero-step no-op when all absent). |
| **9** | `Tests/CobbleNotesTests/NotesShortcutsBridgeTests.swift`, `Tests/CobbleNotesTests/NotesShortcutsBridgeTests+Preservation.swift` | Non-default `--folder` Markdown create retries `-1728` (`!mutationAcknowledged`) and succeeds, or throws `uncertain_write` when `moveRetryTimeoutMilliseconds` expires; `requiredWriteLaneWaitMilliseconds == 40_000`; `attach` dispatches `add-file` with inline `Data` bounded by `maxInlineAttachmentBytes` and verifies attachment readback. |
| **10** | `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesReviewHardeningTests.swift` | Batch export reserves colliding ID-prefixed fallback names under `--overwrite` without clobbering earlier files; preview derivative emits `preview: true` while original omits `preview`; mixed offline batch records offline IDs in `warnings` and all-offline batch exits `attachment_not_downloaded`. |
| **11** | `Tests/CobbleNotesTests/NotesDecodingUnitTests.swift`, `Tests/CobbleNotesTests/NotesFixtureBuilder.swift`, `Tests/CobbleNotesTests/NotesFixtureBuilder+SQLite.swift`, `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests.swift` | Tables exceeding `10_000` cells warn and omit on `get`/`list` and throw `rich_content_protected` on `richState`; `SUM(a.Z_OPT)` changes revision token on any non-deleted attachment edit; `list` and `search` exclude Notes under trashed ancestor folders; `--wrap-untrusted` fences Checklist Item `text`, table cells, Note Link `text`, and transcript segment `text` in `NotesService.swift`. |
| **12** | `Tests/SmithVisionTests/DocumentVisionExtractorTests.swift`, `Tests/CobbleNotesTests/NotesSQLiteReadAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesDomainRegistrationTests.swift`, `Tests/CobbleNotesTests/NotesPackagingAndCutoverAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesHostedWriteAcceptanceTests.swift`, `Tests/CobbleNotesTests/NotesSmokeCleanup.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests+NotesCases.swift`, `Tests/CobbleSchemaContractTests/NotesSchemaFixtures.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift` | Single-pass Vision recognizes QR and 1D Code128 with `barcodeDetectionOptions.enabled = true`; `NotesService` uses `extractDocument(from: URL)` and `UTType` (`typeUTI`); `TestProcess` CLI checks verify `--html-file`, `--dry-run`, `checklist --state`, `reap-smoke`, and `prepare-write` are rejected; `installerBundlesAndLinksNotesSkillInIsolatedHome` passes; `NotesAppIntentsProbe` requires `interpretAsMarkdown` on table/link and omits `SetChecklistItemCheckedLinkActionv2`; schema contract and token budget tests pass. |

### Verification Plan

- **Compilation, Lint & Test Gate:** `swift build`, `swift build -c release`, `swift test`, and `swiftlint lint --strict` (requiring zero new errors or warnings in all touched targets), plus signed local install via `scripts/install-macos.sh --no-link-skills --sign-identity "<identity>"`.
- **Unit & Acceptance Tests:** `swift test` across `CobbleNotesTests`, `SmithVisionTests`, `CobbleSchemaContractTests`, and `CobbleScreenTests`, enforcing Acceptance Scenarios 1–12.
- **Live macOS Verification & `cobble screen` Visual Checks (in a `[TEST - Notes Pruning]` folder left open per Charter Rule 10 unless cleanup is requested):** Exercise cold-launch Apple Events create and cold-launch Shortcut create after quitting `Notes.app`, plain/whitespace-title/Markdown `create` (default and non-default `--folder`), `attach`, `table create` (14-case CSV + escaped caption including `&#10;` multi-line cells and URLs), `link add` (escaped custom label), `tag add|remove` (including absent-tag no-op), `checklist --add`, batch export with filename collisions, and single-pass Vision OCR + 1D/2D barcode extraction. Capture **`cobble screen` Screen Snapshots** of the Notes window to visually confirm: (1) `attach` renders one attachment card, (2) `create --markdown` renders native headings, quote bar, magenta inline code, and clickable **Checklist Items**, (3) `table create` renders escaped caption + multi-line cells without literal `&#10;` or stray backslashes, and (4) `link add` renders a clickable **Note Link** with the exact escaped label.
