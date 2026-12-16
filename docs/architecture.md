# How Cobblesmith Works

A plain-English map of how Cobblesmith is put together, why each boundary exists, and how to keep future changes simple. Every bold term matches [GLOSSARY.md](../GLOSSARY.md).

---

## 1. What Cobblesmith does in one minute

Cobblesmith lets people and coding agents read and update Apple apps on macOS (`Messages`, `Photos`, `Notes`, `Reminders`, `Calendar`, `Contacts`, `Phone`, `Voice Memos`, `Maps`, and `Screen`) without disabling System Integrity Protection.

Every command follows the same shape:
- You run one CLI command (`cobble <domain> <verb>`).
- Reads never launch an Apple app, trigger a permission popup, or modify data on disk.
- Writes run in order, verify what actually landed, and return a structured **Write Receipt** as single-document JSON.
- Twelve **Shipped Skills** in `skills/` (eleven domain guides plus `cobblesmith-setup`) teach agents how to use each domain without duplicating tool docs.

---

## 2. Why Cobblesmith is two programs instead of one

Cobblesmith installs two executables: **`cobble`** (bundled inside `Cobblesmith.app`) and **`cobble-ml`** (installed beside it).

- **Why split them:** macOS grants privacy access (Full Disk Access, Photos, Calendar, Reminders, Contacts, Accessibility, Screen Recording) to a signed app bundle, not to a model runner. Keeping `Cobblesmith.app` free of Core ML and third-party model weights, and giving `cobble-ml` zero macOS privacy entitlements, means a bug in a downloaded model can never read your Apple databases directly ([ADR 0013](adr/0013-opt-in-ml-runtime-outside-permission-host.md), [ADR 0017](adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md)).
- **What stays inside `cobble`:** All Apple app domains plus Apple's built-in on-device OS frameworks (`Speech`, `Vision`, `FoundationModels`, `NaturalLanguage`). That means you can transcribe speech, classify items, and run OCR with zero third-party downloads (`--no-ml`).
- **What lives inside `cobble-ml`:** Optional third-party local models (`EmbeddingGemma 2`, `Parakeet Ultra`, `Nemotron 3`, `SigLIP 2`, `Decision 3.0 mini`, and opt-in `MLAudioTTS` neural voices) packaged inside the internal `CobbleMLRuntime` target. When `cobble` needs a model, it sends only the exact text or staged temp file to `cobble-ml` and deletes the temp file as soon as the batch finishes.

```text
  Terminal / Agent (`cobble ...`)
         │
         ├── Zero-permission commands (`maps`, local `transcribe --engine apple`)
         │   run directly in the caller's process
         │
         ├── Apple-data commands ──► Unix socket (verified by LOCAL_PEERTOKEN + code signature)
         │                               │
         │                               ▼
         │                      Cobblesmith.app (Permission Host)
         │                      ├── Holds macOS privacy grants
         │                      ├── Runs passive reads & watches concurrently
         │                      └── Serializes writes on per-app Write Lanes
         │
         └── Local ML commands ───► Mach XPC (certificate-pinned) or one-shot subprocess
                                         │
                                         ▼
                                    cobble-ml (Model Listener)
                                    ├── Zero macOS privacy entitlements
                                    └── Runs downloaded models on GPU / Neural Engine
```

---

## 3. How a command reaches an Apple app (Permission Host & Write Lanes)

Normally on macOS, every terminal, IDE, or agent harness that runs a CLI would need its own separate privacy approvals — and rebuilding an unsigned binary would wipe those approvals.

- **One diagnostic payload:** `cobble doctor` has no detail views. It prints health, remediations, privacy grants, build identity, the `ml` object, and compact per-app diagnostics without prompting ([ADR 0012](adr/0012-slim-single-json-output-contract.md)).
- **One signed Permission Host:** `Cobblesmith.app` is signed with a persistent local certificate (`Cobblesmith Local Code Signing`). When you run an Apple-data command, the `cobble` CLI checks whether `Cobblesmith.app` is already listening on `~/.local/state/cobble/permission-host.sock`. If not, it launches `Cobblesmith.app` automatically. Inside `Cobblesmith.app`, `resolvedLaunchArguments` (`Sources/cobble/Cobble.swift`) strips LaunchServices `-psn_*` tokens and defaults zero-argument launches to `serve-host`, so sandboxed callers whose `NSWorkspace.OpenConfiguration.arguments` are stripped by LaunchServices still cold-start the host cleanly. After two idle hours (`hostIdleTimeout`, default `"2h"`), the host exits on its own ([ADR 0004](adr/0004-on-demand-permission-host-and-cli-contract.md), [ADR 0018](adr/0018-core-pruning-schema-scope-retirement-and-hardened-host.md)).
- **Mutual identity verification:** Before any request leaves your terminal, both sides inspect the kernel audit token (`LOCAL_PEERTOKEN`) and `Security.framework` code signature (`PeerCodeVerifier`) so another process on the Mac cannot impersonate `cobble` or the **Permission Host**.
- **Per-app Write Lanes:** Inside `PermissionHostServer` (`Sources/SmithCore/PermissionHostServer.swift`), passive reads and `watch` streams run at the same time without blocking each other. Mutating commands join a FIFO **Write Lane** owned by their Apple app domain (`messages`, `photos`, `notes`, `reminders`, `calendar`, `contacts`). Two Reminders writes wait in line so they never race, while a Calendar write and a Photos update run in parallel.
- **Bounded 32 MiB frames and truthful errors:** Every request and response over the Unix socket is length-prefixed JSON capped at `32 MiB` (`PermissionHostSocket.maxFrameBytes`). Because `stdout` is base64-encoded inside the wire frame, bulk scans paginate well below that limit (`~8 MiB` soft budget for Messages; `1,000`–`2,000` assets per page for Photos). If any reply ever exceeds 32 MiB, `PermissionHostServer.reply` returns a typed `permission_host_frame_too_large` error frame instead of dropping the socket.

