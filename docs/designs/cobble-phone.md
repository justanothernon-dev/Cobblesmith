# Native Call History and Voicemail Domain (`CobblePhone`)

- **Author:** justanothernon-dev
- **Status:** Superseded by docs/architecture.md and ADR 0018 / PR #62 (retired hand-rolled phone parser and unused contract layers).
- **Date:** 2026-12-07

--------------------------------------------------------------------------------

## Overview

Cobblesmith (`cobble`) is an agent-first, Swift-first macOS integration layer for Apple applications and local media operating on macOS 27.0 and later with System Integrity Protection (SIP) enabled. Existing platform terms follow [GLOSSARY.md](../../GLOSSARY.md) and architecture rules follow [CODING_STANDARDS.md](../../CODING_STANDARDS.md). Today, `cobble` serves seven native Apple domains (`messages`, `mail`, `calendar`, `contacts`, `reminders`, `photos`, and `memos`/`transcribe`) through **`Cobblesmith.app`**, the on-demand **Permission Host** ([ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)), while Apple Notes is served by an external `apple-notes` plugin until native [cobble-notes.md](./cobble-notes.md) replaces it. Call History and synced Voicemails have no `cobble` domain yet.

This design adds **`CobblePhone`**, a read-only Swift library target linking no machine learning frameworks or new external SwiftPM packages (`dependencies: ["SmithCore", "SmithSQLite", "SmithIdentity"]`). It exposes two independently scopeable CLI commands:

- `cobble calls` (`list`, `get`) over `$HOME/Library/Application Support/CallHistoryDB/CallHistory.storedata`
- `cobble voicemail` (`list`, `search`, `get`, `transcript`, and in Slice 4 `export` plus hidden internal `stage` for `cobble transcribe --voicemail <id>`) over `$HOME/Library/Group Containers/group.com.apple.FaceTime/com.apple.facetimemessagestored/Data Store/FaceTimeMessageStore-local.sqlitedb` and its sibling `Assets/` tree

Implementation ships across four sequential slices so Call History and pure-read Voicemail start immediately on `main` without blocking on external PRs:

