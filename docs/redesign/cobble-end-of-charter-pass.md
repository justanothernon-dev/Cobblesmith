# Cobblesmith End-of-Charter Cross-Domain Pass

- **Author:** justanothernon-dev
- **Status:** Complete
- **Date:** 2026-12-10
- **Charter:** [architecture-pruning-charter.md](./architecture-pruning-charter.md)

---

## Overview

All eight domain pruning pull requests (`#59`–`#66`) have merged onto `main` (`2676fe7`, `-12,743` net production lines in `Sources/`, `Package.resolved` halved `36 -> 18`, `1,269` passing Swift tests, `0` SwiftLint violations). This closing pass resolves the shared infrastructure items deliberately deferred out of per-domain PRs so they could be measured and simplified once across the whole repository:

1. **Permission Host 32 MiB frame truthfulness & Messages scan byte-budget paging:** Replace silent `EMSGSIZE` connection drops in `PermissionHostServer.reply` with a typed `permission_host_frame_too_large` error frame, and replace fixed `--limit 400` in `messages index-scan` with a soft byte-budget cursor (including mid-Conversation splitting for single mega-Conversations) so `cobble search index rebuild` never approaches the 32 MiB socket cap.
2. **Photos Semantic Index freshness & bounded cursor paging:** Expose `ZASSET.ZADJUSTMENTTIMESTAMP` on `PhotoAssetSummary` for re-edit media fingerprinting, align `skippableStagingCodes` with real `CobblePhotos` / `CobbleVoiceMemos` error codes (while keeping `export_failed` fatal), prune emptied Photos text entries while preserving media vectors, skip `degraded: true` PhotoKit thumbnails during media staging, scope `PhotoBatchEnrichment` to the returned page's asset keys with `CROSS JOIN` (`1.77 ms` vs. `331.16 ms`), and paginate `SearchHostSources` Photos reads well below 32 MiB.
3. **Messages Semantic Index audit:** Enforce Charter Rule 7 (`page.warnings` active-ID guard plus non-silent Contacts/decoder warnings), align `SQLiteChatStore+SemanticScan` with macOS 27.2.1 `message_summary_info` retractions (`rp` + `otr`), prefer `attributedBody` over `m.text` on edited rows (`date_edited != 0`), filter `schedule_type != 0` and `was_detonated != 0`, catch 2-minute undo-sends on incremental sync without a slow unindexed join, and prune emptied / Recently-Deleted Conversations on full scans.
4. **Shared `SmithSQLite` cleanup & residual stub removal:** Add `immutable: Bool` URI support to `SmithSQLitePolicy` / `SmithSQLiteDatabase` and delete `NotesImmutableConnection` (~100 lines in `NotesStoreLocator.swift`); remove the 12 residual `CommandRoute.write(to:dryRun:)` / `SmithOutcome.dryRun` stubs left after every domain retired `--dry-run`.
5. **Retire native Apple TTS voice path (`AVSpeechSynthesizer`):** Remove the macOS system-voice synthesis path while keeping Tier 1 Apple Speech transcription (`cobble transcribe --engine apple`) and Apple Foundation Models classification (`cobble classify --engine apple`). Live verification on macOS 27.2.1 confirmed FoundationModels has no TTS API, macOS blocks third-party binaries from rendering Siri neural voices (`com.apple.siri.natural.*`) via `AVSpeechSynthesizer.write(...)`, and Compact/Enhanced voices are far below `phonon31m` / `kokoro-v3`.
6. **Durable anti-overbuilding guardrails & plain-English architecture guide:** Update stale lines in `CODING_STANDARDS.md`, `GLOSSARY.md`, and `architecture-pruning-charter.md`, add concrete anti-overbuilding standards distilled from PRs `#59`–`#66` to `CODING_STANDARDS.md` and `AGENTS.md`, and add a plain-English [docs/architecture.md](../architecture.md).

### Out of Scope

- Apple Notes Semantic Index ingestion.
- Voicemail background trash support.
- Multi-ID `get` batching.

---

## Live macOS 27.2.1 Measurements (2026-12-10, Pre-Change Baseline)

All measurements were taken strictly read-only against live macOS 27.2.1 Apple SQLite stores and warm `Cobblesmith.app` Permission Host reads at `2676fe7`.

### 1. Warm CLI Latency, Payload Size, and SQLite `EXPLAIN QUERY PLAN`