---

## 4. How the 11 domains read and write cleanly

Every domain follows two rules: **one read path** and **one write backend** (no degraded fallback readers, no `--dry-run` preview paths).

| Domain (`cobble <cmd>`) | Read Path | Write Backend | Notes & Key ADR |
| --- | --- | --- | --- |
| **Messages** (`messages`) | Read-only `chat.db` via `SmithSQLite` + `beeper/platform-imessage` | `beeper/platform-imessage` on a lease-safe secondary `Messages.app` | Refuses `--direct`; 11 verbs, bounded 3-**Turn** previews, half-open read windows, exact-ID writes ([ADR 0002](adr/0002-beeper-as-sole-messages-engine.md)) |
| **Photos** (`photos`) | Read-only `Photos.sqlite` via `SmithSQLite` (+ `psi`/`leo` search labels) | Native `PhotoKit` (`PHPhotoLibrary`) | No delete command; review candidates in a user **Album** ([ADR 0007](adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md)) |
| **Notes** (`notes`) | Read-only `NoteStore.sqlite` via `SmithSQLite` (WAL or guarded `immutable=1`) | `Notes.app` ScriptingBridge + opt-in Shortcuts v2 helper | Refuses **Locked Note** bodies ([ADR 0014](adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md)) |
| **Reminders** (`reminders`) | Read-only Reminders SQLite via `SmithSQLite` | Private `ReminderKit` (`CReminderKit`) single-save commits | EventKit kept only for TCC check ([ADR 0016](adr/0016-single-backend-reminderkit-writes-and-sqlite-only-reads.md)) |
| **Calendar** (`calendar`) | Native `EventKit` (`EKEventStore`) | Native `EventKit` (`EKEventStore`) | Occurrence IDs address single recurring instances |
| **Contacts** (`contacts`) | Native `Contacts` (`CNContactStore`) via warm `ContactResolver` | Native `Contacts` (`CNContactStore`) | Delete returns readable pre-delete `card` snapshot |
| **Phone** (`phone calls`, `phone voicemail`) | Read-only WAL `CallHistory.storedata` & `FaceTimeMessageStore-local.sqlitedb` via `SmithSQLiteWALStore` | Read-only | Refuses `--direct`; resumable `--query` transcript search |
| **Voice Memos** (`memos`) | Read-only Voice Memos database + `TSRP` **Embedded Transcripts** | Read-only | Stages local audio into `0700` temp dirs for transcription ([ADR 0003](adr/0003-fluidaudio-and-tsrp-for-transcription-and-memos.md)) |
| **Maps & Transit** (`maps`) | Native `MapKit` + read-only `CGeoServices` bridge | Read-only (no TCC grant needed) | Runs locally in caller process; zero API keys ([ADR 0019](adr/0019-native-maps-transit-and-domain-pruning.md)) |
| **Screen** (`screen`) | `ScreenCaptureKit` (all capturable windows by default; `--on-screen` for visible only) + default-on `SmithVision` OCR | Video-only capture / **Replay Buffer** | Direct `--app`/`--title` targeting; excludes configured sensitive apps at discovery and export ([ADR 0019](adr/0019-native-maps-transit-and-domain-pruning.md)) |
| **Search & ML** (`search`, `transcribe`, `speak`, `classify`, `ml`) | Schema v4 **Semantic Index** + live **Permission Host** hydration | `cobble search index sync/rebuild` | Zero plaintext stored on disk ([ADR 0017](adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md)) |