- **CobblePhone Slice 1:** Shared helper extraction (`SmithSQLiteWALStore` in `SmithSQLite`, `SmithTimeParser` in `SmithCore`, `HandleKeys` and `ContactQueryMatcher` in `SmithIdentity`, and `SmithPropertyArchive` in `SmithCore`) plus the `CobblePhone` target scaffold.
- **CobblePhone Slice 2:** `calls` `DomainDescriptor`, `cobble calls list|get`, schemas, and initial `skills/phone/SKILL.md`.
- **CobblePhone Slice 3:** `SmithContentFence` extracted from Mail, `voicemail` `DomainDescriptor`, `cobble voicemail list|search|get|transcript`, schemas, and expanded `skills/phone/SKILL.md`.
- **CobblePhone Slice 4 (gated on `cobble-ml` PR #44/#45 and the `SmithPathSafety`/`SmithPublishedFile` consolidation PR):** `cobble voicemail export`, `.amr` support in `SmithMLContract`'s `MediaAudioDecoder`, and `cobble transcribe --voicemail <id>` scoped under `voicemail:r` (`allowDirect: false`).

### New and Widened Domain Terminology

Existing platform terms (**Permission Host**, **Scope Token**, **Contact Card**, **Contact Resolution**, **Shipped Skill**, **Write Lane**) are defined in [GLOSSARY.md](../../GLOSSARY.md). CobblePhone Slice 2 and Slice 3 widen two existing terms and add three `## Phone` terms:

- **Handle** *(widened in CobblePhone Slice 2)*: A raw phone number or email address used to address a person in Apple Messages, Apple Mail, Phone, or FaceTime before **Contact Resolution**.
- **Call** *(new in CobblePhone Slice 2)*: A cellular, FaceTime Audio, or FaceTime Video call record in macOS Call History (`ZCALLRECORD`), identified by its `ZUNIQUE_ID` string when present (or a local-only `pk-<n>` fallback excluded from cross-device indexing) and carrying direction (`incoming`, `outgoing`, or `missed`), duration, timestamp, service, and one or more remote **Handles**.
- **Voicemail** *(new in CobblePhone Slice 3)*: A carrier voicemail or FaceTime audio/video message synced to the Mac by `facetimemessagestored` (`ZSTOREDMESSAGE`), identified by its uppercase 36-character `ZRECORDUUID` UUID, carrying sender **Handle**, timestamp, duration, read state, kind (`carrier`, `facetime_audio`, `facetime_video`, or `unknown`), **Voicemail Mailbox**, optional local file in `Assets/`, and optional Apple **Embedded Transcript**.
- **Voicemail Mailbox** *(new in CobblePhone Slice 3)*: The Phone app bucket holding a **Voicemail** (`inbox`, `blocked`, or `deleted`), distinct from an Apple Mail **Mailbox**.
- **Embedded Transcript** *(widened in CobblePhone Slice 3)*: Speech text stored locally by Apple inside a media container or SQLite archive carrying an explicit `source` key (`apple_tsrp` for Voice Memos, `apple_notes` for Apple Notes audio attachments, and `apple_voicemail` for macOS **Voicemails**).

## The Problem

Agents assisting with communications on macOS read **Messages** (`cobble messages`) and **Emails** (`cobble mail`), leaving three telephony gaps:

1. **Missed calls and voicemails are invisible to agents.** macOS syncs carrier calls, FaceTime calls, and voicemails into local SQLite stores (`CallHistory.storedata` and `FaceTimeMessageStore-local.sqlitedb`), yet `cobble` cannot list missed calls, resolve caller **Handles** against **Contact Cards**, read Apple's **Embedded Transcripts**, or transcribe untranscribed voicemails.
2. **Reference open-source readers carry three unsafe defects.** Auditing `mattt/iMCP` (`Phone.swift`, `Voicemail.swift`, `VoicemailStore.swift`, commit `7afac2669d005fa37351c498ec8bdf04e9d1b7c5`, MIT) identified three flaws that `CobblePhone` must avoid:
   - **Defect 1 (Silent stale reads):** Catching SQLite errors and retrying with `immutable=1`, which skips `-wal` and silently hides uncheckpointed recent calls and voicemails.
   - **Defect 2 (Silent filter broadening):** Dropping `WHERE ZMAILBOXTYPE = ?` when `ZMAILBOXTYPE` is missing, causing a `blocked`-only query to return `inbox` rows.
   - **Defect 3 (Unbounded memory reads and unstable IDs):** Loading whole audio files with `Data(contentsOf:)` without size ceilings or path-safety checks, and exposing auto-increment `Z_PK` integers as public IDs.
3. **Folding voicemail into `memos` breaks Scope Token isolation and lacks `.amr` support.** `Sources/cobble/CommandScope.swift:11` maps every `cobble transcribe` invocation onto the `memos` domain (`allowDirect: true`). Placing voicemail reads under `CobbleVoiceMemos` (the post-`cobble-ml` Voice Memos module) or reusing the `memos` descriptor would let a `memos:r` **Scope Token** read private voicemails and let `--direct` bypass host isolation. In addition, `MediaAudioDecoder.supportedExtensions` does not yet include carrier `.amr` files.

## Goals

- **Independent read-only access to Call History and Voicemail:** Agents holding `calls:r` read macOS Call History without accessing voicemails, and agents holding `voicemail:r` read macOS Voicemails without accessing full call logs; neither domain permits `--direct` in-process bypass.
- **WAL-consistent reads without duplicated infrastructure:** Call History, Voicemail, and Apple Mail share one fail-closed WAL snapshot helper in `SmithSQLite`, one time parser in `SmithCore`, one handle-key and Contact-matching helper in `SmithIdentity`, and one cycle-safe property-list archive walker in `SmithCore`.
- **Passive Contact Resolution and bounded untrusted-text handling:** Outputs hydrate caller/sender display names passively without firing Contacts prompts, ambiguous name filters fail closed without returning unrelated **Contact Cards**, voicemail search scans stay within fixed caps with resumable pagination, and `--wrap-untrusted` fences adversarial transcript text.
- **One-step and two-step voicemail transcription on `.amr` and `.m4a`:** Once `cobble-ml` (PR #44/#45) and `SmithPathSafety`/`SmithPublishedFile` land, `CobblePhone` Slice 4 adds bounded byte-copy `cobble voicemail export`, `.amr` decoding in `SmithMLContract`, and `cobble transcribe --voicemail <id>` enforced under `voicemail:r` (no `memos:r` grant required).
- **Schema-validated ADR 0012 outputs and one `skills/phone/` Shipped Skill:** Every command publishes Draft 2020-12 `cobble schema` targets, follows [cli-contract.md](./cli-contract.md) freshness and view rules, keeps `CobblePhone` free of ML framework dependencies, and ships `skills/phone/SKILL.md`.

## Non-Goals

- **No call dialing, call deletion, or voicemail mutations:** Neither `Phone.app` nor `FaceTime.app` ships an `extract.actionsdata` App Intents catalog on macOS 27, and interactive `tel:` dialing requires a separate action scope; both `calls` and `voicemail` expose `capabilityLevels: ["r"]` only.
- **No `immutable=1` SQLite fallback or interactive folder-picker bookmarks:** `CobblePhone` matches Apple Mail ([ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)) by failing closed when `-shm` is absent, relies solely on `Cobblesmith.app`'s Full Disk Access grant, and never opens UI dialogs during reads.
- **No media codec parsing inside the Full Disk Access host:** `cobble voicemail export` and `cobble voicemail stage` are byte-copy operations constrained by an extension allowlist and byte cap; decoding `.amr`/`.m4a`/`.mov` stays inside `SmithMLContract` (`MediaAudioDecoder`) during `cobble transcribe`.
- **No FaceTime Video export or inline base64 audio on stdout:** `facetime_video` rows fail closed on `export` and `stage` (`unsupported_media`, exit `2`).
- **No new external SwiftPM packages, `CoreML`, or `FluidAudio` dependencies in `CobblePhone`.**

## Pre-Slice Live Gates and Evidence Status

Per [CODING_STANDARDS.md](../../CODING_STANDARDS.md), reverse-engineered Apple store rules are verified read-only against live macOS 27 records before locking synthetic fixtures (querying schema and enum distributions only; zero personal data, **Handles**, or transcripts committed).

### Verified vs. Pending macOS 27 Facts

| Item | Status | Date & Method | Result / Required Action |
| --- | --- | --- | --- |
| `CallHistory.storedata` table and column schema | **Verified** | 2026-12-07, schema-only `PRAGMA table_info` + `sqlite_master` on macOS 27 | `ZCALLRECORD` (47 cols), `ZHANDLE` (6 cols), `Z_2REMOTEPARTICIPANTHANDLES` (`Z_2REMOTEPARTICIPANTCALLS`, `Z_4REMOTEPARTICIPANTHANDLES`), `ZCALLDBPROPERTIES` (8 cols), `Z_METADATA` (3 cols); `-shm` and `-wal` present |
| `FaceTimeMessageStore-local.sqlitedb` table and column schema | **Verified** | 2026-12-07, schema-only `PRAGMA table_info` + `sqlite_master` on macOS 27 | `ZSTOREDMESSAGE` (33 cols including `ZRECORDUUID`, `ZMAILBOXTYPE`, `ZMAILBOXTYPEV2`, `ZTRANSCRIPT`, `ZTRANSCRIPTDATA`, `ZTRANSCRIPTTYPE`, `ZDATEMODIFIED`); `-shm` and `-wal` present |
| macOS 27 CoreAudio / `AVURLAsset` `.amr` decoder availability | **Verified** | 2026-12-07, Swift runtime probe on macOS 27 | CoreAudio registers `kAudioFormatAMR`, `kAudioFormatAMR_WB`, `kAudioFormatMPEG4AAC`; `AVURLAsset` includes `.amr`, `.m4a`, `.mov`, `.mp4` |
| `CallHistory` enum values (`ZCALLTYPE`, `ZSERVICE_PROVIDER`, `ZDISCONNECTED_CAUSE`, `ZCALL_CATEGORY`, `ZFILTERED_OUT_REASON`, `ZADDRESS` storage class, `ZCALLDBPROPERTIES` sync marker) | **Verified** | 2026-12-07, Pre-Slice-2 gate (aggregate `SELECT DISTINCT` / `typeof()` only) | Observed `(1, "com.apple.Telephony", 1)` audio, `(16, "com.apple.FaceTime", 1)` FaceTime Audio, `(8, "com.apple.FaceTime", 2)` FaceTime Video; `ZADDRESS` is `TEXT` (UTF-8 BLOB decoding retained defensively); `ZCALLDBPROPERTIES` has timer columns only -> `max(mtime(db), mtime(wal))` |
| `Voicemail` column precedence & media layout (`ZMAILBOXTYPE` vs `ZMAILBOXTYPEV2`, `ZTRANSCRIPT` vs `ZTRANSCRIPTDATA`, `ZTRANSCRIPTTYPE`, `ZRECORDUUID` length, `ZMESSAGETYPE == 2`, `ZDATEDELETED` on `deleted` bucket, `ZDURATION <= 0` prevalence, `Assets/` prefix/case) | **Verified** | 2026-12-07, Pre-Slice-3 gate (aggregate `SELECT DISTINCT` / `length()` / `typeof()` only) | `ZMAILBOXTYPEV2` carries `-1` sentinel (prefer non-negative V2 else `ZMAILBOXTYPE`); `ZTRANSCRIPT` holds all `NSKeyedArchiver` blobs while `ZTRANSCRIPTDATA` is empty/Protobuf; 16-byte BLOB `ZRECORDUUID`; purged tombstones have non-null `ZDATEDELETED`; `Assets/<2-HEX>/<UUID>.<ext>` |

### Pre-Slice-2 Gate Decision Table (Call History)

Run one aggregate-only read on an authorized macOS 27 Mac (Full Disk Access granted, iPhone call sync enabled) and record observed values in `Sources/CobblePhone/Calls/CallsSchemaConstants.swift` before locking Slice 2 fixtures:

- **`ZCALLTYPE` -> `media`:** Map observed FaceTime Video bitmask values to `"video"`, cellular and FaceTime Audio bitmask values to `"audio"`, and any unrecognized bitmask to `"unknown"` (never guessing).
- **`ZFILTERED_OUT_REASON` / `ZBLOCKEDBYEXTENSIONNAME` vs. `missed`:** If blocked/filtered calls have `ZORIGINATED == 0 && ZANSWERED == 0`, keep `direction == "missed"` (matching `Phone.app`) and expose `blockedByExtension` / `junkConfidence` in `--view full` so callers distinguish blocked calls from unanswered calls.
- **`ZADDRESS` storage class:** If any live row has `typeof(ZADDRESS) == 'blob'`, keep dual `TEXT` + UTF-8 `BLOB` decoding; otherwise keep dual decoding defensively and cover both in `CallsFixtureBuilder`.
- **Sync marker check (`ZCALLDBPROPERTIES` / `Z_METADATA`):** Inspect whether any column records an actual iCloud sync timestamp. If none exists (expected), freshness uses `max(mtime(db), mtime(wal))` as defined in `Technical Plan §3`.

### Pre-Slice-3 Gate Decision Table (Voicemail)

Run one aggregate-only read on an authorized macOS 27 Mac before locking Slice 3 fixtures and record observed rules in `Sources/CobblePhone/Voicemail/VoicemailSchemaConstants.swift`:

- **`ZMAILBOXTYPE` vs. `ZMAILBOXTYPEV2`:** If `ZMAILBOXTYPEV2` is non-null on active rows and carries distinct values from `ZMAILBOXTYPE`, use `COALESCE(ZMAILBOXTYPEV2, ZMAILBOXTYPE)` with the verified integer-to-bucket map (`0: inbox`, `1: blocked`, `2: deleted`, updating map if V2 shifts values). If `ZMAILBOXTYPEV2` is uniformly null/identical, read `ZMAILBOXTYPE` directly.
- **`ZTRANSCRIPT` vs. `ZTRANSCRIPTDATA` and `ZTRANSCRIPTTYPE`:** If `ZTRANSCRIPT` holds `NSKeyedArchiver` blobs, decode `ZTRANSCRIPT` first and fall back to `ZTRANSCRIPTDATA` only when `ZTRANSCRIPT IS NULL` and `ZTRANSCRIPTDATA` parses as a valid archive (logging `ZTRANSCRIPTTYPE` only in `--view full`). If macOS 27 moved transcripts exclusively to `ZTRANSCRIPTDATA`, read `ZTRANSCRIPTDATA` first with `ZTRANSCRIPT` fallback.
- **Tombstones, UUIDs, and `Assets/` layout:** Confirm `ZRECORDUUID` is a 16-byte BLOB (`length(ZRECORDUUID) = 16`), confirm `deleted` mailbox rows have `ZDATEDELETED IS NULL` while purged tombstones have `ZDATEDELETED IS NOT NULL`, confirm `ZMESSAGETYPE = 2` marks `facetime_video`, and confirm `Assets/<2-hex-upper>/<UUID-upper>.<ZFILETYPE>` matches the on-disk filename case.
- **Zero-duration rows (`ZDURATION <= 0`):** Only if the gate observes real `ZDURATION <= 0` rows on local `.m4a`/`.mov` assets, record a follow-up note; Slice 3 emits `duration: 0` from SQLite without opening media files inside the Full Disk Access host (see Non-Goals).

## Non-Functional Requirements

All limits, budgets, and thresholds owned by `CobblePhone` are defined once here and referenced across slices:

| Property | Value | Owner |
| --- | --- | --- |
| Default / maximum `--limit` | `25` / `200` (`<= 0` or `> 200` -> `usage_error`, exit `2`) | `CallsService`, `VoicemailService` |
| SQLite concurrent reader permits | `4` permits per store; `busyTimeoutMilliseconds: 250`, `maxBusyRetries: 2` | `SmithSQLiteWALStore` |
| Stale local-store warning threshold | `86,400 s` (`24 h`; silent when fresh, matching [cli-contract.md](./cli-contract.md#L211); wider than Mail's `1 h` because quiet phone lines can go many hours between calls or voicemails) | `SmithSQLiteWALStore` (caller-supplied threshold) |
| Keyed-archive walk depth / cycle cap | `maxDepth = 32`, `visited: Set<Int>` cycle guard | `SmithPropertyArchive` |
| Decoded transcript segment cap | `2,000` segments (`segmentsTruncated: true` + line-1 warning when exceeded) | `VoicemailTranscriptDecoder` |
| Voicemail search scan budgets | `500` SQL metadata rows or `200` `ZTRANSCRIPT` archive decodes per page (`stoppedEarly: true` + resumable `nextCursor`) | `VoicemailService` |
| Search snippet character cap | `300` characters via `SmithTextTruncation` | `VoicemailService` |
| Voicemail export / stage byte cap | `104,857,600` bytes (`100 MiB`), streamed in `65,536`-byte (`64 KiB`) chunks | `VoicemailAssetExporter`, `VoicemailStagingService` |
| Allowed audio export/stage extensions | `["amr", "m4a", "mov"]` (case-insensitive ASCII alphanumerics, `1...8` chars, `kind != .facetimeVideo`) | `VoicemailAssetExporter`, `VoicemailStagingService` |

## Critical User Journeys (CUJs)

### CUJ 1: Agent Lists Missed Calls and Inspects One Call With Passive Contact Resolution

- **Given**: `Cobblesmith.app` holds Full Disk Access and Contacts access, and an agent holds `COBBLE_SCOPE_TOKEN` granting `calls:r` only.
- **When**: The agent runs `cobble calls list --direction missed --since 7d --limit 25` and then `cobble calls get <call-id>`.
- **Then**: `Cobblesmith.app` verifies the peer signature and `calls:r` token, reads `CallHistory.storedata` in one WAL-consistent snapshot, batch-resolves remote **Handles** through the warm `ContactResolver` (including group FaceTime participants from the discovered `Z_%REMOTEPARTICIPANTHANDLES` join), emits summary fields (including `hasVoicemail` when true and `nextCursor` when more rows exist, staying silent on `syncedAt` when fresh), and returns full metadata (`serviceProvider`, `location`, `isoCountryCode`, `originatingDevice`, `junkConfidence`, `blockedByExtension`, `disconnectedCause`) on `get`.

### CUJ 2: Agent Searches Voicemails and Reads Fenced Apple Embedded Transcripts

- **Given**: `Cobblesmith.app` holds Full Disk Access, and an agent holds `COBBLE_SCOPE_TOKEN` granting `voicemail:r`.
- **When**: The agent runs `cobble voicemail list --unread --limit 20`, searches with `cobble voicemail search "appointment" --wrap-untrusted`, resumes with `--cursor <nextCursor>` if `stoppedEarly` is true, and reads one transcript with `cobble voicemail transcript <voicemail-uuid> --wrap-untrusted`.
- **Then**: `CobblePhone` reads `FaceTimeMessageStore-local.sqlitedb` in one WAL-consistent snapshot, filters to `inbox` by default (failing closed with `unsupported_filter` if the mailbox column is missing), stops cleanly at the `500`-row / `200`-decode scan budget with a resumable `nextCursor`, decodes the target `ZTRANSCRIPT` archive with `source: "apple_voicemail"`, and wraps every transcript and snippet inside `<untrusted-voicemail-transcript>...</untrusted-voicemail-transcript>` with `&`, `<`, and `>` escaped.

### CUJ 3: Agent Transcribes or Exports an Untranscribed Carrier Voicemail Under `voicemail:r` (Slice 4)

- **Given**: `cobble-ml` (PR #44/#45) and the `SmithPathSafety`/`SmithPublishedFile` PR are merged, a carrier **Voicemail** has `hasTranscript: false` and local `.amr` or `.m4a` audio on disk, and an agent holds `voicemail:r` only (no `memos:r`).
- **When**: The agent runs `cobble transcribe --voicemail <voicemail-uuid> --engine apple` (or `--engine fluid` when `cobble-ml` is installed), or runs `cobble voicemail export <voicemail-uuid> --out ./voicemails/`.
- **Then**: `CommandScope` routes `cobble transcribe --voicemail` to the `voicemail` domain (`voicemail:r`, refusing `--direct`); `Cobblesmith.app` stages the `O_NOFOLLOW`-verified audio into an `0700` temp directory (`cobble-voicemail-stage-*`), `MediaAudioDecoder` decodes `.amr` or `.m4a` via `AVAssetReader` for either Apple Speech or `cobble-ml`, the temp directory is removed on exit, and `cobble voicemail export` atomically publishes a byte-copy outside all protected roots via `SmithPublishedFile` without overwriting existing files.

### CUJ 4: Refusals, Missing Permissions, and Privacy-Safe Ambiguous Contact Filters

- **Given**: Any of five error conditions holds: (a) caller passes `--direct`, (b) a `calls:r` token invokes `cobble voicemail`, (c) Full Disk Access is `denied`, `restricted`, or `unknown`, (d) `-shm` is missing next to `CallHistory.storedata` or `FaceTimeMessageStore-local.sqlitedb`, or (e) `--contact "Alex"` / `--from "Alex"` matches two **Contact Cards**.
- **When**: The caller runs `cobble calls list` or `cobble voicemail list`.
- **Then**: (a) exits `4` (`direct_not_allowed`); (b) exits `4` (`scope_denied`); (c) exits `4` (`full_disk_access_required`, `missingPermission: "full_disk_access"`) before opening protected directories; (d) exits `5` (`calls_store_not_ready` / `voicemail_store_not_ready`) advising the user to open Phone.app or FaceTime.app; (e) exits `10` (`ambiguous_contact`) with zero `candidates` populated.

## Technical Plan (Architecture)

### 1. Component Boundaries and Data Flow

```text
Caller CLI (cobble calls ... | cobble voicemail ... | cobble transcribe --voicemail ...)
  |-- 1. CommandScope routes calls -> "calls", voicemail & transcribe --voicemail -> "voicemail"
  |-- 2. Refuses --direct (allowDirect == false); verifies calls:r or voicemail:r Scope Token
  v
Unix Socket ($HOME/.local/state/cobble/permission-host.sock, mutual LOCAL_PEERTOKEN)
  v
Cobblesmith.app Permission Host (CommandRoute default .concurrent lane; zero Write Lanes)
  |-- Warm Shared Service: ContactResolver (SmithIdentity, passive read-only)
  |
  |-- Shared Foundation Modules (extracted in Slices 1 & 3)
  |     |-- SmithSQLite: SmithSQLiteWALStore (FDA != granted gate, -shm inode, 4 permits, freshness)
  |     |-- SmithCore:   SmithTimeParser, SmithPropertyArchive, SmithContentFence
  |     +-- SmithIdentity: HandleKeys, ContactQueryMatcher
  |
  |-- CobblePhone (zero ML frameworks, zero new external SwiftPM packages)
  |     |-- Calls:     CallsSchemaResolver -> CallsSQLiteReader -> CallsService
  |     |-- Voicemail: VoicemailSchemaResolver -> VoicemailSQLiteReader -> VoicemailService
  |     |              -> VoicemailTranscriptDecoder (over SmithPropertyArchive)
  |     +-- Slice 4:   VoicemailAssetExporter (SmithPublishedFile) + VoicemailStagingService
  |
  +-- Slice 4 Transcribe Handoff (caller-side decoding for both --engine fluid and --engine apple)
        +-- streaming lease cobble voicemail stage -- <uuid> -> MLBridge/cobble-ml or caller AppleSpeech -> MediaAudioDecoder (.amr/.m4a/.mov)
```

### 2. Shared Helper Extractions (One Owner per Helper)

Following [CODING_STANDARDS.md](../../CODING_STANDARDS.md) ("One owner per shared helper or rule"), `CobblePhone` extracts existing helpers instead of duplicating them:

- **`SmithSQLiteWALStore` (`Sources/SmithSQLite/SmithSQLiteWALStore.swift`, Slice 1):** Extracts the fail-closed WAL snapshot reader from `Sources/CobbleMail/MailIndex.swift:59-132` and migrates `CobbleMail` onto it.
  - Checks passive Full Disk Access (`environment.inspectSnapshot(executionMode:).permissions.fullDiskAccess == .granted`); any state other than `.granted` (`.denied`, `.restricted`, `.unknown`) throws `full_disk_access_required` (exit `4`) before touching protected directories.
  - Verifies `-shm` exists as a regular file via `lstat`, acquires one of `4` semaphore permits (returning the caller's `*_store_busy` error if exhausted), opens via `SmithSQLiteDatabase.withSnapshot`, confirms `PRAGMA journal_mode == "wal"` and identical pre-/post-open `-shm` `(st_dev, st_ino)`, and fails closed with `*_store_not_ready` if `-shm` is absent or synthesized (zero `immutable=1` fallback, matching [ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)).
  - Computes `walMode` from bytes `18..19` of the 20-byte SQLite header prefix (`Data([2, 2])`) without opening SQLite, and computes `StoreFreshness(mainModifiedAt, walModifiedAt, latestModifiedAt: max(main, wal))` against an injectable `now: @Sendable () -> Date`.
- **`SmithTimeParser` (`Sources/SmithCore/SmithTimeParser.swift`, Slice 1):** Moves `MessagesTimeParser` (`Sources/CobbleMessages/MessagesFormatting.swift:5-60`) into `SmithCore` (updating `CobbleMessages` call sites and preserving `typealias MessagesTimeParser = SmithTimeParser` if needed for source compatibility). Adds an explicit `parseUpperBound(_:now:calendar:)` helper that treats date-only `YYYY-MM-DD` (and `today`/`yesterday`) as the start of the next local calendar day so `--before 2026-12-01` includes all of `2026-12-01` while full ISO-8601 timestamps remain exclusive (`< date`). Keeps `Messages`' existing `--before` call site unchanged via `parse(_:now:calendar:)`. Invalid strings throw `SmithError(code: "usage_error", exitCode: .usageError)`.
- **`HandleKeys` and `ContactQueryMatcher` (`Sources/SmithIdentity/`, Slice 1):** Moves `MessagesHandle.looksLikeHandle` and `MessagesHandle.keys` (`Sources/CobbleMessages/MessagesHandle.swift:3-45`, expanding US/Canadian NANP 10/11-digit variants and preventing non-NANP trailing-digit collisions) into `Sources/SmithIdentity/HandleKeys.swift`, and extracts `Sources/CobbleMail/MailContacts.swift:9-55`'s name-or-handle lookup pattern into `Sources/SmithIdentity/ContactQueryMatcher.swift` supporting `.email`, `.phone`, and `.phoneOrEmail` channels. Both `CobbleMail` and `CobbleMessages` migrate onto these shared owners.
- **`SmithPropertyArchive` (`Sources/SmithCore/SmithPropertyArchive.swift`, Slice 1):** Extracts the `NSKeyedArchiver` XML-key rewrite (`<key>CF$UID</key>` -> `<key>CobbleArchiveUID</key>`) from `Sources/CobbleReminders/Reads/RemindersSQLiteMetadata.swift:240-291`, adding `visited: Set<Int>` cycle detection and `maxDepth = 32` bounds so `CobbleReminders` and `VoicemailTranscriptDecoder` share one hardened walker without instantiating Objective-C classes.
- **`SmithContentFence` (`Sources/SmithCore/SmithContentFence.swift`, Slice 3):** Extracts `MailBody.fenced` (`Sources/CobbleMail/MailLocalFiles.swift:32-38`) into `public enum SmithContentFence { public static func wrap(_ text: String, tag: String) -> String }` (HTML-escaping `&`, `<`, `>` inside `<tag>\n...\n</tag>`), reusing the file directly if `CobbleNotes` Slice 1 already landed it.

### 3. Domain Descriptors, Registration Timing, and `cobble doctor`

Each `DomainDescriptor` registers in the slice that ships its commands (so no unbacked domain appears in `ScopeStore` or `doctor` before its CLI exists):

| Descriptor `id` | Registered In | `writeLane` | `capabilityLevels` | `allowDirect` | `requiresScopedAccounts` | `inspectDiagnostics` key |
| --- | --- | --- | --- | --- | --- | --- |
| `"calls"` | Slice 2 | `nil` | `["r"]` | `false` | `false` | `"calls"` |
| `"voicemail"` | Slice 3 | `nil` | `["r"]` | `false` | `false` | `"voicemail"` |

- **Lane & Scope Enforcement:** `CommandRoute.swift:75` defaults read routes to `.concurrent`. `CommandScope.descriptor` (`Sources/cobble/CommandScope.swift:8-12`) maps `calls` and `voicemail` by top-level command name, refusing `--direct` (`direct_not_allowed`, exit `4`) and enforcing `calls:r` vs. `voicemail:r`. In Slice 4, `CommandScope.descriptor` also checks whether `arguments` for `transcribe` contains `--voicemail` (or `--voicemail=...`) and maps that invocation to `"voicemail"` (enforcing `voicemail:r` and `allowDirect: false`).
- **Passive `cobble doctor` diagnostics:** Neither descriptor registers a new `DomainPermissionProbe` key (reusing base `fullDiskAccess` like `CobbleMailDomain`). Each emits a passive `DomainDoctorDiagnostic` payload (ISO-8601 dates, using `SmithPaths.homeDirectoryURL()`):
  - `calls`: `{ fullDiskAccess, storePresent, walMode, shmPresent, walBytes, storeUpdatedAt, stale, schemaSupported, newestCallAt }` (`newestCallAt` queried via `SELECT MAX(ZDATE) FROM ZCALLRECORD` and schema probed only when `fullDiskAccess == "granted"` and `-shm` is present).
  - `voicemail`: `{ fullDiskAccess, storePresent, assetsPresent, walMode, shmPresent, walBytes, storeUpdatedAt, stale, schemaSupported, newestVoicemailAt }` (`newestVoicemailAt` queried via `SELECT MAX(ZDATECREATED) FROM ZSTOREDMESSAGE WHERE ZDATEDELETED IS NULL` under the same guard).
- **Line-1 Freshness Contract ([cli-contract.md](./cli-contract.md#L211)):** When `now() - latestModifiedAt <= 86_400 s` (or timestamps are unavailable), line-1 `PhoneOutcomeExtras` omits `syncedAt`. When `now() - latestModifiedAt > 86_400 s`, line 1 emits `"syncedAt": "<ISO8601>"` (explicitly defined as the local database/WAL modification timestamp, not proof of iCloud sync) and appends `"Local <domain> store last modified at <ISO8601> (>24h ago); macOS updates this database asynchronously."` to `SmithOutcome.warnings` with exit `0`.

### 4. Swift API Signatures and Module Contracts

```swift
// Sources/CobblePhone/PhoneModels.swift (Slice 1)
public struct PhoneOutcomeExtras: SmithDomainOutcomeExtras, Codable, Sendable, Equatable {
    public let syncedAt: Date?          // Emitted only when local store mtime > 24h old
    public let stoppedEarly: Bool?      // Omitted when false; true when voicemail search hits scan budget
}

public struct PhoneCursor: Sendable, Equatable {
    public let rawTimestamp: Double     // Core Data seconds since 2001-01-01T00:00:00Z
    public let rowPK: Int64
    public func encode() -> String      // base64url JSON {"v":1,"ts":...,"pk":...}
    public static func decode(_ raw: String) throws -> PhoneCursor // throws usage_error (exit 2)
}

public struct PhoneParticipant: Codable, Sendable, Equatable {
    public let handle: String
    public let normalizedHandle: String? // Full view only
    public let displayName: String?
}

// Sources/CobblePhone/Calls/CallsService.swift (Slice 2)
public struct CallsListFilter: Sendable, Equatable {
    public let direction: CallDirection?      // incoming | outgoing | missed
    public let service: CallServiceKind?      // telephony | facetime | other
    public let media: CallMediaKind?          // audio | video
    public let contact: String?               // Contact Card name or Handle
    public let since: Date?
    public let before: Date?
    public let unreadOnly: Bool               // Filters ZREAD == 0
    public let limit: Int                     // 1...200, default 25
    public let cursor: PhoneCursor?
    public let view: OutputView
}

public struct CallsService: Sendable {
    public init(
        storeURL: URL = CallsStorePaths.defaultDatabaseURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    )
    public func list(_ filter: CallsListFilter) throws -> SmithPage<PhoneOutcomeExtras, CallRecordItem>
    public func get(id: String, view: OutputView = .full) throws -> SmithPage<PhoneOutcomeExtras, CallRecordItem>
}

// Sources/CobblePhone/Voicemail/VoicemailService.swift (Slice 3)
public struct VoicemailListFilter: Sendable, Equatable {
    public let from: String?
    public let since: Date?
    public let before: Date?
    public let kind: VoicemailKind?           // carrier | facetime_audio | facetime_video
    public let mailbox: VoicemailMailboxFilter // inbox (default) | blocked | deleted | all
    public let unreadOnly: Bool               // Filters ZISREAD == 0
    public let limit: Int                     // 1...200, default 25
    public let cursor: PhoneCursor?
    public let view: OutputView
}

public struct VoicemailService: Sendable {
    public init(
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    )
    public func list(_ filter: VoicemailListFilter) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem>
    public func search(
        query: String, filter: VoicemailListFilter, wrapUntrusted: Bool
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem>
    public func get(
        id: String, view: OutputView = .full, wrapUntrusted: Bool
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem>
    public func transcript(
        id: String, view: OutputView = .full, wrapUntrusted: Bool
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailTranscriptItem>
}

// Sources/CobblePhone/Voicemail/VoicemailAssetExporter.swift & VoicemailStagingService.swift (Slice 4)
public struct VoicemailAssetExporter: Sendable {
    public func export(id: String, to destination: URL) throws -> VoicemailExportReceipt
}
public struct VoicemailStagingService: Sendable {
    public static let directoryPrefix = "cobble-voicemail-stage-"
    public func stage(id: String, temporaryRoot: URL = FileManager.default.temporaryDirectory) throws -> StagedVoicemail
}
```

*Core Data timestamp conversion:* Both `ZCALLRECORD.ZDATE` and `ZSTOREDMESSAGE.ZDATECREATED` / `ZDATEMODIFIED` store `Double` seconds since Apple's Core Data epoch (`2001-01-01T00:00:00Z`), decoded via `Date(timeIntervalSinceReferenceDate:)`. Store paths always resolve relative to `SmithPaths.homeDirectoryURL()` so tests redirecting `HOME` never touch live user databases.

### 5. Call History Reader (`CallsService`, Slice 2)

- **Dynamic schema discovery (`CallsSchemaResolver`):** Reads `pragma_table_info('ZCALLRECORD')`, `pragma_table_info('ZHANDLE')`, and discovers the remote-participant join table matching `Z_%REMOTEPARTICIPANTHANDLES` (and its `*CALLS` / `*HANDLES` foreign-key columns via `pragma_table_info`). Required columns: `Z_PK`, `ZUNIQUE_ID`, `ZDATE`, `ZDURATION`, `ZORIGINATED`, `ZANSWERED`, `ZADDRESS`, `ZSERVICE_PROVIDER`. Missing any required column throws `calls_schema_unsupported` (exit `5`, `retrySafe: false`). Missing an optional column degrades that field to `nil` (or throws `unsupported_filter`, exit `2`, when explicitly filtered via `--unread` or `--media`).
- **Canonical Call ID and single-record lookup:** Uses trimmed `ZUNIQUE_ID` (uppercased if valid UUID) or local-only `"pk-\(zpk)"` when `ZUNIQUE_ID` is null/empty (documented as local-only and excluded from future indexing). `cobble calls get <id>` queries `WHERE ZUNIQUE_ID = ?` first (using any existing index), falling back to `WHERE UPPER(ZUNIQUE_ID) = ?` only on miss (or `WHERE Z_PK = ?` for `"pk-<n>"`), loading only the target row and its joined participants.
- **Exact handle-key matching and Contact Resolution:** `--contact <value>` delegates to `ContactQueryMatcher` (`SmithIdentity`):
  - If `<value>` looks like a **Handle** (`HandleKeys.looksLikeHandle`), expands via `HandleKeys.keys` (handling `+14155550101`, `14155550101`, and `4155550101`) and matches by exact `IN (...)` equality against normalized `ZADDRESS` / `ZHANDLE.ZNORMALIZEDVALUE` / `ZHANDLE.ZVALUE` (stripping formatting characters in SQL only on raw columns so carrier formats match reliably).
  - Otherwise resolves via `ContactResolver.resolveByName`: one matching **Contact Card** expands all its phone and email **Handles** through `HandleKeys.keys` (plus `ZNAME LIKE` escaped); multiple matching **Contact Cards** exit `10` (`ambiguous_contact`, zero `candidates`, matching `MailContacts`); zero matches or Contacts denied falls back to escaped `ZNAME LIKE` / `ZADDRESS LIKE` without failing.
  - Output pages batch-hydrate all distinct **Handles** once via `contactResolver.resolveHandles`, falling back to `ZNAME` only on single-participant calls when Contacts yields no match.
- **Ordering and paging:** Orders by `COALESCE(ZDATE, 0.0) DESC, Z_PK DESC` with `PhoneCursor` keyset paging (`WHERE (COALESCE(ZDATE, 0.0) < ? OR (COALESCE(ZDATE, 0.0) = ? AND Z_PK < ?))`) so undated rows are never lost across page boundaries.

### 6. Voicemail Reader, Transcript Decoder, and Search (`VoicemailService`, Slice 3)

- **Dynamic schema discovery and Defect 2 avoidance (`VoicemailSchemaResolver`):** Required columns on `ZSTOREDMESSAGE`: `Z_PK`, `ZRECORDUUID`, `ZFROM`, `ZDATECREATED`, `ZDATEDELETED`, `ZDURATION`, `ZISREAD`, `ZFILETYPE`, `ZTRANSCRIPT` (or `ZTRANSCRIPTDATA` per Pre-Slice-3 gate). Always filters `ZDATEDELETED IS NULL` to exclude purged CloudKit tombstones while allowing `--mailbox deleted` (`ZMAILBOXTYPE = 2`) to read the Deleted Messages bucket. Missing optional columns (`ZDATEMODIFIED`, `ZCALLUUID`, `ZRECIPIENT`, `ZTRANSCRIPTIONSTATUS`, `ZTRANSCRIPTTYPE`) degrade to `nil`. Whenever `--mailbox` is not `all`, the mailbox column must exist or the query exits `2` (`unsupported_filter`). Whenever `--type` is supplied, `ZPROVIDER` and `ZMESSAGETYPE` must exist or exit `2` (`unsupported_filter`).
- **Canonical UUIDs and malformed-row warning:** Decodes 16-byte `ZRECORDUUID` BLOBs into uppercase 36-character UUIDs. Rows with malformed `ZRECORDUUID` (`!= 16` bytes) are skipped on `list`/`search` with line-1 warning `"Skipped <n> voicemail row(s) with malformed ZRECORDUUID."`. Single-ID commands parse the UUID argument into 16 raw bytes (malformed input -> `invalid_voicemail_id`, exit `2`) and query `WHERE ZRECORDUUID = ? AND ZDATEDELETED IS NULL`.
- **Single transcript-decoding contract:**
  - `cobble voicemail list` never decodes `ZTRANSCRIPT` blobs (returns metadata + `hasTranscript` in both `summary` and `full` views).
  - `cobble voicemail transcript <id>` (default `--view full`) decodes `ZTRANSCRIPT` via `SmithPropertyArchive` (carrier dictionary `{ transcriptionString, segments, confidence }` or FaceTime segment array), capping at `2,000` segments (`segmentsTruncated: true` + warning `"Transcript truncated at 2,000 segments."`), emitting `source: "apple_voicemail"`. A missing blob exits `3` (`transcript_unavailable`, with hint pointing to `cobble transcribe --voicemail <id>`); a corrupt/cyclic/deep archive exits `5` (`transcript_decode_failed`, `retrySafe: false`).
  - `cobble voicemail get <id>` (default `--view full`) returns full voicemail metadata and, when `view == .full` and a transcript blob exists, decodes it inline (fenced under `--wrap-untrusted`); if the blob fails to decode during `get`, `get` omits `transcript`, adds warning `"Voicemail transcript could not be decoded for <uuid>."`, and exits `0` so metadata remains accessible.
- **Bounded resumable search (`cobble voicemail search <query>`):** Applies SQL filters (`--from` via `HandleKeys`/`ContactQueryMatcher`, `--since`, `--before`, `--type`, `--mailbox`, `--unread`) and optional `--cursor` (`PhoneCursor` on `ZDATECREATED, Z_PK`) newest-first. Scans up to `500` metadata rows and decodes up to `200` `ZTRANSCRIPT` blobs per call; corrupt blobs encountered during search are skipped with warning `"Skipped <n> voicemail transcript(s) that could not be decoded."`. Matches `<query>` case-insensitively against resolved **Contact Card** display name, `ZFROM`, and decoded transcript text (clipping `transcriptSnippet` to `300` chars via `SmithTextTruncation`, fenced when `--wrap-untrusted` is set). When a scan cap stops before exhausting the table, emits `stoppedEarly: true`, a line-1 warning, and `nextCursor` at the last scanned `(ZDATECREATED, Z_PK)` so callers can resume (a resumed page may return `results: []` with a `nextCursor` if no rows in that scan window matched).

### 7. Voicemail Export and One-Step Transcription (`Slice 4`)

- **Pre-Slice-4 prerequisites (both must be merged on `main`; Slice 4 step 0 verifies every symbol before edits):**
  1. `cobble-ml` PR #44 and PR #45 (splitting the ML runtime and adding `SmithMLContract`): provides `Sources/SmithMLContract/MediaAudioDecoder.swift`, `Sources/cobble/TranscribeCommand.swift` (`MLBridge.verified()`, `AppleSpeechTranscriptionEngine`, `callerHandoff` staging pattern), and `Tests/CobbleMLBoundaryTests/BinaryFrameworkLinkageTests.swift`.
  2. Standalone `SmithPathSafety` / `SmithPublishedFile` consolidation PR: provides `SmithPathSafety.validateDestination(_:protectedRoots:)` and `SmithPublishedFile.publish(from:to:)` in `Sources/SmithCore/`.
- **Pure byte-copy asset resolution (`VoicemailAssetPath`):** Rejects `kind == .facetimeVideo` and extensions outside `["amr", "m4a", "mov"]` with `unsupported_media` (exit `2`). Rejects `ZFILETYPE` containing non-alphanumeric characters or length outside `1...8` with `unsafe_voicemail_asset` (exit `5`). Traverses `Data Store` -> `Assets` -> `<prefix2>` -> `<UUID>.<ZFILETYPE>` with `openat(..., O_RDONLY | O_NOFOLLOW | O_CLOEXEC)` (symlinks -> `unsafe_voicemail_asset`, exit `5`; `ENOENT` or `st_size == 0` -> `icloud_only`, exit `3`; `st_size > 104_857_600` -> `voicemail_asset_too_large`, exit `4`). Performs zero audio parsing inside `Cobblesmith.app`.
- **`cobble voicemail export <id> --out <path>` (`VoicemailAssetExporter`):** Resolves `--out` via `WarmHostInvocation.resolvePath(out, host: host)`. If `--out` names an existing directory, appends `<UUID>.<ext.lowercased()>`. Validates destination via `SmithPathSafety` (after Slice 4 adds `Library/Application Support/CallHistoryDB` and `Library/Application Support/CallHistoryTransactions` to the shared protected roots list — protecting them across Mail, Photos, Notes, and Phone exports). Refuses existing target files (`overwrite_refused`, exit `2`). When the parent directory does not yet exist, creates it only after `SmithPathSafety` approves the full path (matching `VoiceMemosService.swift:80`), then streams `64 KiB` chunks into `SmithPublishedFile` for atomic rename publication.
- **`cobble transcribe --voicemail <id>` (`VoicemailStagingService` + `TranscribeCommand` + `CommandScope`):**
  - `CommandScope.descriptor` routes `cobble transcribe --voicemail <id>` to `"voicemail"` (`voicemail:r`, `allowDirect: false`; rejects `--memo` + `--voicemail` together or `--voicemail` + positional files with `usage_error`, exit `2`).
  - Under `--engine fluid`, `Transcribe.route.callerHandoff` invokes hidden `cobble voicemail stage -- <id>` inside `Cobblesmith.app` (verified under `voicemail:r`), which streams the asset into an `0700` temp directory (`cobble-voicemail-stage-<uuid>`) and hands the staged path to `MLBridge.verified()` -> `cobble-ml` (removing `tempDir` in `defer` and `SmithSignalCleanup`).
  - Under `--engine apple`, `Cobblesmith.app` stages the audio bytes via `cobble voicemail stage` (zero media codec parsing inside the Full Disk Access host) and the unprivileged caller `cobble` process runs `AppleSpeechTranscriptionEngine` on the staged file (no `cobble-ml` install required), removing `tempDir` in `defer` and `SmithSignalCleanup`.
  - Adds `"amr"` to `MediaAudioDecoder.supportedExtensions` (`Sources/SmithMLContract/MediaAudioDecoder.swift:31`) and covers both `.amr` and `.m4a` in end-to-end tests.

### 8. CLI Surface, JSON Examples, and Error Contract

Every command emits single-document JSON via `SmithRenderer` ([cli-contract.md](./cli-contract.md#L206-L231), [ADR 0012](../adr/0012-slim-single-json-output-contract.md)). Booleans follow [CODING_STANDARDS.md](../../CODING_STANDARDS.md): omit-when-false flags (`unread`, `hasVoicemail`, `segmentsTruncated`, `stoppedEarly`) use `Bool?` (`nil` when false), while meaningful state booleans (`hasTranscript`, `hasAudio`) are non-optional `Bool` so `false` is explicit.

#### Commands (`calls:r` and `voicemail:r`, all `allowDirect: false`)

| Command | Flags | Default View | Summary Fields (`results[]`) | Additional Full Fields (`--view full`) |
| --- | --- | --- | --- | --- |
| `cobble calls list` | `--direction incoming\|outgoing\|missed`, `--service telephony\|facetime\|other`, `--media audio\|video`, `--contact <name\|handle>`, `--since <time>`, `--before <time>`, `--unread`, `--limit <1..200>`, `--cursor <token>`, `--view summary\|full` | `summary` | `id`, `date`, `duration`, `direction`, `service`, `media`, `participants` (`[{ handle, displayName }]`), `unread` *(omit if false)*, `hasVoicemail` *(omit if false)* | `serviceProvider`, `participants[].normalizedHandle`, `isoCountryCode`, `location`, `originatingDevice`, `junkConfidence`, `blockedByExtension`, `disconnectedCause`, `callTypeRaw` |
| `cobble calls get <id>` | `--view summary\|full` | `full` | Same as `calls list` | Same as `calls list` |
| `cobble voicemail list` | `--from <name\|handle>`, `--since <time>`, `--before <time>`, `--type carrier\|facetime-audio\|facetime-video`, `--mailbox inbox\|blocked\|deleted\|all` (default `inbox`), `--unread`, `--limit <1..200>`, `--cursor <token>`, `--view summary\|full` | `summary` | `id`, `date`, `modifiedAt`, `duration`, `sender` (`{ handle, displayName }`), `kind`, `mailbox`, `unread` *(omit if false)*, `hasTranscript`, `hasAudio` | `sender.normalizedHandle`, `fileType`, `mimeType`, `callId`, `recipient`, `transcriptionStatus`, `transcriptType` |
| `cobble voicemail search <query>` | Same filter/window/cursor flags as `voicemail list` + `--wrap-untrusted`, `--view summary\|full` | `summary` | Same as `voicemail list` + `transcriptSnippet` *(clipped to 300 chars; fenced if `--wrap-untrusted`)* | Same as `voicemail list` + `transcriptSnippet` |
| `cobble voicemail get <id>` | `--wrap-untrusted`, `--view summary\|full` | `full` | Same as `voicemail list` | Same as `voicemail list` + inline `transcript` (`{ source, text, confidence, segments, segmentsTruncated }`) |
| `cobble voicemail transcript <id>` | `--wrap-untrusted`, `--view summary\|full` | `full` | `id`, `source` (`"apple_voicemail"`), `text`, `characters`, `confidence` | `segments` (`[{ text, confidence }]`), `segmentsTruncated` *(omit if false)* |
| `cobble voicemail export <id>` *(Slice 4)* | `--out <path>` *(required)* | `summary` | `id`, `saved`, `bytes`, `mimeType`, `fileType` | Same as summary |
| `cobble transcribe --voicemail <id>` *(Slice 4)* | Existing `cobble transcribe` options (`--engine`, `--view`, `--out`, `--format`, `--offline`, etc.) | `summary` | Standard `transcribe` item carrying `voicemailId` | Standard `transcribe` full item |

*Flag note:* `--unread` selects rows where `ZCALLRECORD.ZREAD == 0` (calls) or `ZSTOREDMESSAGE.ZISREAD == 0` (voicemail). `--type` CLI values (`carrier`, `facetime-audio`, `facetime-video`) map 1-to-1 onto JSON `kind` values (`"carrier"`, `"facetime_audio"`, `"facetime_video"`).

#### Example JSON Outputs (`SmithRenderer` Single-Document Format)

`cobble calls list --direction missed --limit 1` (fresh store — `syncedAt` omitted):

```json
{"nextCursor":"eyJ2IjoxLCJ0cyI6ODE4MjY1NjAwLjAsInBrIjo0Mn0","results":[
{"date":"2026-12-06T16:00:00Z","direction":"missed","duration":0,"hasVoicemail":true,"id":"A1B2C3D4-E5F6-4789-ABCD-0123456789AB","media":"audio","participants":[{"displayName":"Sample Caller","handle":"+14155550101"}],"service":"telephony","unread":true}
]}
```

`cobble voicemail transcript A1B2C3D4-E5F6-4789-ABCD-0123456789AB --wrap-untrusted` (stale store >24h — line 1 emits `syncedAt` and `warnings`):

```json
{"syncedAt":"2026-12-04T10:00:00Z","warnings":["Local voicemail store last modified at 2026-12-04T10:00:00Z (>24h ago); macOS updates this database asynchronously."],"results":[
{"characters":69,"confidence":0.94,"id":"A1B2C3D4-E5F6-4789-ABCD-0123456789AB","segments":[{"confidence":0.94,"text":"<untrusted-voicemail-transcript>\nCall back &amp; confirm.\n</untrusted-voicemail-transcript>"}],"source":"apple_voicemail","text":"<untrusted-voicemail-transcript>\nCall back &amp; confirm.\n</untrusted-voicemail-transcript>"}
]}
```

#### Exit Codes and Error Table

Exit codes follow `Sources/SmithCore/SmithExitCode.swift`: `2` = usage/invalid argument, `3` = target not found, `4` = permission/scope/guard blocked, `5` = runtime or storage failure, `10` = ambiguous target.

| `code` | Exit Code | `retrySafe` | Trigger |
| --- | :---: | :---: | --- |
| `usage_error` | `2` | `false` | Invalid `--limit`, invalid `--since`/`--before`, malformed/wrong-version `--cursor`, or conflicting `--memo`/`--voicemail`/files |
| `unsupported_filter` | `2` | `false` | Requested filter (`--mailbox`, `--type`, `--media`, `--unread`) lacks its backing SQLite column |
| `invalid_voicemail_id` | `2` | `false` | Malformed UUID passed to `voicemail get\|transcript\|export\|stage` or `transcribe --voicemail` |
| `unsupported_media` | `2` | `false` | `facetime_video` row or `ZFILETYPE` outside `["amr", "m4a", "mov"]` on `export`/`stage` |
| `overwrite_refused` | `2` | `false` | `--out` destination file already exists on `voicemail export` |
| `call_not_found` / `voicemail_not_found` | `3` | `false` | Canonical ID absent (or purged `ZDATEDELETED IS NOT NULL`) |
| `transcript_unavailable` | `3` | `false` | **Voicemail** has no transcript blob (hint points to `cobble transcribe --voicemail <id>` when `hasAudio == true`) |
| `icloud_only` | `3` | `false` | Local voicemail audio file missing or zero-byte in `Assets/` |
| `direct_not_allowed` | `4` | `false` | Caller passed `--direct` on `calls`, `voicemail`, or `transcribe --voicemail` |
| `scope_denied` | `4` | `false` | Missing `calls:r` or `voicemail:r` on `COBBLE_SCOPE_TOKEN` |
| `full_disk_access_required` | `4` | `false` | Passive Full Disk Access state is not `.granted` (`.denied`, `.restricted`, `.unknown`) or `EACCES`/`EPERM` |
| `protected_output_path` | `4` | `false` | `--out` targets a protected root (including `CallHistoryDB`, `CallHistoryTransactions`, `Group Containers`) or crosses a symlink |
| `voicemail_asset_too_large` | `4` | `false` | Audio asset exceeds `100 MiB` guard ceiling |
| `calls_store_not_ready` / `voicemail_store_not_ready` | `5` | `true` | Store absent or `-shm` absent/synthesized (remediation: `"Open Phone.app or FaceTime.app and retry."`) |
| `calls_store_busy` / `voicemail_store_busy` | `5` | `true` | SQLite busy after bounded retries or 4-reader semaphore exhausted |
| `calls_schema_unsupported` / `voicemail_schema_unsupported` | `5` | `false` | Required Core Data columns absent on a changed macOS schema (remediation: `"Update cobble to a release supporting this macOS schema."`) |
| `transcript_decode_failed` | `5` | `false` | Corrupt, cyclic, or depth-exceeding (`> 32`) `ZTRANSCRIPT` archive on `voicemail transcript` |
| `unsafe_voicemail_asset` | `5` | `false` | Malformed `ZFILETYPE` path characters or symlink encountered inside `Data Store/Assets` |
| `ambiguous_contact` | `10` | `false` | `--contact` / `--from` name matched multiple **Contact Cards** (zero `candidates` emitted) |

### 9. Security, Privacy, and Threat Model

- **Split `calls:r` vs. `voicemail:r` domains:** A `calls:r` **Scope Token** cannot read voicemail transcripts or audio, and a `voicemail:r` **Scope Token** cannot read call logs or Voice Memos (`memos:r`).
- **Contact exposure under Phone scopes (`MailContacts` precedent):** When Contacts access is granted to `Cobblesmith.app`, callers holding `calls:r` or `voicemail:r` receive **Contact Card** `displayName` values for Handles that appear in returned rows. On `--contact`/`--from` name queries, `ambiguous_contact` withholds candidate IDs, names, and **Handles** (a caller can still infer whether a queried name matches 0, 1, or multiple **Contact Cards**). Folding `calls search` into `calls list` eliminates multi-card name probing.
- **Opt-in prompt-injection fencing and untrusted metadata:** External callers can inject prompt instructions into voicemail audio (transcribed verbatim into `ZTRANSCRIPT`) and carrier caller-ID metadata (`ZNAME`, `location`, `blockedByExtension`). `skills/phone/SKILL.md` instructs agents to **always** pass `--wrap-untrusted` when reading any voicemail transcript or search snippet (regardless of whether the caller ID matches a known Contact, because carrier caller ID is spoofable) and to treat `ZNAME`, `location`, and `blockedByExtension` as untrusted caller-supplied data.
- **Confused-deputy file write mitigation on `voicemail export` (Slice 4):** Because `voicemail export` runs under `voicemail:r` inside the Full Disk Access **Permission Host**, a caller supplies `--out`. Mitigations: (1) `O_NOFOLLOW` traversal inside `Data Store/Assets` with extension allowlist and `100 MiB` cap, (2) `SmithPathSafety` blocking protected system, Cobblesmith, and Apple container roots (including `CallHistoryDB` and `CallHistoryTransactions`) and symlink traversals, (3) refusal to overwrite existing files (`overwrite_refused`), and (4) `0600` temp file creation + atomic rename via `SmithPublishedFile`.
- **Public repository hygiene:** Zero real phone numbers, email **Handles**, personal names, or local home paths enter source files, test fixtures, or `skills/phone/SKILL.md`. All fixtures use RFC 2606 / NANP 555-01xx synthetic data.

## Alternatives Considered

### 1. Place Voicemail in `CobbleVoiceMemos` Under the `memos` Domain

Placing voicemail reads alongside Voice Memos inside `CobbleVoiceMemos` and reusing the `memos` descriptor would inherit `allowDirect: true` and `CommandScope.swift`'s `transcribe -> memos` mapping, letting a `memos:r` **Scope Token** read private voicemails and letting `--direct` bypass the **Permission Host**. Keeping `calls` and `voicemail` in `CobblePhone` with separate `allowDirect: false` descriptors enforces least privilege and reuses shared SQLite and Contact helpers cleanly.

### 2. Merge `calls` and `voicemail` Under One `phone` Descriptor

A single `phone` descriptor forces granting call logs and voicemail audio/transcripts together. Registering two descriptors (`calls` and `voicemail`) inside one `CobblePhone` Swift target achieves least-privilege scoping with zero duplicated code and fits `CommandScope.swift`'s top-level command lookup.

### 3. Keep a Guarded `immutable=1` SQLite Fallback Instead of Failing Closed

Allowing `immutable=1` when `-shm` is absent would require extending `SmithSQLiteDatabase.withSnapshot` with `SQLITE_OPEN_URI` and percent-encoded URIs, adding a second diverging WAL policy beside Apple Mail ([ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)) with no live evidence that `-shm` ever vanishes for `CallHistory.storedata` or `FaceTimeMessageStore-local.sqlitedb`. Extracting one fail-closed `SmithSQLiteWALStore` helper matches Mail and keeps one shared owner.

### 4. Return the Union of Matching Contact Cards on Ambiguous Names

Returning calls for every **Contact Card** matching `"Alex"` would diverge from Apple Mail's `MailContacts` refusal and silently mix records from unrelated people. Failing closed with `ambiguous_contact` (exit `10`, zero `candidates`) keeps cross-domain behavior consistent and forces callers to pass an exact **Handle**.

### 5. Ship Two Separate Shipped Skills (`skills/calls/` and `skills/voicemail/`)

Call history triage and voicemail reading/transcription form one workflow backed by one module and permission model, matching how `skills/transcribe/SKILL.md` covers both `cobble memos` and `cobble transcribe`. One `skills/phone/SKILL.md` avoids skill fragmentation.

## Risks & Mitigations

- **macOS 27 schema shifts (`ZMAILBOXTYPEV2`, `ZTRANSCRIPTDATA`, Core Data join numbering):** Mitigated by dynamic `sqlite_master` + `pragma_table_info` discovery, fail-closed `*_schema_unsupported` (`retrySafe: false`) and `unsupported_filter` errors, and the Pre-Slice-2 and Pre-Slice-3 live gates.
- **Asynchronous iCloud sync lag causing missing recent calls or voicemails:** Surfaced by line-1 `syncedAt` + warning when local store mtime exceeds `24 h` (plus `cobble doctor` diagnostics) and documented in `skills/phone/SKILL.md`.
- **Contact `displayName` disclosure to `calls:r` / `voicemail:r` callers:** Documented explicitly in the Threat Model and `skills/phone/SKILL.md`; ambiguous name queries withhold candidate IDs, names, and **Handles**, and dropping `calls search` prevents multi-card probing.
- **Malformed `ZTRANSCRIPT` archives or oversized media files:** Mitigated by `SmithPropertyArchive`'s `visited: Set<Int>` cycle guard and `maxDepth = 32`, `2,000`-segment cap, `500`-row / `200`-decode search budgets, `O_NOFOLLOW` asset traversal, and `100 MiB` streaming cap.
- **Slice 4 prerequisite slip (`cobble-ml` PR #44/#45 or `SmithPathSafety` PR):** Mitigated by isolating all prerequisite dependencies to Slice 4 so Slices 1–3 (`cobble calls` and pure-read `cobble voicemail`) build, test, and merge independently on `main`.

## Additional Resources

- Repository standards and glossary: [AGENTS.md](../../AGENTS.md), [CODING_STANDARDS.md](../../CODING_STANDARDS.md), [GLOSSARY.md](../../GLOSSARY.md), [Package.swift](../../Package.swift), [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md), [UPSTREAM_DONORS.md](../../UPSTREAM_DONORS.md).
- Accepted ADRs updated or mirrored: [ADR 0001](../adr/0001-domain-routes-and-module-layout.md), [ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md), [ADR 0006](../adr/0006-install-and-skill-delivery.md), [ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md), [ADR 0012](../adr/0012-slim-single-json-output-contract.md).
- Companion designs: [Cobblesmith CLI Output Contract Redesign](./cli-contract.md), [Native Apple Notes Domain (`CobbleNotes`)](./cobble-notes.md), and the `cobble-ml` runtime design (`docs/designs/cobble-ml-runtime.md`, landing in PR #45).
- MIT donor reference: [`mattt/iMCP`](https://github.com/mattt/iMCP/tree/7afac2669d005fa37351c498ec8bdf04e9d1b7c5) (`App/Services/Phone.swift`, `App/Services/Voicemail.swift`, `App/Services/VoicemailStore.swift`, `Copyright (c) 2025 Mattt`, MIT).

## Future Improvements

- **Semantic Index Voicemail domain adapter (`cobble search --domain voicemail`):** Once `cobble-ml` Slice 5 (PR #45) ships its `SmithSQLite` **Semantic Index**, index canonical `ZRECORDUUID` **Voicemail** records via `cobble voicemail list` (`id`, `date`, `modifiedAt`, `mailbox`, `hasTranscript`, `nextCursor`) and hydrate live **Embedded Transcripts** via `cobble voicemail transcript <id>` under `voicemail:r`.
- **Voicemail deletion (`cobble voicemail delete`, `voicemail:rw`):** Live macOS 27 Accessibility inspection confirmed `Phone.app`'s `PhoneAppRecentsCell` exposes a direct `Name:trash` custom action. Run a standalone feasibility spike testing background/secondary `Phone.app` launch, Voicemail filter targeting, and `FaceTimeMessageStore-local.sqlitedb-wal` (`ZMAILBOXTYPE = 2`) **Write Receipt** verification before writing a follow-up `voicemail:rw` **Write Lane** spec.
- **Interactive call initiation (`cobble calls dial`):** If call placement is later requested, add a dedicated `calls:dial` scope rung and strict digit/`+` dial-string validation behind interactive TTY confirmation rather than expanding `calls:r`.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Slices 1–3 require **zero external prerequisites** on `main`. Slice 4 requires `cobble-ml` PR #44/#45 and the standalone `SmithPathSafety`/`SmithPublishedFile` consolidation PR on `main`. Each slice leaves `swift build`, `swift test`, and `swift package plugin --allow-writing-to-package-directory swiftlint --strict` green with zero warnings.

### Test Infrastructure and Fixture Recipes

All unit, acceptance, and schema tests reuse `Tests/SmithTestSupport/`:

- **Existing helpers:** `TestCLI` (subprocess CLI assertions, following `Tests/CobbleMailTests/MailFoundationAcceptanceTests.swift`), `TestPermissionHost`, `FixtureSystemEnvironment`, `FixtureContactStore`, `JSONSchemaChecker`.
- **WAL fixture recipe (`CallsFixtureBuilder`, `VoicemailFixtureBuilder`):** Create a temp SQLite database with `PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;`, insert baseline rows, commit, then keep a writer connection open (leaving `-shm` and uncheckpointed `-wal` frames on disk) to test live WAL visibility; to test missing `-shm`, copy the DB and non-empty `-wal` into a fresh directory without `-shm` and assert `*_store_not_ready`.
- **`NSKeyedArchiver` transcript fixture recipe:** Encode binary plists matching both carrier dictionaries (`$objects` containing `transcriptionString`, `segments`, `confidence`) and FaceTime bare arrays, plus a synthetic cyclic `$objects` reference (`CF$UID` pointing to its ancestor) and a 40-level nested archive to prove `SmithPropertyArchive` bounds.
- **Oversized asset fixture recipe (Slice 4):** Create a `105 MiB` sparse file (`truncate(fd, 105 * 1024 * 1024)`) inside a synthetic `Assets/<p2>/<UUID>.m4a` to prove `voicemail_asset_too_large` (exit `4`) without allocating 105 MiB in RAM; synthesize minimal valid `.m4a` and `.amr` audio files (via `AVAudioFile` / minimal AMR-NB frame header `#!AMR\n`) for Slice 4 `export` and `transcribe --voicemail` tests.

### Slice 1: Shared Helper Extractions (`SmithSQLite`, `SmithCore`, `SmithIdentity`) and `CobblePhone` Target Scaffold

1. **`Sources/SmithSQLite/SmithSQLiteWALStore.swift`** *(Create)*, **`Sources/CobbleMail/MailIndex.swift`** *(Modify)*, **`Sources/CobbleMail/MailDomain.swift`** *(Modify)*, and **`Tests/SmithSQLiteTests/SmithSQLiteWALStoreTests.swift`** *(Create)*
   - Extract `SmithSQLiteWALStore` (passive `fullDiskAccess == .granted` check, 4-permit semaphore, `-shm` `(st_dev, st_ino)` pre-/post-open check, `PRAGMA journal_mode == "wal"`, 20-byte WAL header bytes `18..19` check, `StoreFreshness` mtime helper) and migrate `MailIndex` / `MailDomain` onto it (Scenarios 3, 4, 14).
2. **`Sources/SmithCore/SmithTimeParser.swift`** *(Create)*, **`Sources/CobbleMessages/MessagesFormatting.swift`** *(Modify)*, **`Sources/SmithCore/SmithPropertyArchive.swift`** *(Create)*, **`Sources/CobbleReminders/Reads/RemindersSQLiteMetadata.swift`** *(Modify)*, and **`Tests/SmithCoreTests/SmithTimeParserAndArchiveTests.swift`** *(Create)*
   - Move `MessagesTimeParser` to `SmithTimeParser` (adding `parseUpperBound` for exclusive `--before` with next-day expansion on date-only strings; keep `Messages` call sites compiling cleanly); extract `SmithPropertyArchive` with `visited: Set<Int>` cycle guard and `maxDepth = 32` and migrate `RemindersSQLiteMetadata` onto it (Scenarios 10, 12).
3. **`Sources/SmithIdentity/HandleKeys.swift`** *(Create)*, **`Sources/SmithIdentity/ContactQueryMatcher.swift`** *(Create)*, **`Sources/CobbleMessages/MessagesHandle.swift`** *(Modify)*, **`Sources/CobbleMail/MailContacts.swift`** *(Modify)*, and **`Tests/SmithIdentityTests/HandleKeysAndContactQueryMatcherTests.swift`** *(Create)*
   - Move `MessagesHandle.looksLikeHandle` / `keys` into `SmithIdentity` and extract `ContactQueryMatcher` (`email`, `phone`, `phoneOrEmail`, returning `ambiguous_contact` with empty `candidates`), migrating `CobbleMessages` and `CobbleMail` onto them (Scenarios 7, 8).
4. **`Sources/CobblePhone/PhoneModels.swift`** *(Create)*, **`Sources/CobblePhone/PhoneErrors.swift`** *(Create)*, **`Package.swift`** *(Modify)*, **`THIRD_PARTY_NOTICES.md`** *(Modify)*, **`UPSTREAM_DONORS.md`** *(Modify)*, **`Tests/CobblePhoneTests/PhoneFoundationUnitTests.swift`** *(Create)*, **`Tests/SmithCoreTests/CoreZeroDependenciesAcceptanceTests.swift`** *(Modify)*, and **`Tests/SmithIdentityTests/DomainIdentityMigrationAcceptanceTests.swift`** *(Modify)*
   - Add `PhoneOutcomeExtras`, `PhoneCursor` (`usage_error` on bad/wrong-version token), and typed error factories.
   - Add `CobblePhone` library product/target (`dependencies: ["SmithCore", "SmithSQLite", "SmithIdentity"]`, `linkerSettings: [.linkedLibrary("sqlite3")]`, `plugins: lint`) and `CobblePhoneTests` to `Package.swift`; add `CobblePhone` to `cobble` and `CobbleSchemaContractTests` target dependencies.
   - Record or extend the single `mattt/iMCP` (`Copyright (c) 2025 Mattt`, MIT, `7afac2669d005fa37351c498ec8bdf04e9d1b7c5`) entry for `Phone.swift`, `Voicemail.swift`, and `VoicemailStore.swift` in `THIRD_PARTY_NOTICES.md` and `UPSTREAM_DONORS.md`.
   - Assert in `CoreZeroDependenciesAcceptanceTests` that `CobblePhone`'s `Package.swift` target block contains zero `FluidAudio` or `CoreML` references, and add `"Sources/CobblePhone"` to `identityModules` in `DomainIdentityMigrationAcceptanceTests.swift` (Scenario 1).

### Slice 2: Call History (`cobble calls list|get`), `calls` Descriptor, Schemas, and Initial `skills/phone/` Skill

*Pre-Slice-2 gate: execute the live read-only macOS 27 `CallHistory.storedata` enum check (Decision Table A) before locking Slice 2 fixtures.*

1. **`GLOSSARY.md`** *(Modify)*, **`docs/adr/0001-domain-routes-and-module-layout.md`** *(Modify)*, **`docs/adr/0004-on-demand-permission-host-and-cli-contract.md`** *(Modify)*, **`docs/adr/0006-install-and-skill-delivery.md`** *(Modify)*, and **`docs/adr/0012-slim-single-json-output-contract.md`** *(Modify)*
   - Widen **Handle** to include Phone and FaceTime and add `## Phone` with **Call** in `GLOSSARY.md`.
   - Add one dated (`2026-12-07`) changelog bullet per ADR:
     - `ADR 0001`: adds the read-only `CobblePhone` library target (`calls`, with `voicemail` following in Slice 3).
     - `ADR 0004`: records `calls` (`capabilityLevels: ["r"]`, `allowDirect: false`, passive Full Disk Access preflight).
     - `ADR 0006`: adds `skills/phone/` to the Shipped Skills list.
     - `ADR 0012`: records `cobble calls list|get` schemas and `PhoneOutcomeExtras` (`syncedAt` emitted only when stale `>24h`).
2. **`Sources/CobblePhone/Calls/CallsSchemaConstants.swift`** *(Create)*, **`Sources/CobblePhone/Calls/CallsSchemaResolver.swift`** *(Create)*, **`Sources/CobblePhone/Calls/CallsModels.swift`** *(Create)*, **`Sources/CobblePhone/Calls/CallsSQLiteReader.swift`** *(Create)*, **`Sources/CobblePhone/Calls/CallsService.swift`** *(Create)*, and **`Sources/CobblePhone/Calls/CallsDomainDescriptor.swift`** *(Create)*
   - Implement dynamic `ZCALLRECORD` / `ZHANDLE` / `Z_%REMOTEPARTICIPANTHANDLES` discovery, dual `TEXT`/`BLOB` `ZADDRESS` decode, exact `HandleKeys.keys` `IN (...)` phone matching, `ContactQueryMatcher` name filtering + passive hydration, `ZUNIQUE_ID` + local-only `pk-<n>` fallback, `PhoneCursor` keyset paging, and `CobbleCallsDomain.register(in:)` (`id: "calls"`, passive `doctor` diagnostic) (Scenarios 2–7, 14).
3. **`Sources/cobble/CallsCommand.swift`** *(Create)*, **`Sources/cobble/Cobble.swift`** *(Modify)*, **`Sources/cobble/SchemaDescriptorsCalls.swift`** *(Create)*, **`Sources/cobble/SchemaDescriptors.swift`** *(Modify)*, **`Tests/CobbleSchemaContractTests/SchemaFixtures.swift`** *(Modify)*, and **`Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift`** *(Modify)*
   - Register `CobbleCallsDomain` and `CallsCLI` (`cobble calls list|get`) in `Cobble.swift`; add `"calls"` diagnostic to `doctorSchema(view:)`; register `calls.list` and `calls.get` Draft 2020-12 schemas and fixtures (Scenario 15).
4. **`skills/phone/SKILL.md`** *(Create)*, **`AGENTS.md`** *(Modify)*, **`README.md`** *(Modify)*, **`skills/cobblesmith-setup/SKILL.md`** *(Modify)*, **`Tests/CobblePhoneTests/CallsFixtureBuilder.swift`** *(Create)*, **`Tests/CobblePhoneTests/CallsSQLiteReadAcceptanceTests.swift`** *(Create)*, and **`Tests/CobblePhoneTests/PhoneDocsSkillAcceptanceTests.swift`** *(Create)*
   - Ship initial `skills/phone/SKILL.md` (Call History section), update `AGENTS.md`, `README.md` (including line 17 skill list), and `skills/cobblesmith-setup/SKILL.md` Full Disk Access list.
   - Verify WAL visibility, missing `-shm` refusal, Full Disk Access `.unknown`/`.denied`, `--direct` and `calls:r` scope checks via `TestCLI`, dynamic non-`Z_2`/`Z_4` join discovery, mixed national/international NANP phone matching, `ambiguous_contact`, `ZNAME` fallback, Contacts denied, `pk-<n>`, date-only `--before`, `--limit` bounds, `store_busy`, `calls_schema_unsupported`, stale `syncedAt` warning, and `PhoneDocsSkillAcceptanceTests` (Scenarios 2–7, 14–16).

### Slice 3: Voicemail Reads (`cobble voicemail list|search|get|transcript`), `SmithContentFence`, `voicemail` Descriptor, and Schemas

*Pre-Slice-3 gate: execute the live read-only macOS 27 `FaceTimeMessageStore-local.sqlitedb` check (Decision Table B) before locking Slice 3 fixtures.*

1. **`Sources/SmithCore/SmithContentFence.swift`** *(Create — or reuse if `CobbleNotes` Slice 1 already landed)*, **`Sources/CobbleMail/MailLocalFiles.swift`** *(Modify)*, and **`Tests/SmithCoreTests/SmithContentFenceTests.swift`** *(Create — or extend)*
   - Migrate `MailBody.fenced` onto `SmithContentFence.wrap(_:tag:)` (Scenario 10).
2. **`GLOSSARY.md`** *(Modify)*, **`docs/adr/0001-domain-routes-and-module-layout.md`** *(Modify)*, **`docs/adr/0004-on-demand-permission-host-and-cli-contract.md`** *(Modify)*, and **`docs/adr/0012-slim-single-json-output-contract.md`** *(Modify)*
   - Add **Voicemail** and **Voicemail Mailbox** and widen **Embedded Transcript** (`source: "apple_voicemail"`) in `GLOSSARY.md`; append dated changelog bullets to ADRs `0001`, `0004`, and `0012` for `voicemail` (`capabilityLevels: ["r"]`, `allowDirect: false`) and `voicemail.*` schemas.
3. **`Sources/CobblePhone/Voicemail/VoicemailSchemaConstants.swift`** *(Create)*, **`Sources/CobblePhone/Voicemail/VoicemailSchemaResolver.swift`** *(Create)*, **`Sources/CobblePhone/Voicemail/VoicemailTranscriptDecoder.swift`** *(Create)*, **`Sources/CobblePhone/Voicemail/VoicemailModels.swift`** *(Create)*, **`Sources/CobblePhone/Voicemail/VoicemailSQLiteReader.swift`** *(Create)*, **`Sources/CobblePhone/Voicemail/VoicemailService.swift`** *(Create)*, and **`Sources/CobblePhone/Voicemail/VoicemailDomainDescriptor.swift`** *(Create)*
   - Implement fail-closed `ZMAILBOXTYPE`/`ZMAILBOXTYPEV2` and `ZPROVIDER`/`ZMESSAGETYPE` checks, 16-byte `ZRECORDUUID` decode + malformed-UUID warning, `SmithPropertyArchive`-backed `VoicemailTranscriptDecoder` (`2,000`-segment cap, `source: "apple_voicemail"`, `--wrap-untrusted`), `PhoneCursor` paging on `list` and resumable `search` (`500`-row / `200`-decode budget), per-row fail-soft transcript omission in `get`/`search`, and `CobbleVoicemailDomain.register(in:)` (Scenarios 2–4, 8–11, 14).
4. **`Sources/cobble/VoicemailCommand.swift`** *(Create)*, **`Sources/cobble/Cobble.swift`** *(Modify)*, **`Sources/cobble/SchemaDescriptorsVoicemail.swift`** *(Create)*, **`Sources/cobble/SchemaDescriptors.swift`** *(Modify)*, **`Tests/CobbleSchemaContractTests/SchemaFixtures.swift`** *(Modify)*, **`Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift`** *(Modify)*, **`skills/phone/SKILL.md`** *(Modify)*, **`Tests/CobblePhoneTests/VoicemailFixtureBuilder.swift`** *(Create)*, **`Tests/CobblePhoneTests/VoicemailTranscriptDecoderTests.swift`** *(Create)*, and **`Tests/CobblePhoneTests/VoicemailSQLiteReadAcceptanceTests.swift`** *(Create)*
   - Wire `VoicemailCLI` (`list|search|get|transcript`), `doctor` `"voicemail"` diagnostic, `voicemail.*` Draft 2020-12 schemas, and voicemail guidance in `skills/phone/SKILL.md` (explicitly advising `--wrap-untrusted` on every voicemail transcript).
   - Cover cross-domain `calls:r` vs. `voicemail:r` isolation via `TestCLI`, missing `ZMAILBOXTYPE` `unsupported_filter`, `ZDATEDELETED` tombstone exclusion vs. `deleted` mailbox, malformed UUID `invalid_voicemail_id`, cyclic/deep archive `transcript_decode_failed`, `2,000`-segment cap, `--wrap-untrusted` escaping, resumable `search` `nextCursor` (including empty match page with cursor), `voicemail_not_found`, and `transcript_unavailable` (Scenarios 2–4, 8–11, 14–16).

### Slice 4: Voicemail Export, `.amr` Decoding, and One-Step `cobble transcribe --voicemail <id>`

*Pre-Slice-4 Step 0: verify `cobble-ml` PR #44/#45 (`Sources/SmithMLContract/MediaAudioDecoder.swift`, `Sources/cobble/TranscribeCommand.swift`, `Tests/CobbleMLBoundaryTests/BinaryFrameworkLinkageTests.swift`) and the `SmithPathSafety`/`SmithPublishedFile` consolidation PR (`Sources/SmithCore/SmithPathSafety.swift`, `Sources/SmithCore/SmithPublishedFile.swift`) are present on `main`.*

1. **`Sources/SmithCore/SmithPathSafety.swift`** *(Modify)*, **`Tests/SmithCoreTests/SmithPathSafetyTests.swift`** *(Modify)*, and **`docs/adr/0004-on-demand-permission-host-and-cli-contract.md`** *(Modify)*
   - Add `["Library", "Application Support", "CallHistoryDB"]` and `["Library", "Application Support", "CallHistoryTransactions"]` to `SmithPathSafety`'s protected roots list; add regression assertions covering both `CobblePhone` and one existing exporter (`CobbleMail` or `CobblePhotos`); append a dated changelog bullet to `ADR 0004` recording route-level `voicemail:r` scoping (`allowDirect: false`) for `cobble transcribe --voicemail <id>` (Scenario 13).
2. **`Sources/SmithMLContract/MediaAudioDecoder.swift`** *(Modify)*, **`Sources/CobblePhone/Voicemail/VoicemailAssetPath.swift`** *(Create)*, **`Sources/CobblePhone/Voicemail/VoicemailAssetExporter.swift`** *(Create)*, and **`Sources/CobblePhone/Voicemail/VoicemailStagingService.swift`** *(Create)*
   - Add `"amr"` to `MediaAudioDecoder.supportedExtensions`.
   - Implement `O_NOFOLLOW` `Assets/` traversal, `ZFILETYPE` allowlist (`amr`, `m4a`, `mov`), `100 MiB` `64 KiB`-chunk streaming byte copy, `SmithPathSafety` + `SmithPublishedFile` atomic export (creating missing parent directories only after `SmithPathSafety` approves the full path), and `0700` `cobble-voicemail-stage-*` staging (Scenarios 12, 13).
3. **`Sources/cobble/CommandScope.swift`** *(Modify)*, **`Sources/cobble/VoicemailCommand.swift`** *(Modify)*, **`Sources/cobble/TranscribeCommand.swift`** *(Modify)*, **`Sources/cobble/SchemaDescriptorsVoicemail.swift`** *(Modify)*, **`Sources/cobble/SchemaDescriptors+PhotosAndTranscription.swift`** *(Modify)*, **`Tests/CobbleSchemaContractTests/SchemaFixtures.swift`** *(Modify)*, **`Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift`** *(Modify)*, and **`skills/phone/SKILL.md`** *(Modify)*
   - Route `cobble transcribe --voicemail <id>` in `CommandScope.swift` to `"voicemail"` (`voicemail:r`, `allowDirect: false`).
   - Add `cobble voicemail export <id> --out <path>` (using `WarmHostInvocation.resolvePath`) and hidden `cobble voicemail stage -- <id>`.
   - Extend `Transcribe` with `@Option var voicemail: String?` (mirroring `--memo` handoff for `--engine fluid` via `MLBridge.verified()` and `--engine apple` via `AppleSpeechTranscriptionEngine`, cleaning up `tempDir` in `defer` and `SmithSignalCleanup`).
   - Publish `voicemail.export` schema, add `voicemailId` to `transcribe` schema, and document `export` and `transcribe --voicemail` in `skills/phone/SKILL.md`.
4. **`Tests/CobblePhoneTests/VoicemailExportAndTranscribeAcceptanceTests.swift`** *(Create)*
   - Prove `export` onto a new file, into an existing directory, into a missing-but-safe parent directory, refusal on protected roots (`CallHistoryDB`, `Group Containers`, symlinks -> `protected_output_path`), refusal on existing file (`overwrite_refused`), refusal on sparse `105 MiB` file (`voicemail_asset_too_large`, exit `4`), refusal on `facetime_video` / unknown extension (`unsupported_media`, exit `2`), refusal on symlink in `Assets/` (`unsafe_voicemail_asset`, exit `5`), refusal on missing/0-byte file (`icloud_only`, exit `3`), and end-to-end `cobble transcribe --voicemail <uuid>` on synthetic `.amr` and `.m4a` fixtures under a `voicemail:r`-only **Scope Token** (proving `memos:r` is not required and `--direct` exits `4`) (Scenarios 12, 13, 15).

### Verification Plan

- **Build & Static Checks:** `swift build`, `swift test`, `swift package plugin --allow-writing-to-package-directory swiftlint --strict`, and `npx --yes markdownlint-cli2`.
- **Target & Binary ML Boundary Checks:** `CoreZeroDependenciesAcceptanceTests` verifies zero `FluidAudio`/`CoreML` dependencies in `CobblePhone`'s `Package.swift` target block; after PR #44 merges, `BinaryFrameworkLinkageTests` (`CobbleMLBoundaryTests`) verifies zero `CoreML.framework` linkage on `cobble` and `Cobblesmith.app`.
- **Live Signed Permission Host Verification (macOS 27):**
  - *Setup:* macOS 27 Mac with `bash scripts/install-macos.sh` completed, `Cobblesmith.app` granted Full Disk Access and Contacts in System Settings, iPhone Call/Voicemail iCloud sync enabled, an owner terminal (no `COBBLE_SCOPE_TOKEN`), and a test `voicemail:r`-only **Scope Token** created via `cobble scope create`.
  - *Steps & Pass Criteria:*
    1. `cobble doctor --view full` exits `0`, emits `calls` and `voicemail` diagnostics with `fullDiskAccess == "granted"`, lists `"phone"` in `bundledSkills`, and triggers zero TCC dialogs (when stores are absent on a fresh Mac, `storePresent == false` and reads exit `5` `*_store_not_ready`).
    2. `cobble calls list --limit 5` exits `0`, returns valid JSON matching `cobble schema calls.list`, and populates `displayName` for a known Contact without prompting Contacts.
    3. `cobble voicemail list --limit 5` and `cobble voicemail transcript <uuid> --wrap-untrusted` (on a transcribed voicemail) exit `0`, emit `"source": "apple_voicemail"`, and wrap text in `<untrusted-voicemail-transcript>`.
    4. *(After Slice 4)* Under the `voicemail:r`-only token, `cobble voicemail export <uuid> --out /tmp/cobble-vm-check/` writes the audio file (non-zero bytes, `0600`) and `cobble transcribe --voicemail <uuid> --engine apple` exits `0` with non-empty transcript JSON while `cobble memos list` exits `4` (`scope_denied`) under that same token (remove `/tmp/cobble-vm-check/` after verification).

--------------------------------------------------------------------------------

## Numbered Acceptance Scenarios

1. **Module boundaries and zero ML dependencies** (`CoreZeroDependenciesAcceptanceTests`, `DomainIdentityMigrationAcceptanceTests`): `CobblePhone`'s `Package.swift` target block names zero `FluidAudio`, `CoreML`, or new external SwiftPM packages, every `Sources/CobblePhone/` file referencing `SmithIdentity` symbols imports `SmithIdentity` explicitly, and `BinaryFrameworkLinkageTests` (after PR #44) keeps zero direct `CoreML.framework` load commands on `cobble`.
2. **Split `calls:r` / `voicemail:r` Scope Token enforcement and `--direct` refusal** (`CallsSQLiteReadAcceptanceTests`, `VoicemailSQLiteReadAcceptanceTests`, via `TestCLI`): Passing `--direct` on `cobble calls`, `cobble voicemail`, or `cobble transcribe --voicemail` exits `4` (`direct_not_allowed`); a `calls:r`-only token passes scope authorization into host dispatch on `cobble calls` and exits `4` (`scope_denied`) on `cobble voicemail`, and a `voicemail:r`-only token passes scope authorization on `cobble voicemail` and `cobble transcribe --voicemail` while exiting `4` (`scope_denied`) on `cobble calls` and `cobble memos`.
3. **Fail-closed WAL snapshot opener and Full Disk Access gate** (`SmithSQLiteWALStoreTests`, `CallsSQLiteReadAcceptanceTests`, `VoicemailSQLiteReadAcceptanceTests`): When Full Disk Access is `.denied`, `.restricted`, or `.unknown`, reads exit `4` (`full_disk_access_required`, `missingPermission: "full_disk_access"`) before accessing store paths; when `-shm` is absent next to a DB with a non-empty `-wal`, reads exit `5` (`calls_store_not_ready` / `voicemail_store_not_ready`, `retrySafe: true`) with zero `immutable=1` fallback; when SQLite is locked beyond retries, reads exit `5` (`*_store_busy`, `retrySafe: true`).
4. **Live uncheckpointed WAL visibility and stale-only freshness** (`SmithSQLiteWALStoreTests`, `CallsSQLiteReadAcceptanceTests`, `VoicemailSQLiteReadAcceptanceTests`): A call or voicemail committed only to `-wal` (open writer with `wal_autocheckpoint=0`) appears on the next `list`; fresh stores (`<= 24 h`) omit `syncedAt` and warnings; stores with `max(db mtime, wal mtime) > 24 h` emit `syncedAt` and a line-1 warning with exit `0`.
5. **Dynamic Call History schema and group FaceTime join discovery** (`CallsSQLiteReadAcceptanceTests`): A synthetic `CallHistory.storedata` using non-default entity numbers (`Z_7REMOTEPARTICIPANTHANDLES`, `Z_7REMOTEPARTICIPANTCALLS`, `Z_9REMOTEPARTICIPANTHANDLES`) resolves multi-participant handles in one snapshot, decodes both `TEXT` and UTF-8 `BLOB` `ZADDRESS`, and fails closed with `calls_schema_unsupported` (exit `5`, `retrySafe: false`) when required columns are missing or `unsupported_filter` (exit `2`) when filtering on a missing optional column.
6. **Call IDs, direct `get`, date-only `--before`, and keyset cursor pagination** (`CallsSQLiteReadAcceptanceTests`): `cobble calls list --limit 2` returns canonical `ZUNIQUE_ID` strings (and local-only `pk-<n>` for null-UUID rows) plus `nextCursor`; passing `--cursor <nextCursor>` returns the next non-overlapping page; malformed cursors and out-of-range `--limit` exit `2` (`usage_error`); date-only `--before YYYY-MM-DD` includes that calendar day; `cobble calls get <id>` returns the matching record or exits `3` (`call_not_found`).
7. **Exact NANP phone-key matching, passive Contact Resolution, and `ambiguous_contact`** (`HandleKeysAndContactQueryMatcherTests`, `CallsSQLiteReadAcceptanceTests`, `VoicemailSQLiteReadAcceptanceTests`): `--contact +14155550101` matches stored `4155550101` and `(415) 555-0101` without colliding on unrelated international suffixes; granted Contacts hydrates `displayName` (falling back to `ZNAME` on single-participant calls) while denied Contacts degrades passively; a `--contact`/`--from` name matching two **Contact Cards** exits `10` (`ambiguous_contact`) with zero `candidates`.
8. **Fail-closed Voicemail mailbox and type filters (Defect 2 avoidance)** (`VoicemailSQLiteReadAcceptanceTests`): On a `ZSTOREDMESSAGE` schema lacking the mailbox column, `cobble voicemail list` (default `inbox`) and `--mailbox blocked` exit `2` (`unsupported_filter`), while `--mailbox all` succeeds with `"mailbox": "unknown"`; missing `ZPROVIDER`/`ZMESSAGETYPE` with `--type` exits `2` (`unsupported_filter`).
9. **Uppercase 36-character `ZRECORDUUID`, tombstones, and malformed-ID guards** (`VoicemailSQLiteReadAcceptanceTests`): `cobble voicemail list` decodes 16-byte `ZRECORDUUID` blobs into uppercase UUIDs, skips malformed-length blobs with a line-1 warning, excludes `ZDATEDELETED IS NOT NULL` tombstones, returns `ZMAILBOXTYPE = 2` under `--mailbox deleted`, exits `2` (`invalid_voicemail_id`) on malformed UUID arguments, and exits `3` (`voicemail_not_found`) on unknown UUIDs.
10. **Cycle-safe `SmithPropertyArchive`, `VoicemailTranscriptDecoder`, and `--wrap-untrusted`** (`SmithTimeParserAndArchiveTests`, `SmithContentFenceTests`, `VoicemailTranscriptDecoderTests`, `VoicemailSQLiteReadAcceptanceTests`): `cobble voicemail transcript <uuid>` decodes carrier dictionary and FaceTime array archives (`source: "apple_voicemail"`), caps output at `2,000` segments (`segmentsTruncated: true` + warning), rejects cyclic or depth-`> 32` archives with `transcript_decode_failed` (exit `5`, `retrySafe: false`), exits `3` (`transcript_unavailable`) when null, and under `--wrap-untrusted` fences text in `<untrusted-voicemail-transcript>` escaping `&`, `<`, and `>`; `voicemail get --view full` omits corrupt transcripts with a warning and exit `0`.
11. **Voicemail paging and resumable bounded `search`** (`VoicemailSQLiteReadAcceptanceTests`): `cobble voicemail list` pages cleanly with `PhoneCursor`; `cobble voicemail search` enforces `500`-row and `200`-decode budgets, skips corrupt transcripts with a warning, emits `stoppedEarly: true` + resumable `nextCursor` when a budget is hit (including when a scanned window yields `results: []`), and resumes without skipping rows.
12. **One-step `cobble transcribe --voicemail <id>` on `.amr` and `.m4a` (Slice 4)** (`VoicemailExportAndTranscribeAcceptanceTests`): Under a `voicemail:r`-only **Scope Token** (no `memos:r`), `cobble transcribe --voicemail <uuid>` stages and transcribes both synthetic `.amr` and `.m4a` voicemail fixtures, removes `cobble-voicemail-stage-*` on completion and error, and refuses `--direct` (`direct_not_allowed`, exit `4`).
13. **Byte-copy `voicemail export` and `CallHistoryDB` path protection (Defect 3 avoidance, Slice 4)** (`SmithPathSafetyTests`, `VoicemailExportAndTranscribeAcceptanceTests`): `cobble voicemail export <uuid> --out <path>` streams `O_NOFOLLOW`-verified audio via `SmithPublishedFile` (handling new files, existing directories, and missing safe parents), rejects `CallHistoryDB`, `CallHistoryTransactions`, `Group Containers`, and symlinks (`protected_output_path`, exit `4`, also verified on an existing domain exporter), rejects existing targets (`overwrite_refused`, exit `2`), rejects sparse `105 MiB` assets (`voicemail_asset_too_large`, exit `4`), rejects `facetime_video` and unknown extensions (`unsupported_media`, exit `2`), rejects `Assets/` symlinks and malformed `ZFILETYPE` (`unsafe_voicemail_asset`, exit `5`), and rejects absent/0-byte audio (`icloud_only`, exit `3`).
14. **Passive `cobble doctor` diagnostics** (`CallsSQLiteReadAcceptanceTests`, `VoicemailSQLiteReadAcceptanceTests`, via `FixtureSystemEnvironment`): `cobble doctor` emits `calls` and `voicemail` store/WAL/`storeUpdatedAt`/`schemaSupported` diagnostics via `FixtureSystemEnvironment` with zero calls to `requestContactsAccess` or any interactive authorization method.
15. **Draft 2020-12 `cobble schema` conformance** (`CobbleSchemaContractTests`): Every `calls.*`, `voicemail.*`, and updated `transcribe` (`voicemailId`) output validates against its `cobble schema` target (`summary` and `full`), and fatal error envelopes validate against `cobble schema error`.
16. **Single `skills/phone/` Shipped Skill and installer packaging** (`PhoneDocsSkillAcceptanceTests`, `InstallerAcceptanceTests`): `skills/phone/SKILL.md` exists with zero copies inside repository `.agents/skills/` or `.claude/skills/`, references `--wrap-untrusted`, `calls:r`, `voicemail:r`, and `skills/cobblesmith-setup/SKILL.md` / `README.md:17` / `AGENTS.md` updates, passes a public-safety regex scan (zero real Handles or local home paths), and `scripts/install-macos.sh --sign-identity -` in a temporary `$HOME` bundles `Cobblesmith.app/Contents/Resources/skills/phone/SKILL.md` and creates one symlink per agent directory.