| Domain & Store Size | Representative Read | Warm CLI Time | Payload Size | Raw SQL Time & `EXPLAIN QUERY PLAN` | Action |
| --- | --- | ---: | ---: | --- | --- |
| **Messages** (`chat.db`, 1,279 MB, 3,592 Conversations, 734,487 Messages) | `messages recent` (15) | `124.5 ms` | `27.7 KB` | — | Keep as-is |
| **Messages** (`index-scan`) | `messages index-scan --limit 50` (400 fails >32 MiB) | `1,179.6 ms` | `16.82 MB` | Full candidates: `0.06 ms` (`SEARCH c USING INTEGER PRIMARY KEY`); `since` candidates: **`817.14 ms`** (`date_retracted` branch did `SCAN j USING COVERING INDEX` + 734k PK lookups into `message`); 10-chat lines: `138.06 ms` (`41,999` rows) | **Fix:** byte-budget paging (~8 MiB soft cap + intra-Conversation cursor); `CROSS JOIN` on `date_retracted` (`552.8 ms -> 201.9 ms`) + `180 s` rewind on indexed `m.date` |
| **Photos** (`Photos.sqlite`, 822 MB, 24,293 non-trashed assets) | `photos query --limit 50` | `130.0 ms` | `13.9 KB` | `7.87 ms` (`SEARCH a USING INDEX Z_Asset_compoundIndex5`) | Keep as-is |
| **Photos** (Semantic Index full scan) | `photos query --all --view full --include-search-labels` | `5,606.1 ms` | **`13.06 MB`** (24,138 items) | Paged `500` items took `1,665.1 ms` because `PhotoBatchEnrichment.capture` decoded all 3,646 reverse-location plists library-wide; naive `IN (...)` flipped join to `x` (`331.16 ms`) | **Fix:** scope `PhotoBatchEnrichment` to page `Z_PK`s with `CROSS JOIN` (`1.77 ms` SQL for 1,000 PKs, **187x faster**); paginate `SearchHostSources` at `1,000` (text) / `2,000` (media) |
| **Notes** (`NoteStore.sqlite`, 12.7 MB, 327 Notes) | `notes list --limit 50` | `82.9 ms` | `19.5 KB` | `0.99 ms` (`SEARCH n USING INDEX ZICCLOUDSYNCINGOBJECT_Z_ENT_INDEX`) | **Cleanup only:** fold `NotesImmutableConnection` onto `SmithSQLite` `immutable: Bool` |
| **Reminders** (4 SQLite stores, largest 5.7 MB, 153 Reminders) | `reminders today` / `list --all` | `42.8 ms` / `92.8 ms` | `0.7 KB` / `50.1 KB` | `0.19 ms` (`SCAN ZREMCDREMINDER`) | No SQL pushdown needed |
| **Calls** (`CallHistory.storedata`, 648 KB, 1,145 Calls) | `calls list --limit 50` | `39.2–46.6 ms` | `11.4 KB` | `0.36 ms` (`SCAN c` + `TEMP B-TREE`) | No SQL pushdown needed |
| **Voicemail** (`FaceTimeMessageStore-local.sqlitedb`, 13.8 MB, 723 Voicemails) | `voicemail list --limit 50` | `48.7–52.9 ms` | `13.1 KB` | `0.21 ms` (`SCAN m` + `TEMP B-TREE`) | No SQL pushdown needed |

### 2. Empirical macOS 27.2.1 Schema Findings