**Why there is no `--dry-run`:** Dry-run flags doubled the code surface of write commands and often promised outcomes that differed from what macOS actually did. Instead, every write applies directly, destructive deletions require `--force` (and rely on Apple's own Trash / Recently Deleted recovery), and if a write reaches an Apple app but readback fails, Cobblesmith returns an **Uncertain Write** (`retrySafe: false`, exit code `5`) so you inspect before retrying.

---

## 5. How the Semantic Index searches without saving private text

`cobble search` searches across five Apple domains (`messages`, `memos`, `photos`, `calendar`, and `reminders`) by both meaning and exact words without storing a single word of your messages, notes, or transcripts in `~/.local/state/cobble/semantic-index.sqlite`.

1. **Read & chunk in memory:** `SearchHostSources` (`Sources/cobble/SearchHostSources*.swift`) streams records through the **Permission Host** in bounded pages. Long **Conversations** are sliced on 3-hour pauses / ~900-character chunks.
2. **Embed & key-hash, then drop the text:**
   - Meaning vectors (768-dimension floats from `EmbeddingGemma 2`) are computed by the **Model Listener** (`cobble-ml`) over Mach XPC.
   - Exact-word tokens are HMAC-keyed with a secret stored in your macOS Keychain (`SemanticLexicalKey`) and inserted into SQLite's contentless FTS5 table (`index_lexical_fts`). Because the tokens are keyed hashes and the table is contentless, running `strings` on the database file reveals zero readable words.
   - Only canonical IDs, timestamps, SHA-256 content digests, vectors, and keyed FTS5 postings are written to disk (`0600`, excluded from backups).
3. **Fail closed on partial scans (Rule 7):** If any page during a sync returns a `warnings` entry (for example, a missing Photos search index or an unreadable Reminder store), the adapter withholds `activeSourceIDs` so `SemanticIndexSyncService` still upserts what it read but never prunes records it could not verify.
4. **Live hydration at query time:** When you run `cobble search "..."`, Cobblesmith ranks vectors + exact-word matches (Reciprocal Rank Fusion), then fetches the top hits live through the **Permission Host**. Anything you deleted in Apple apps disappears immediately.

---

## 6. The six shared `Smith*` building blocks

All domain modules sit on six small, focused foundation targets:

- **`SmithCore`** — JSON envelopes (`SmithPage`, `SmithOutcome`, `SmithRenderer`), typed errors (`SmithError`), `DomainRegistry`, **Permission Host** socket/server/client, path safety (`SmithPathSafety`), atomic file publishing (`SmithPublishedFile`), and text truncation (`SmithTextTruncation`). Zero third-party dependencies.
- **`SmithSQLite`** — Strictly read-only WAL-aware snapshots (`SmithSQLiteDatabase.withSnapshot`, including `immutable: Bool` URI mode for clean-shutdown Notes reads), fail-closed WAL guard (`SmithSQLiteWALStore` for Calls and Voicemail), and owner-only writable SQLite (`SmithSQLiteWritableDatabase` for Cobblesmith's own **Semantic Index**).
- **`SmithIdentity`** — Shared passive **Contact Resolution** (`ContactResolver`) backed by `PhoneNumberKit` so every domain normalizes phone numbers and emails the same way from one warm cache.
- **`SmithVision`** — Bounded Apple `Vision` text, table, list, and barcode extraction shared by `CobbleScreen` and `CobbleNotes`.
- **`SmithSubprocess`** — Deadline-bounded, output-capped external process execution.
- **`SmithMLContract`** — Shared request/response types, model revisions, and XPC/staging helpers used by both `cobble` and `cobble-ml` without pulling Core ML into `cobble`.

---

## 7. The Overbuilding Smell Test

Before merging a new feature or refactor, check these six warning signs from the pruning pass (PRs `#59`–`#66`):

1. **Two readers or two writers for one Apple app:** Are you keeping a public-framework fallback beside a Full-Disk-Access SQLite reader, or splitting writes across two frameworks? Collapse to one path.
2. **A third copy of the contract:** Are you writing a separate schema registry, shadow model struct, or preview-only `--dry-run` branch? Let Swift `Codable` + tests own the shape directly.
3. **An unmeasured workaround or optimization:** Are you claiming "Apple's API can't do X" or hand-optimizing a query without a live macOS probe and `EXPLAIN QUERY PLAN`? Measure on real stores first.
4. **An unbounded `--all` host reply:** Could a large library or mega-Conversation push a single **Permission Host** JSON response near 24 MiB raw (32 MiB base64 on the wire)? Paginate by byte budget or cursor.
5. **Silent `try?` inside an index sync:** Could a swallowed Contacts, decoder, or store error make a **Semantic Index** sync look complete and prune valid entries? Emit a `warnings` entry and withhold `activeSourceIDs`.
6. **Model weights or HTTP servers creeping into `cobble`:** Does a change link `CoreML`, `FluidAudio`, or an HTTP stack into `Cobblesmith.app`? Keep third-party models in `cobble-ml` over Mach XPC.