- **Messages retractions (`chat.db`):** `0` of `734,487` rows have `date_retracted != 0`, whereas `623` rows carry `rp` (retracted part indices) in `message_summary_info` (`589` fully retracted where `otr` keys are a subset of `rp`, `34` partially retracted). Of those `623` rows, `584` also have `date_edited == 0`. Because iMessage's undo-send window is 2 minutes, rewinding the indexed `m.date >= ?` cutoff by `180` seconds catches macOS 27.2.1 unsends during incremental sync without scanning all 734k `message_summary_info` blobs.
- **Messages edits (`chat.db`):** `306` rows have `date_edited != 0` (`222` have `text = NULL, attributedBody != NULL`; `45` have both non-null; `39` have neither after full retraction). Matching `platform-imessage`, preferring decoded `attributedBody` over `m.text` whenever `date_edited != 0` guarantees edited text is always indexed with negligible overhead.
- **Messages mega-Conversations & emptied chats:** The two largest single Conversations hold `117,669` and `107,689` active Messages (`~4.7 MB` raw text each, `~12–14 MB` JSON each), confirming that fixed Conversation-count paging cannot prevent 32 MiB overflow. Meanwhile `1,452` rows in `chat` have `0` active Messages (`14` rows in `chat_recoverable_message_join`), confirming that full scans must exclude 0-document Conversations from `activeSourceIDs` so emptied / Recently-Deleted Conversations are pruned.
- **Photos adjustments (`Photos.sqlite`):** `ZASSET.ZADJUSTMENTTIMESTAMP` is present on macOS 27.2.1; all `2,076` edited assets (`ZADJUSTMENTSSTATE != 0`) have non-null `ZADJUSTMENTTIMESTAMP`, and in `2,076 / 2,076` cases `ZADJUSTMENTTIMESTAMP != ZMODIFICATIONDATE`. Exposing `adjustmentTimestamp` fixes re-edit detection for multimodal media fingerprinting.
- **Why cursor-paged SQLite over `PHPhotoLibrary.currentChangeToken`:** `PHPersistentChange` requires Photos Read/Write TCC authorization (violating Charter Rule 3's single FDA SQLite read path) and does not emit change tokens for background `photoanalysisd` OCR or scene-label updates. Cursor-paged SQLite with `CROSS JOIN`-scoped `PhotoBatchEnrichment` keeps every frame ~`0.5–1.0 MB` (30x+ under 32 MiB), overlaps page reads with Neural Engine embedding, catches `photoanalysisd` updates, and skips unchanged assets via `content_hash`.

### 3. Post-Change Live macOS 27.2.1 Verification

- `photos query --limit 500 --view full --include-search-labels`: `1,230.6 ms` / `315 KB` (down from `1,665.1 ms`); `--limit 1000` warm: `526.6 ms` / `588 KB` (down from `5,606.1 ms` / `13.06 MB` unbounded `--all`).
- `messages index-scan --limit 400`: `555.1 ms` / `6.12 MB` (byte-budgeted safely below the `32 MiB` Permission Host wire ceiling; previously `--limit 50` emitted `16.82 MB` and `--limit 400` overflowed the socket).
- `notes list --limit 10` (through shared `SmithSQLitePolicy.immutable`): `98.2 ms` / `3.8 KB` with zero `-wal`/`-shm` sidecars created.
- `cobble speak --model apple --out /tmp/x.wav "hi"`: exited `2` (`usage_error`, allowed values `phonon31m` and `kokoro-v3`) without creating an output file.
- `cobble search index rebuild`: completed cleanly across all 5 Apple domains (`schema_version = 4`, `stale = false`, `82,605` total vectors across `23,825` Photos, `2,113` Messages Conversations, `1,613` Calendar Events, `174` Voice Memos, `71` Reminders); live hybrid `cobble search` returned high-confidence matches in `~720–790 ms`, and `strings` across all `semantic-index.sqlite*` files returned `0` leaked plaintext query words.

---

## Numbered Proof Facts

1. **Permission Host frame truthfulness & Messages byte-budget scan:** `PermissionHostServer.reply` returns a typed `permission_host_frame_too_large` error frame on outbound `EMSGSIZE` (`SmithCoreTests`), and `cobble messages index-scan` paginates under a byte budget (including splitting oversized single Conversations) without exceeding 32 MiB (`CobbleMessagesTests` + `CobbleSemanticIndexTests`).
2. **Measured `SmithSQLite` cleanup & zero dead stubs:** `NotesImmutableConnection` is replaced by `SmithSQLitePolicy.immutable`, before/after latency + `EXPLAIN QUERY PLAN` measurements across all 6 Apple SQLite domains are recorded, and `git grep -n 'NotesImmutableConnection\|dryRun:' -- Sources/` returns zero matches.
3. **Messages & Photos Semantic Index freshness:** Messages scan honors Rule 7 warnings (withholding both `activeSourceIDs` and incremental `emptiedIDs`), macOS 27.2.1 unsends/edits/`schedule_type`/`was_detonated`, and emptied-Conversation pruning; Photos exposes `adjustmentTimestamp`, prunes emptied text entries, fixes `skippableStagingCodes` (keeping `export_failed` fatal), skips `degraded: true` thumbnails, and paginates bounded-size reads (`CobbleSemanticIndexTests`, `CobbleMessagesTests`, `CobblePhotosTests`).
4. **Live Schema v4 rebuild succeeds on real Mac data:** After signed reinstall (`scripts/install-macos.sh --with-tts --sign-identity "Cobblesmith Local Code Signing"`), `cobble search index rebuild` completes across all 5 domains with `schema_version = 4`, hybrid `cobble search` returns matching results, and `strings ~/.local/state/cobble/semantic-index.sqlite*` shows zero leaked plaintext query words.
5. **Full repo gate & public hygiene:** `swift build`, `swift test`, `swift test -c release`, `swift test --traits MLAudioTTS --filter CobbleAudioTTSTests`, and `swiftlint lint --strict` pass with 0 violations; public-repo hygiene grep across `Sources Tests skills docs AGENTS.md CODING_STANDARDS.md GLOSSARY.md` returns empty.
6. **Durable rules & architecture guide:** `AGENTS.md`, `CODING_STANDARDS.md`, `GLOSSARY.md`, `docs/redesign/architecture-pruning-charter.md`, and `docs/architecture.md` stay concise, accurate, and free of stale references.
7. **Native Apple TTS removal:** `git grep -n 'AppleSpeechSynthesisEngine\|--model apple' -- Sources Tests skills docs/adr docs/designs README.md CODING_STANDARDS.md` returns zero matches, and `cobble speak --model apple --out /tmp/x.wav "hi"` exits `2`.
