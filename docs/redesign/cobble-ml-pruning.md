# Local ML Runtime Pruning, Mach XPC Cutover, and Zero-Download Apple Core (`cobble-ml`)

- **Author:** justanothernon-dev
- **Status:** Proposed
- **Date:** 2026-12-09

---

## Overview

Cobblesmith's local ML, audio, and **Semantic Index** stack (`13,322` production lines across `7` targets — `5` ML library targets (`SmithMLContract` `3,272`, `CobbleSemanticIndex` `2,125`, `CobbleMLModels` `4,315`, `CobbleAudioRuntime` `811`, `CobbleModelListener` `1,379`), `1` ML executable (`cobble-ml` `564`), and `1` domain target (`CobbleVoiceMemos` `856`) — plus `2,334` CLI/bridge lines across eleven files in `Sources/cobble/` = `15,656` total production lines and `10,152` test lines across seven ML test targets at commit `a4853c9efae2`) currently connects two sibling executables (`cobble` and `cobble-ml`) over an OpenAI-shaped HTTP/1.1 **Model Listener** on `127.0.0.1:30000` (`Hummingbird`, `MultipartKit`, and the `SwiftNIO` server tree), surrounded by three diverging listener-vs-subprocess transports, a no-op `--kokoro-folded` option, and three `cobble-ml`-only internal library targets. Meanwhile, installs without `cobble-ml` or the opt-in `MLAudioTTS` trait have no built-in Apple text-to-speech (`cobble speak`) or lightweight classification (`cobble classify`), and `cobble search` ranks by dense vectors alone.

Using the domain terms in [GLOSSARY.md](../../GLOSSARY.md) and the shared rules in [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md) (Rules 1, 2, 6, 7, 8, 10, 11, and 12), this redesign splits local AI into two tiers while replacing HTTP with native macOS Mach XPC, collapsing internal ML targets, upgrading the **Semantic Index** to Schema v4 with keyed contentless FTS5, and fixing verified runtime bugs:

- **Tier 1 — Zero third-party-download Apple-native core inside `cobble` (pure MIT, zero `cobble-ml` required):** Upgrades `cobble transcribe --engine apple` (`SpeechTranscriber` with `--language` and direct original-asset input; offline runs use Apple's installed OS speech language asset), adds `cobble speak --model apple` (`AVSpeechSynthesizer` using macOS system voices), and adds `cobble classify --engine apple` (`FoundationModels` `SystemLanguageModel.default` with runtime `DynamicGenerationSchema` choices and image attachments for winner-only answers).
- **Tier 2 — Pruned `cobble-ml` runtime (`CobbleMLRuntime`) over native macOS Mach XPC:** Retires loopback HTTP on `127.0.0.1:30000` along with `Hummingbird`, `MultipartKit`, and **18** resolved packages (`36 -> 18` in `Package.resolved`); replaces them with a `MachServices` LaunchAgent (`dev.cobblesmith.model-listener`) authenticated mutually via `PeerCodeVerifier`'s signing policy and `xpc_connection_set_peer_code_signing_requirement`, sending media bytes in bounded chunks; collapses `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener` into one internal-only `CobbleMLRuntime` target (`6` ML targets -> `4`: `3` ML libraries `SmithMLContract`, `CobbleSemanticIndex`, `CobbleMLRuntime` + `1` executable `cobble-ml`, dropping 3 external `.library` products); moves `AppleSpeechTranscriptionEngine` and `AudioFormatEncoder` (with its DTOs) into `SmithMLContract`; upgrades `CobbleSemanticIndex` to Schema v4 (keyed contentless FTS5 + transactional posting replacement + Reciprocal Rank Fusion, `NLTokenizer` sentence chunking, `AsyncThrowingChannel` prefetch, `withSnapshot` + `forEachRow` zero-temp-sort streamed vector scoring, and Reminders `page.warnings` Charter Rule 7 guard); hardens `PhotosScoreStreamChild`; and fixes verified runtime, cache, EXIF, and tokenizer bugs.

### Reconciled Code-Cut Summary

| Area | Gross Cut (Prod) | New / Replacement (Prod) | Net Prod Delta | Notes |
| --- | ---: | ---: | ---: | --- |
| HTTP server (`CobbleModelListener`, 8 files) & HTTP client/transports (`ModelListenerClient`, `AudioListenerTransport`, wire half of `ClassifyBatchContract`, `MLBridge` routing) | `−2,040` | `+550` (Mach XPC server/client, admission/compute split, extracted `ListenerActivity`, unified XPC transports) | **`−1,490`** | Drops `hummingbird` & `multipart-kit` (**18** packages dropped from `Package.resolved`: `36 -> 18`) |
| Dead `--kokoro-folded`, `QueuedCancellation` (`56` lines) + `DiarizerBox`, `D3BatchClassifier` double decode, duplicate `SigLIP2Tokenizer`, `PagePrefetchChannel` (`67` lines), target glue (`CobbleMLModels.swift`, `CobbleSemanticIndex.swift`, duplicate logger, dead `WindowedTextEmbedder` wrappers, backend forwarding `l2Normalized`, `sqlObserver`) | `−385` | `+115` (serialized `StreamedDiarizer`, single-pass `D3BatchBackend.prepare`, `SigLIP2Tokenizer` wrapper, `AsyncThrowingChannel` prefetch) | **`−270`** | Retains `D3DynamicBucketRuntime` (`174` lines; live `+11.4 GB` RSS/bucket), shared `WindowedTextEmbedder.l2Normalized`, and 26-line compact WAV writer |
| Tier 1 zero-third-party-download Apple-native core (`AppleSpeechSynthesisEngine`, `AppleFoundationClassifyEngine`, `AppleSpeechTranscriptionEngine` `--language` & direct asset) | `0` | `+240` | **`+240`** | Zero third-party weights, `CoreML`, `FluidAudio`, or `MLAudioTTS` in `cobble` |
| Semantic Index Schema v4 (contentless FTS5 + transactional postings + `SemanticLexicalKey` + RRF + `NLTokenizer` + `withSnapshot`/`forEachRow` streamed scoring + Reminders `page.warnings` + media encoder revision tracking), `PhotosScoreStreamChild` hardening & verified runtime/cache/EXIF fixes | `−35` (v3 `ALTER` shim) | `+365` | **`+330`** | Leaves `.mail` untouched (`CobbleMail` removal PR) and Photos freshness untouched (End-of-Charter pass) |
| **Total** | **`−2,460`** | **`+1,270`** | **`−1,190`** *(est. `−1,050` to `−1,350`)* | **~`−750` to `−1,000` net test lines**; `6` ML targets (`5` libs + `1` exec) -> `4` (`3` libs + `1` exec; `CobbleVoiceMemos` unchanged) |

### Cross-PR Ordering & Ownership

This redesign lands **after the Core-first PR** ([cobble-calendar-phone-core-pruning.md](./cobble-calendar-phone-core-pruning.md), ADR 0018) and is authored as **five cumulative, independently compilable, green-tested slices** inside one cohesive PR:
- **Core-first PR owns:** Deleting `CobbleSchemas` (Charter Rule 12) and **Scope Tokens** (Charter Rule 11), keeping `PeerCodeVerifier.swift`, adding typed `MLBridge` subprocess output-overflow handling, and enabling Hardened Runtime (`--options runtime`) on local-certificate installs with zero personal-data entitlements on `cobble-ml`. This PR therefore touches **zero** `CobbleSchemas` or **Scope Token** files, preserves `MLBridge` output-overflow handling, and reuses `PeerCodeVerifier`'s existing policy.
- **This PR owns `PhotosScoreStreamChild.swift` hardening:** Matching [cobble-photos-pruning.md](./cobble-photos-pruning.md), Slice 5 adds a `120 s` per-batch reply timeout via `SmithCore.AsyncTimeout.withTimeout` and checks `.exited(code != 0)` on `closeAndDrain()` without tripping on `cobble`'s own `SIGTERM` shutdown.
- **Notes pruning PR ([cobble-notes-pruning.md](./cobble-notes-pruning.md)) owns:** `SmithVision` single-pass barcode extraction.
- **Mail removal PR ([cobble-maps-contacts-screen-mail-pruning.md](./cobble-maps-contacts-screen-mail-pruning.md)) owns:** Deleting `CobbleMail` and `.mail` from `SearchDomainKind` / `SearchHostSources`. This PR leaves `.mail` untouched.
- **End-of-charter pass owns:** Shared `SmithSQLite` cleanup/read-query tuning and Photos **Semantic Index** freshness/staging (`ZASSET.ZADJUSTMENTTIMESTAMP`, `skippableStagingCodes`, degraded thumbnails, `PHPhotoLibrary.currentChangeToken`). Coordinate rebuilding the **Semantic Index** once when that pass lands.

---

## Live Empirical Verification Summary (macOS 27.2.1 — Charter Rule 10)

Every load-bearing architectural decision in this document was verified live on macOS 27.2.1 (Apple Silicon, arm64; single-run latency measurements unless noted; in-process model times reported separately from IPC overhead):

| Probe | What Was Tested Live | Measured Result | Design Consequence |
| --- | --- | --- | --- |
| **1. Cold 1-Shot vs. Warm Model Latency & RSS** | Timed cold `cobble-ml` vs. warm **Model Listener** on cached models (synthetic 5 s WAV, 256×256 PNG, short text) and read resident RSS. | **EmbeddingGemma 2:** `3,831 ms` cold vs. `4.7 ms` warm model time (**`815×`**; `+295 MB` RSS). **Decision 3.0 mini:** `2,892 ms` (`E256`) / `7,784 ms` (`E640`) cold vs. `178 ms` warm (**`16×`–`44×`**; **`+11.4 GB` RSS** for one `E256` bucket). **Kokoro v3:** `1,033–1,297 ms` cold vs. `102 ms` warm (**`10×`–`13×`**). **Parakeet Ultra:** `248–272 ms` cold vs. `73 ms` warm (**`3.5×`**; `+66 MB` RSS). **Phonon 31m:** `296 ms` cold vs. `161 ms` warm. **SigLIP 2:** `912 ms` cold vs. `8.1–10.5 ms` `--stream`. | **Keep warm worker** (via Mach XPC); **keep `D3DynamicBucketRuntime`** (`174` lines) to prevent `22–34 GB` RAM retention; keep `--diarize` one-shot so long jobs never stall search embeds. |
| **2. Local-Cert Mach XPC, Payload Bounds & Peer Rejection** | Tested local self-signed Mach XPC LaunchAgent, anonymous endpoint echoes (`12 MiB` & `100 MiB`), and unsatisfiable peer requirements on client vs. server. | `SecCodeCopyDesignatedRequirement` returned `0` from `xpc_connection_set_peer_code_signing_requirement`. Cold Mach wake + async reply: `100.3 ms`; warm RTT + `100 KB`: `~20 ms`; `12,582,912` and `104,857,600` bytes echoed intact. Client-side requirement mismatch raised `XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT`; server-side mismatch delivered `XPC_ERROR_CONNECTION_INTERRUPTED` to the client without running server work. *(Core PR Probe 2 also measured `10 s` default launchd respawn / `1 s` with `ThrottleInterval = 0`, and non-Aqua SSH unavailability.)* | **Adopt C XPC `MachServices`** with chunked `Data` bytes, separate `3 s` readiness admission from compute deadlines, handle both rejection error codes explicitly, and fall back to one-shot pre-admission / SSH. |
| **3. Tier 1 Native Frameworks & `otool -L` Linkage** | Compiled standalone binaries importing `AVFAudio`, `Speech`, `FoundationModels`, and `NaturalLanguage`; checked macOS 27 SDK headers and `otool -L`. | `AVSpeechSynthesizer.write`: Siri Neural `Voice 4` `1.55 s` (`987 KB` WAV), Compact `Samantha` `0.68 s` (`406 KB` WAV). `SpeechTranscriber` direct `.m4a`: `265 ms`, 45 locales. `FoundationModels` `DynamicGenerationSchema(anyOf:)`: text `762 ms` (`shipping_alert`), image `782 ms` (`red_square`); macOS 27 SDK provides `LanguageModelError` (`.contextSizeExceeded`, `.guardrailViolation`, `.refusal`). `otool -L` confirmed **zero `CoreML.framework`** and **zero `Metal.framework`** linkage. | **Adopt Tier 1 `--model apple`, `--engine apple`, and direct-asset Apple Speech `--language`** inside `SmithMLContract` (`cobble`) using macOS 27 `LanguageModelError` without breaking `BinaryFrameworkLinkageTests`. |
| **4. `AVAudioFile` WAV Padding** | Wrote 4 and 24,000 Float32 samples to 16-bit 24 kHz WAV via `AVAudioFile`. | `AVAudioFile` inserted `4,052` bytes of `FLLR` 4 KB page-alignment padding (`4,104` vs. `52` bytes for 4 samples) and required a temp file. | **Keep the 26-line compact RIFF WAV writer** and move `AudioFormatEncoder` (plus its DTOs) into `SmithMLContract`. |
| **5. `FluidAudio` Strict-Local ASR & Streamed Diarizer** | Ran standalone SwiftPM probe against cached `parakeet-ultra` and `nemotron-3-diarization` on an 18.22 s two-voice WAV. | `AsrModels.loadLocal(from:version:.ultra)` loaded offline with zero `ModelHub` calls, threw `modelNotFound` on partial cache and `loadingFailed` on corrupt vocab. `Nemotron3Models.load(directory:)` failed on HF's split `monolithic/` layout. Streamed `Nemotron3Diarizer` (1 s slices) matched `processComplete` frame-for-frame (`1,823` frames, 3 identical segments, **`maxProbDiff = 0.00000000`**, `14.5 ms` warm) and reused without stale state after cancel + `reset()`. | **Use `AsrModels.loadLocal` for Parakeet offline**; keep `AudioModelLoader` serial lane for Nemotron 3, Kokoro v3, and Phonon 31m; **replace `QueuedCancellation` with serialized `StreamedDiarizer`**. |
| **6. `SigLIP2Tokenizer` Vocabulary Parity** | Loaded cached 34 MB SigLIP 2 `tokenizer.json` with `JSONSerialization` vs. byte-exact `TokenizerJSONReader`. | `JSONSerialization` dropped **67 real vocabulary tokens** (`255,933` vs. `256,000`) and remapped `\u{F900}` to `\u{8C48}`. Byte-exact `EmbeddingGemma2Tokenizer` matched 100% of English, accented, CJK, and emoji labels while preserving all `256,000` tokens. | **Replace `SigLIP2Tokenizer` with a thin wrapper over `EmbeddingGemma2Tokenizer.tokenize`** (no `<bos>`, preserving overlength error without silent truncation). |
| **7. Contentless FTS5, SQLite Query Plans, `NLTokenizer` & SwiftPM Graph** | Tested `fts5(..., content = '', contentless_delete = 1, detail = none, tokenize = 'ascii')` update/delete semantics, `EXPLAIN QUERY PLAN` for streamed vector reads, `NLTokenizer(unit: .sentence)`, and `swift package show-dependencies --format json`. | Contentless FTS5 re-`INSERT` on the same `rowid` left old tokens searchable until explicit `DELETE` + `INSERT` ran in the same transaction; item `AFTER DELETE` trigger cleaned FTS rows; `MATCH ''` failed on empty terms. `FROM index_items i CROSS JOIN index_vectors v ON v.item_key = i.item_key ... ORDER BY i.domain, i.account_scope, i.id` (scoped) and `ORDER BY i.id` (unscoped) both executed with **zero `USE TEMP B-TREE`**; `NLTokenizer` split mixed English + Japanese into exact 4 sentences; dropping `hummingbird` + `multipart-kit` removes **18 of 36** packages (`swift-async-algorithms` `1.1.7` is already resolved via `platform-imessage`). | **Adopt Schema v4 transactional delete+insert contentless FTS5 + `withSnapshot`/`forEachRow` zero-temp-sort cursor + `NLTokenizer` + `AsyncThrowingChannel` prefetch**, dropping 18 packages from `Package.resolved`. |

---

## The Problem

A two-round architecture audit and the seven live probes above exposed five concrete problems:

1. **Disproportionate HTTP transport and fallback bloat between two sibling executables:** `cobble` and `cobble-ml` are built from the same commit and run as the same user on one Mac, yet they speak HTTP/1.1 on `127.0.0.1:30000` over `Hummingbird`, `MultipartKit`, and 16 transitive `SwiftNIO` / HTTP packages, with a hand-built `ServerBootstrap`, multipart string builders, Host/Origin checks with zero caller identity verification, and three diverging listener-vs-subprocess transports (`EmbeddingsTransport`, `SpeechTransport`, `TranscriptionTransport`, plus `MLBridge` classify). Because HTTP `embed`, `speak`, and `transcribe` routes do not carry per-request `offline` (only `classify` does), offline embed/speak/transcribe runs bypass the warm listener.
2. **No zero-third-party-download Apple path for speech synthesis or lightweight classification, and incomplete Apple Speech:** Builds without `cobble-ml` or the copyleft `MLAudioTTS` trait fail `cobble speak` with `capability_not_built` despite macOS shipping `AVSpeechSynthesizer`. `cobble classify` requires downloading 7.9 GB of Decision 3.0 mini weights (and loading ~11.4 GB RAM per bucket) even when a caller only needs a winner-only choice that `FoundationModels` handles in `~762–782 ms`. `cobble transcribe` exposes no `--language` flag, the HTTP listener silently drops `language`, and `AppleSpeechTranscriptionEngine` wastes time staging a 16 kHz WAV when `AssetInputSequenceProvider` reads original assets directly.
3. **Dense-only Semantic Index misses exact identifiers and carries freshness and RAM bugs:** `cobble search` ranks by dense vectors alone (weak on order numbers, confirmation codes, and rare surnames) and splits long text mid-sentence by character count. During sync, `SearchHostSources` immediately projects `.results` on **Reminders** and discards `page.warnings` (violating Charter Rule 7 — fail closed on partial scans), `MediaIngestion` hides media encoder revisions behind the text model ID and reads every media key in the active space, and `SemanticVectorSpace.prefixHash` hashes a hand-typed literal rather than the actual formatters. During queries, `SemanticIndexDatabase.query` materializes every eligible vector row into RAM (`~307 MB` per 100k vectors) instead of streaming via `SmithSQLiteConnection.forEachRow`.
4. **Upstream misuse and verified runtime/cache defects:** Parakeet offline runs rely on the process-global `ModelHub.offlineMode` switch inside `AsrModels.downloadAndLoad` instead of strict-local `AsrModels.loadLocal`; `Nemotron3Diarizer` wraps blocking `processComplete` in `QueuedCancellation` (`56` lines) + `DiarizerBox` and double-decodes the audio file; `D3BatchClassifier` decodes images and tokenizes prompts twice; `SigLIP2Tokenizer` uses `JSONSerialization` and drops 67 vocabulary tokens; `ModelCacheManager` runs unlocked when `open`/`flock` fails, runs `prune()` unlocked, and downloads identical vision weights (`b022b2e9…`) three times; `AudioRuntimeCapabilities` reports partial ASR folders as cached and misses FluidAudio's TTS cache root; `EmbeddingGemma2MediaService` buffers whole recordings into RAM (`:120–125`); diarized ASR with missing word timestamps exports zero caption cues; D3, SigLIP 2, and the warm classify path ignore EXIF orientation; `PhotosScoreStreamChild` has no per-batch reply timeout and can ignore nonzero child exit after replies; `cobble ml status` spawns `cobble-ml status` twice; and `scripts/install-macos.sh` fails to migrate dormant LaunchAgent plists on upgrade.
5. **Internal target sprawl and dead options:** `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener` are only ever linked together into `cobble-ml`; `AppleSpeechTranscriptionEngine` lives inside `CobbleVoiceMemos` despite transcribing arbitrary audio files; and `--kokoro-folded` / `ml.kokoroFoldedGenerator` is plumbed through 26 references even though pinned `FluidAudio` `0.18.5` has no folded generator.

## Goals

- **Native Mach XPC Model Listener:** Replace HTTP (`127.0.0.1:30000`), `Hummingbird`, `MultipartKit`, and 16 transitive `SwiftNIO` / HTTP packages (`18` total packages dropped from `Package.resolved`) with a `MachServices` LaunchAgent (`dev.cobblesmith.model-listener`) using C XPC, mutual peer verification reusing `PeerCodeVerifier`'s policy (`xpc_connection_set_peer_code_signing_requirement`), chunked XPC data payloads (preserving existing JSON/image/500-item classify limits and 100 MB warm audio cap), separate `3 s` readiness admission vs. `600–3,600 s` compute deadlines, per-request `offline` over XPC (keeping `--diarize`, `> 100 MB` audio, `embed-media`, and `score-photos --stream` one-shot), single-layer `SerialExecutionLane` acquisition (zero double-acquire deadlock), and explicit installer upgrade handling across signed, ad-hoc, and no-ML installs.
- **Tier 1 zero-third-party-download Apple-native core in `SmithMLContract` (`cobble`):**
  - `cobble transcribe --engine apple`: Direct original-asset input (preserving both `FileTranscriptionEngine` methods, `prepareIfNeeded()`, and shared file/audio/duration pre-checks) plus `--language <bcp47>` (validated before FluidAudio handoff; valid on `--engine apple` only; usage error on `--engine fluid`).
  - `cobble speak --model apple`: Isolated `AVSpeechSynthesizer` synthesis directly in `cobble`, defaulting to macOS's system voice (`AVSpeechSynthesisVoice(language: nil)`) and resolving `--voice` by identifier or case-insensitive display name, encoding via shared `AudioFormatEncoder` (compact 26-line WAV; native Opus rates kept and unsupported rates resampled to 24 kHz for `.caf`).
  - `cobble classify --engine apple`: In-process `FoundationModels` (`SystemLanguageModel.default`, `DynamicGenerationSchema(anyOf:)`, `Attachment(imageURL:)`) with typed `ClassifyEngineKind`, optional `probability`/`probabilities`/`bucket`/`modelRevision`, sequential `--jsonl` / `--photo-id` execution, and a 3-row error map on macOS 27 `LanguageModelError` (`input_too_long`, `classification_refused`, `apple_foundation_model_unavailable`).
- **Hybrid zero-plaintext Semantic Index (Schema v4) & Charter Rule 7 freshness:** Validate `SemanticLexicalKey` under the sync lock before mutating/recreating the index; add `id INTEGER PRIMARY KEY` on `index_items` and keyed contentless `index_lexical_fts` with transactional delete+insert posting replacement, `AFTER DELETE` trigger, explicit delete in `deleteTextModality`, and `lexical_key_check`; stream vector scoring inside one `withSnapshot` transaction via `forEachRow` with proven zero-temp-B-tree query plans (`ORDER BY i.domain, i.account_scope, i.id` / `ORDER BY i.id`), single-item modality blob memory, empty-token bypass (`MATCH ''` avoided), and AND exact-word RRF (`k = 60`) preserving cosine `score`; `NLTokenizer(unit: .sentence)` chunking preserving header budgets and oversized-sentence/header-only/timed fallbacks; `AsyncThrowingChannel` + `.buffer(policy: .bounded(1))` prefetch with explicit producer/consumer fail-fast checks; Reminders `HostPage` envelope retaining `page.warnings` (Charter Rule 7); scoped `MediaIngestion` hash reads + encoder revisions in `SmithMLContract`; and derived `SemanticVectorSpace.prefixHash`.
- **Collapsed `CobbleMLRuntime` target & verified runtime fixes:** Collapse `CobbleMLModels` + `CobbleAudioRuntime` + `CobbleModelListener` into internal-only `CobbleMLRuntime` (with `package` logger/signposter); move `AppleSpeechTranscriptionEngine` and `AudioFormatEncoder` (with DTOs) into `SmithMLContract`; delete `--kokoro-folded` atomically in Slice 3; delete dead `WindowedTextEmbedder` wrappers, backend forwarding `l2Normalized`, and `sqlObserver` (keeping shared `WindowedTextEmbedder.l2Normalized`); fix Parakeet strict-local offline loading (`AsrModels.loadLocal`, retaining `AudioModelLoader` for Nemotron 3, Kokoro v3, and Phonon 31m), serialized `StreamedDiarizer` + diarized caption fallback, passive `AudioRuntimeCapabilities`, single-pass `D3BatchClassifier`, byte-exact `SigLIP2Tokenizer`, shared EXIF upright image decoding (across warm XPC, D3, and SigLIP 2), 10 s incremental windowed `EmbeddingGemma2MediaService`, `PhotosScoreStreamChild` timeout + exit hardening, fail-closed revision-path `ModelCacheManager` `flock` + async `prune()` + shared vision-weight deduplication, and single-spawn `cobble ml status`.
- **Cohesive docs, ADR 0017 & 5 cumulative green slices:** Author 5 cumulative, independently compilable, green-tested slices (after the Core-first PR) plus `docs/adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md` (amending [ADR 0013](../adr/0013-opt-in-ml-runtime-outside-permission-host.md) and `CODING_STANDARDS.md:32`), [GLOSSARY.md](../../GLOSSARY.md), [README.md](../../README.md), and **Shipped Skills** (`transcribe`, `search`).

## Non-Goals

- **No OpenAI-compatible HTTP server or loopback port `127.0.0.1:30000`:** Retiring the previously documented loopback HTTP routes (`docs/designs/cobble-ml-runtime.md:26,34,64–65,360–361`) is an intentional compatibility break authorized under Charter Rule 2; the **Model Listener** becomes strictly internal to Cobblesmith over Mach XPC.
- **No file-descriptor media passing or warm `--diarize` / `> 100 MB` audio:** Existing decoders expect URLs or bytes, 500-item batches exceed the 256-FD soft limit, and multi-minute diarized jobs would stall `cobble search` on the shared compute lane.
- **No new `cobble search --offline` CLI flag:** Offline bridge behavior is verified directly on `MLBridge.embedTexts(offline: true)` without adding a new CLI flag.
- **No `CobbleSchemas` or Scope Token edits (Charter Rules 11 & 12):** Both are deleted by the Core-first PR ahead of this PR.
- **No `ReminderRecord.lastModifiedDate` addition:** Edited **Reminders** already re-embed via `content_hash`; only the Charter Rule 7 `page.warnings` guard belongs here.
- **No `--language` on `--engine fluid`, no `--vocab` / memo-title biasing, and no unmeasured micro-optimizations (Charter Rule 8):** FluidAudio's language hint only filters Latin vs. Cyrillic; `--vocab` / memo titles, 1,000-float `vDSP` readout rewrites, and 3-attempt download retry loops lack measured need.
- **No `CobbleMail` / `.mail`, Photos Semantic Index `adjustmentTimestamp` / staging, `SmithVision` barcode, or shared `SmithSQLite` edits:** Each is owned by its respective domain PR or the End-of-Charter pass.
- **No replacing custom Core ML models, `D3DynamicBucketRuntime`, the 26-line WAV writer, `AudioModelLoader` for Nemotron 3 / Kokoro / Phonon, or the 4 one-shot mirror subcommands:** Each was empirically justified on macOS 27.2.1 (one-shot stdin unification is parked under Future Improvements).

## Open Questions

No architectural questions remain open. Live signed-install migration, rogue-peer rejection, non-Aqua SSH fallback, full-model numerical parity, and release+trait checks remain as implementation verification gates in the **Verification Plan** below.

## Critical User Journeys (CUJs)

### CUJ 1: Zero-Third-Party-Download Apple-Native Workflow Without `cobble-ml`
- **Given:** Only `cobble` is installed (no `cobble-ml`, no `MLAudioTTS` trait, zero third-party model downloads) on macOS 27.0+ (verified on 27.2.1) with Apple Intelligence and an Apple Speech language asset available.
- **When:** The caller runs `cobble transcribe --engine apple --language en-US clip.m4a`, `cobble speak --model apple --out reply.wav "Gate B12 is open."`, and `cobble classify --engine apple --schema choice --options '["receipt","invoice","note"]' --image photo.png`.
- **Then:** All three run in-process inside `cobble`: `SpeechTranscriber` runs file/asset pre-checks and `prepareIfNeeded()` and reads `clip.m4a` directly without WAV staging; `AVSpeechSynthesizer` runs inside one isolated session using macOS's system default voice (or `--voice <name-or-id>`) and writes a compact WAV or Opus CAF receipt (resampling unsupported Opus rates to 24 kHz); and `FoundationModels` constrains output via `DynamicGenerationSchema(anyOf:)` and emits `winner` and `engine: "apple"` (omitting `probability`, `probabilities`, `bucket`, and `modelRevision`).

### CUJ 2: Warm Mach XPC Model Listener With Admission Split, Mutual Pinning & Safe Fallbacks
- **Given:** Certificate-signed `cobble` and `cobble-ml` (sharing signing identifier `dev.cobblesmith.Cobblesmith`) are installed with `cobble ml listener install` (`MachServices: dev.cobblesmith.model-listener`).
- **When:** The caller runs `cobble search`, `cobble classify` (text or chunked 16-image batches), `cobble speak`, or plain `cobble transcribe` — including `--offline` — from a GUI session or an SSH session.
- **Then:** In a GUI session, `cobble` first completes a `3 s` authenticated readiness/commit ping (`health`) before starting the compute operation deadline (`600–3,600 s`), ensuring a healthy 7.8 s cold Decision 3.0 load is never abandoned or doubled. Both peers verify each other via `PeerCodeVerifier`'s signing policy (`xpc_connection_set_peer_code_signing_requirement`); media crosses as bounded XPC bytes; services acquire the single shared `SerialExecutionLane` once (`health` and 30 s bucket eviction stay outside); `--offline` runs warm without downloading or borrowing an online load; and mismatched commits return `ml_version_mismatch`. In non-Aqua SSH sessions, unloaded plists, ad-hoc installs, `--diarize`, or `> 100 MB` audio, `cobble` routes automatically to one-shot `cobble-ml`.

### CUJ 3: Hybrid Exact-Word + Meaning Search With Transactional FTS5 & Charter Rule 7 Freshness
- **Given:** Schema v4 `semantic-index.sqlite` holds **Messages**, **Reminders**, **Photos**, **Calendar Events**, **Voice Memos**, and **Contact Cards** chunked on `NLTokenizer` sentence boundaries (preserving header budgets and oversized/timed fallbacks) and indexed with keyed contentless FTS5 tokens (`CryptoKit` `HMAC<SHA256>`).
- **When:** A user edits a reminder, syncs while one **Reminders** store reports `page.warnings` (or while the Keychain is locked), upgrades an audio/vision encoder revision, and runs `cobble search "order 88412"`.
- **Then:** Locked Keychain aborts sync/upgrade *before* opening a mutating writer so any prior v3/v4 index survives untouched (auto-sync inside `cobble search` downgrades to a warning and searches dense-only); edited items atomically delete old FTS5 postings and insert new ones inside the same transaction so old terms stop matching; partial-warning **Reminders** scans retain the `HostPage` envelope and withhold `activeSourceIDs`; an encoder revision bump re-embeds only the affected media modality; `semantic-index.sqlite*` stores zero plaintext; `cobble search` streams vectors via `withSnapshot` + `forEachRow` with zero temp-B-tree sort and single-item blob RAM, combining cosine similarity with AND exact-word FTS5 hits via RRF (`k = 60`, keeping cosine `score`); deleting any item removes its FTS5 row automatically via trigger; and `--rerank` stays on Decision 3.0 mini `probabilities["yes"]`.

### CUJ 4: One-Shot Streamed Diarization, Hardened Photo Scoring & Strict-Local Offline Parakeet
- **Given:** Parakeet Ultra, Nemotron 3, Phonon 31m, Kokoro v3, and SigLIP 2 are cached locally on disk.
- **When:** The caller runs `cobble transcribe --diarize --offline long-meeting.m4a` (completing or canceling with `Ctrl-C`) or `cobble photos score --label "sunset"`.
- **Then:** Parakeet loads strictly via `AsrModels.loadLocal(from:version:.ultra)` with zero `ModelHub` calls (throwing `offline_model_unavailable` on missing/partial/corrupt cache); Nemotron 3, Kokoro v3, and Phonon 31m remain offline-guarded by `AudioModelLoader`; `StreamedDiarizer` processes fixed 1-second 16 kHz PCM slices synchronously from the single decode (`maxProbDiff == 0` vs. `processComplete`), cancels between slices with `defer { diarizer.reset() }`, and emits one duration-bounded unlabeled caption cue if word timestamps are absent; and `PhotosScoreStreamChild` enforces a `120 s` per-batch reply timeout and fails on unexpected nonzero child exit without tripping on `cobble`'s own `SIGTERM`.

### CUJ 5: Safe Model Cache, Passive Diagnostics, and Upgrade Migration
- **Given:** A host has an older `Sockets`-based `dev.cobblesmith.model-listener.plist` (loaded running, loaded idle, or unloaded) on a signed, ad-hoc, or no-ML install and upgrades via `scripts/install-macos.sh`.
- **When:** The installer runs and the caller invokes `cobble doctor`, `cobble ml status`, `cobble ml warm`, and `cobble ml prune`.
- **Then:** Signed upgrades refresh existing plists (`--plist-only` if unloaded; bootstrap if loaded or `--install-listener`), while ad-hoc and no-ML upgrades boot out and remove old HTTP plists without breaking one-shot operation; `cobble doctor` and `cobble ml listener status` stay passive via `launchctl print` without waking a dormant job; `cobble ml status` spawns `cobble-ml` once and reports only verified complete caches; and concurrent `warm` / `prune` runs share revision-path `flock` locks and fail closed (`model_cache_locked`) without deleting locked revisions.

### CUJ 6: Collapsed Target Graph With Preserved `cobble` Boundary & Release Verification
- **Given:** `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener` are collapsed into internal-only `CobbleMLRuntime`, `AppleSpeechTranscriptionEngine` and `AudioFormatEncoder` (plus DTOs) live in `SmithMLContract`, and `hummingbird` + `multipart-kit` are removed.
- **When:** `swift build`, `swift test`, `swift test -c release`, and `MLAudioTTS` debug + release builds/tests run (with executable and linkage tests targeting the active build configuration's product directory).
- **Then:** `cobble` and `Cobblesmith.app` link zero `CobbleMLRuntime`, `FluidAudio`, `CoreML`, `Metal`, `SwiftNIO`, `Hummingbird`, `MultipartKit`, or copyleft `MLAudioTTS` symbols; `TargetGraphBoundaryTests` and `BinaryFrameworkLinkageTests` verify the real release and trait binaries; and `Package.resolved` drops 18 packages (`36 -> 18`).

---

## Technical Plan (Architecture)

*(High-level decisions and data flow; exact Swift types, SQL DDL, file tables, and error mappings live exclusively in **Detailed Implementation Plan** below so the two halves never drift.)*

### High-Level Two-Tier Data Flow

```text
                       cobble <transcribe|speak|classify|search|photos score|ml>
                                                   │
     ┌─────────────────────────────────────────────┴────────────────────────────────────────────┐
     │ TIER 1 — In-Process Apple Frameworks (cobble; zero CoreML/FluidAudio/SwiftNIO/weights)   │
     │                                                                                          │
     │ • transcribe --engine apple  ─► AppleSpeechTranscriptionEngine (SmithMLContract)         │
     │     (direct AVURLAsset + prepareIfNeeded + shared pre-checks + --language)               │
     │ • speak --model apple        ─► AppleSpeechSynthesisEngine (SmithMLContract)             │
     │     (isolated AVSpeechSynthesizer -> shared AudioFormatEncoder WAV / Opus CAF)           │
     │ • classify --engine apple    ─► AppleFoundationClassifyEngine (SmithMLContract)          │
     │     (FoundationModels DynamicGenerationSchema + Attachment(imageURL:), winner-only)      │
     │ • memos                      ─► CobbleVoiceMemos (TSRP & memo staging only)              │
     │ • search / search index      ─► CobbleSemanticIndex (SQLite v4: withSnapshot + forEachRow│
     │     zero-temp-sort vectors + keyed contentless FTS5 AND-RRF + NLTokenizer + prefetch)    │
     └─────────────────────────────────────────────┬────────────────────────────────────────────┘
                                                   │
        MLBridge (signed GUI ─► Mach XPC: 3s readiness/commit ping, then compute deadline;
                  SSH / ad-hoc / dev / diarize / >100MB ─► 1-shot cobble-ml)
        • PeerCodeVerifier policy (shared dev.cobblesmith.Cobblesmith ID; both rejection paths)
        • Chunked XPC data bytes (16-image / 12 MiB / 500-text caps, 100 MB warm audio cap)
        • Passive doctor/status via launchctl print (never wakes dormant pid == nil jobs)
                                                   │
                                                   ▼
     ┌──────────────────────────────────────────────────────────────────────────────────────────┐
     │ TIER 2 — Opt-in cobble-ml Process (internal-only CobbleMLRuntime library target)         │
     │   Zero macOS privacy grants; Hardened Runtime with zero entitlements (Core-first PR)     │
     │                                                                                          │
     │ • MachServices LaunchAgent: dev.cobblesmith.model-listener (configurable idle, Throttle=0)│
     │     XPC ops: health | embed | classify | speak | transcribe (all honoring offline)       │
     │     Services acquire one injected SerialExecutionLane once; health/eviction outside lane │
     │ • One-shot subcommands (uninstalled/dev/ad-hoc/SSH, --diarize, >100MB, embed-media,      │
     │     hardened score-photos --stream, warm, prune, status)                                 │
     │ • Models & Runtime:                                                                      │
     │     - EmbeddingGemma 2 (text + 10s incremental audio + vision; 4.7 ms warm, 295 MB RSS)  │
     │     - Decision 3.0 mini (D3DynamicBucketRuntime kept: 1 idle/kind, 5m unload; 11.4 GB)   │
     │     - SigLIP 2 (byte-exact unified Gemma tokenizer + shared EXIF upright decode)         │
     │     - FluidAudio Parakeet Ultra (AsrModels.loadLocal offline)                            │
     │     - FluidAudio Nemotron 3 (serialized StreamedDiarizer; maxDiff 0.0; caption fallback) │
     │     - Opt-in MLAudioTTS: Phonon 31m + Kokoro v3 (AudioModelLoader offline guard)         │
     └──────────────────────────────────────────────────────────────────────────────────────────┘
```

### 1. Native Mach XPC Model Listener & Unified Routing

- **Why Mach XPC with bounded byte payloads:** Replaces 1,379 lines of `Hummingbird` / `MultipartKit` / `SwiftNIO` server code and ~660 lines of HTTP client/multipart code with a compact C XPC Mach service (`dev.cobblesmith.model-listener`), dropping 18 packages from `Package.resolved`. Sending audio and image payloads as bounded XPC `Data` (keeping 16-image / 12 MiB image chunks, JSON payload limits, 500-item text batch caps, and the 100 MB audio cap) preserves every existing decoder, regular-file guard, and size guard without risking macOS's 256-FD soft limit.
- **Identity & trust boundary:** Reuses `PeerCodeVerifier`'s signing policy via a typed `PeerSigningPolicyResolution` (`.signed(requirement:)` / `.adHocOrUnsigned`, throwing on Security errors rather than misclassifying them as ad-hoc) to call `xpc_connection_set_peer_code_signing_requirement` on both client and server (`libxpc` validates the kernel-supplied audit token inside the receiving process). Client-side rejection surfaces `XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT` (mapped to `listener_peer_untrusted` before generic invalidation); server-side rejection drops the peer before dispatching work and surfaces `XPC_ERROR_CONNECTION_INTERRUPTED` to the client. Pinning relies on `cobble` and `cobble-ml` sharing one certificate and signing identifier (`dev.cobblesmith.Cobblesmith`); ad-hoc installs refuse `cobble ml listener install` (`listener_signing_required`) and run one-shot.
- **Admission split, single-layer lane & cold offline safety:** Before dispatching compute, the client runs a lightweight `3 s` authenticated readiness/commit `health` check (covering `ThrottleInterval = 0` respawn); once admitted, the compute operation runs under its full operation deadline (`600–3,600 s`) with zero fallback to one-shot on timeout, preventing duplicate 11.4 GB model loads. `ModelListenerXPCServer` injects one shared `SerialExecutionLane` into `TextEmbeddingService`, `ListenerClassifier`, and `LiveListenerAudio` — those services already acquire the lane internally, so the XPC dispatcher does **not** re-acquire it (avoiding deadlock), while `health` and 30-second D3 bucket eviction run outside the lane. `TextEmbeddingService` threads `offline: Bool` into cold cache loading (`CoalescedLoad` keyed by `offline`) so cold offline requests never download or borrow an in-flight online load.
- **Upgrade migration:** `scripts/install-macos.sh` runs one consolidated listener action across `(signed | ad-hoc | no-ML) × (loaded-running | loaded-idle | unloaded)` so signed upgrades migrate dormant and active HTTP plists to `MachServices`, while ad-hoc and no-ML upgrades retire old HTTP plists without breaking one-shot execution.

### 2. Tier 1 Zero-Third-Party-Download Apple-Native Core (`SmithMLContract`)

- **Boundary rule update (ADR 0017 & `CODING_STANDARDS.md:32`):** Clarifies ADR 0013's "zero ML in `cobble`" rule to its actual security boundary: *no third-party model weights, `CoreML`, `FluidAudio`, `SwiftNIO`, or copyleft `MLAudioTTS` resources link into `cobble` or the **Permission Host**; Apple OS system frameworks (`Speech`, `Vision`, `AVSpeechSynthesizer`, `FoundationModels`, `NaturalLanguage`) are permitted.* Live `otool -L` confirmed zero `CoreML.framework` or `Metal.framework` linkage.
- **Three Tier 1 capabilities:**
  1. `AppleSpeechTranscriptionEngine` moves from `CobbleVoiceMemos` to `SmithMLContract`, retains both `FileTranscriptionEngine` entry points while using direct `AVURLAsset` input (running shared existence/audio/duration pre-checks and `prepareIfNeeded()` first, caching prepared locales by resolved `Locale`), adds `--language <bcp47>` validated before FluidAudio handoff (usage error on `--engine fluid`), and owns Apple start-offset timestamp shifting without double-shifting warm worker output.
  2. `AppleSpeechSynthesisEngine` adds `cobble speak --model apple` using one isolated `AVSpeechSynthesizer` session (copying PCM samples inside `toBufferCallback`, converting multi-channel buffers to mono Float32, and resolving once across terminal buffer / cancel / 30 s watchdog), defaulting to macOS's system voice (`AVSpeechSynthesisVoice(language: nil)`) plus `--voice` lookup, and sharing `AudioFormatEncoder` (moved with `SynthesizedPCM`/`EncodedAudioPayload` to `SmithMLContract`, keeping supported Opus rates `{8, 12, 16, 24, 48} kHz` and resampling unsupported rates like `22.05 kHz` to `24 kHz` for `.caf`).
  3. `AppleFoundationClassifyEngine` adds `cobble classify --engine apple` (`cobble`-only flag) via macOS 27 `FoundationModels` (`SystemLanguageModel.default`, `DynamicGenerationSchema(anyOf:)`, `Attachment(imageURL:)`, `LanguageModelError`), returning winner-only results (`probability`/`probabilities`/`bucket`/`modelRevision` omitted) while `cobble search --rerank` continues requiring Decision 3.0 mini.

### 3. Hybrid Zero-Plaintext Semantic Index (Schema v4) & Charter Rule 7 Freshness

- **Key preflight & transactional Schema v4 postings:** Under the sync lock, `SemanticIndexSyncService` resolves and validates `SemanticLexicalKey` *before* opening a mutating writer or recreating a v3 index, so a locked Keychain never wipes an existing v3/v4 database. Schema v4 preserves every v3 column and index (`media_hash BLOB`, `content_hash BLOB`, `text_complete` default `0`), adds `id INTEGER PRIMARY KEY` on `index_items` joined 1:1 with contentless `index_lexical_fts`, replaces FTS postings atomically (`DELETE` + conditional `INSERT` by stable `id`) inside the same text/vector transaction (preserving existing postings when the write guard retains complete text), attaches an `AFTER DELETE ON index_items` trigger, explicitly deletes FTS rows in `deleteTextModality`, and drops the v3 `ALTER TABLE` shim (updating both callers).
- **Zero-temp-sort streamed scoring & keyed AND RRF:** Inside one `SmithSQLiteDatabase.withSnapshot` transaction, `SemanticIndexQueryService` runs the narrow FTS5 lookup into `Set<Int64>` (skipped when query produces zero tokens because `MATCH ''` fails, or when FTS is disabled) and streams vectors via `SmithSQLiteConnection.forEachRow` using proven zero-temp-B-tree plans (`ORDER BY i.domain, i.account_scope, i.id` per requested scope, or `ORDER BY i.id` unscoped). Live blob RAM stays bounded to one item's modality group (`<= 9 KB`); existing pooled normalized cosine, Messages dated slices, and deterministic tie-breaks stay intact; RRF (`k = 60`) reorders only while JSON `score` remains cosine similarity.
- **Chunking, prefetch & freshness:** `SemanticDocumentChunker.chunkTextRecord` applies `NLTokenizer(unit: .sentence)` within existing body/header budgets (keeping the existing splitter for oversized sentences and tokenizer-empty/header-only inputs, and keeping timed segments unchanged); `SemanticIndexSyncService` replaces 67-line `PagePrefetchChannel` with `AsyncThrowingChannel` + `.buffer(policy: .bounded(1))` plus explicit producer-error checks before embedding and before committing each page and mutual task cancellation; `SearchHostSources` retains the Reminders `HostPage` envelope so non-empty `page.warnings` withholds `activeSourceIDs` (Charter Rule 7); `MediaIngestion` scopes hash lookups to candidate keys and tracks audio/vision revisions from `SmithMLContract`; and `SemanticVectorSpace.prefixHash` derives byte-for-byte from `formatDocument` and `formatQuery`.

### 4. Collapsed `CobbleMLRuntime` Target & Verified Runtime Fixes

- **One internal-only ML library target:** Merges `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener` into internal-only `CobbleMLRuntime` (linked exclusively by `cobble-ml` and ML test targets, exposing a `package` logger/signposter and dropping 3 external `.library` products), deleting `--kokoro-folded` atomically in Slice 3, dead `WindowedTextEmbedder` wrappers (`embed`/`planWindows`/`PooledResult`), redundant backend forwarding `l2Normalized`, and `sqlObserver` (keeping shared `WindowedTextEmbedder.l2Normalized`).
- **Targeted proven fixes only (Charter Rule 8):** Switches Parakeet offline loading to `AsrModels.loadLocal(from:version:.ultra)` (retaining `AudioModelLoader` for Nemotron 3, Kokoro v3, and Phonon 31m); replaces `QueuedCancellation` + `DiarizerBox` with serialized `StreamedDiarizer` plus a duration-bounded unlabeled caption fallback cue; fixes passive `AudioRuntimeCapabilities` file checks; eliminates duplicate decode/tokenize in `D3BatchClassifier` using EXIF-oriented metadata dimensions; unifies `SigLIP2Tokenizer` over `EmbeddingGemma2Tokenizer.tokenize` (preserving overlength error); shares `UprightImageLoader` across warm XPC byte decode (Slice 2), D3, and SigLIP 2 (Slice 5); moves `EmbeddingGemma2MediaService` to incremental 10-second PCM windows preserving `< 0.5 s` tail discard; hardens `PhotosScoreStreamChild` with a `120 s` reply timeout and nonzero exit check; keys `ModelCacheManager` `flock` by revision path for both prepare and async `prune()` (locking candidates before deleting so lock failure leaves cache untouched) with pass-scoped vision-weight (`b022b2e9…`) deduplication; and stops `cobble ml status` from spawning `cobble-ml` twice.

---

## Alternatives Considered

### Alternative A: Delete the Warm Model Listener Completely (One-Shot Only)
- **Pros:** Removes the entire warm service (~1,500+ lines) and leaves zero LaunchAgents.
- **Cons:** Live benchmarks measured `3,831 ms` cold vs. `4.7 ms` warm for EmbeddingGemma 2 (`815×`), `2,892–7,784 ms` vs. `178 ms` for Decision 3.0 mini (`16×`–`44×`), and `1,033–1,297 ms` vs. `102 ms` for Kokoro v3 (`10×`–`13×`). Every interactive `cobble search` and `cobble classify` would stall for 3–8 seconds.
- **Reason for Rejection:** Warm model residency is necessary for interactive latency; Mach XPC captures the dependency and code pruning while keeping warm speed.

### Alternative B: Keep HTTP/1.1 on `127.0.0.1:30000` (or Shrink onto Hummingbird `Application` + Unix Socket)
- **Pros:** Retains documented OpenAI-shaped HTTP routes (`POST /v1/*`) and non-Aqua SSH localhost reachability.
- **Cons:** Keeps `Hummingbird`, `MultipartKit`, and 16 transitive `SwiftNIO` / HTTP packages, keeps multipart/HTTP parsing layers, and provides no caller code-signing verification.
- **Reason for Rejection:** Retiring loopback HTTP removes 18 resolved packages (`36 -> 18`) and adds mutual code-signing verification while falling back to one-shot over SSH; Charter Rule 2 authorizes retiring those internal/loopback routes.

### Alternative C: Use Swift `XPCPeerRequirement.isFromSameTeam` or `NSXPCConnection.setCodeSigningRequirement`
- **Pros:** Higher-level Swift or Objective-C XPC APIs.
- **Cons:** `XPCPeerRequirement.isFromSameTeam` requires an Apple Team ID (unavailable on local self-signed certificates). `NSXPCConnection.setCodeSigningRequirement` accepts requirement strings, but requires Objective-C `@objc` protocols, `NSSecureCoding` wrapper classes, and separate reply-block plumbing for raw `Data` audio/image payloads rather than direct `Codable` JSON + raw `Data` dictionaries.
- **Reason for Rejection:** C XPC (`xpc_connection_create_mach_service` + `xpc_connection_set_peer_code_signing_requirement`) supports local self-signed certs and Developer ID identically with thin `Codable` JSON + `Data` helpers and zero Objective-C bridging ceremony.

### Alternative D: Pass Media Over XPC as File Descriptors (`xpc_dictionary_set_fd`)
- **Pros:** Avoids copying audio/image bytes through XPC messages and removes the 100 MB warm audio cap.
- **Cons:** Every audio and image decoder expects a file URL or bytes, `cobble-ml` cannot reopen protected paths without privacy grants, and removing 16-image batch chunking while allowing 500-item batches exceeds macOS's 256 open-file soft limit (`launchctl limit maxfiles`).
- **Reason for Rejection:** Sending chunked `Data` bytes reuses existing decoders and size/regular-file guards with zero FD-limit or FD-leak hazards.

### Alternative E: Replace Custom Core ML Models With Built-in Apple Frameworks
- **Pros:** Eliminates downloading custom weights.
- **Cons:** `NLEmbedding` is text-only (breaks multimodal search); `CoreSpotlight` stores plaintext (breaks zero-plaintext **Semantic Index**); Vision uses a fixed taxonomy (breaks custom-label SigLIP 2 **Label Scores**); and `FoundationModels` exposes no probabilities (breaks `ClassifyResult.probabilities` and `search --rerank`).
- **Reason for Rejection:** Cannot preserve existing multimodal search, calibrated classification, or custom photo scoring; Apple frameworks serve as Tier 1 zero-third-party-download engines instead.

### Alternative F: Plaintext FTS5 or OR / Bigram Lexical Fusion
- **Pros:** Plaintext FTS5 supports native snippet highlighting and prefix queries; OR/bigram fusion matches partial multi-word queries.
- **Cons:** Plaintext FTS5 violates the **Semantic Index**'s zero-plaintext privacy guarantee; OR matching boosts noisy hits on common words and bigrams roughly double FTS index size without a motivating scenario.
- **Reason for Rejection:** Keyed contentless FTS5 with single-word AND matching keeps zero plaintext on disk, halves index size, and lifts exact ID/code matches without regressing meaning-only queries.

### Alternative G: Delete `D3DynamicBucketRuntime`, Swap WAV Writer to `AVAudioFile`, or Keep 6 Separate ML Targets
- **Pros:** Fewer lines in D3 (`174`) or WAV (`26`), or no `Package.swift` target rename.
- **Cons:** Live RSS measured `+11.4 GB` per loaded Decision 3.0 bucket; live probes measured `4,052` bytes of `FLLR` padding per `AVAudioFile` WAV; and keeping three `cobble-ml`-only targets (`CobbleMLModels`, `CobbleAudioRuntime`, `CobbleModelListener`) maintains dead module walls with zero runtime isolation gain.
- **Reason for Rejection:** Live measurements justified keeping D3 bucket eviction and the 26-line WAV writer while collapsing the three `cobble-ml`-only libraries into internal-only `CobbleMLRuntime` (`6` ML targets -> `4`).

---

## Risks & Mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Non-Aqua SSH session or unloaded plist cannot reach `gui/<uid>` `MachServices` | Pre-admission XPC connection invalidates before readiness reply | `ModelListenerXPCClient` treats pre-admission invalidation or `3 s` readiness timeout as unreachable and routes automatically to one-shot `cobble-ml`; live verification tests SSH fallback explicitly. |
| `launchd` throttles rapid respawn after crash-on-start, or slow cold model load exceeds 3 s | Either client stalls 10 s or prematurely spawns a duplicate 11.4 GB process | Plist sets `ThrottleInterval = 0` (~1 s floor). Readiness `health` ping carries the `3 s` admission gate; compute starts only after admission and uses its full `600–3,600 s` deadline with **no** fallback on compute timeout. |
| Login Keychain locked or recreated during `cobble search` / `sync` / v3->v4 upgrade | Contentless FTS5 key unavailable or mismatched; naive upgrade could wipe v3 DB | Resolve and validate `SemanticLexicalKey` under the sync lock **before** opening a mutating writer or recreating v3->v4. Locked Keychain fails explicit `sync` untouched; auto-sync in `cobble search` downgrades to warning + dense search; mismatch disables FTS5 and warns to run `rebuild`. |
| Deterministic HMAC tokens reveal per-token frequency across indexed items | An offline reader of `semantic-index.sqlite` can observe repeated opaque hashes | Accepted trade-off matching Cobblesmith's existing `0600` FileVault posture: zero plaintext is stored, tokens are keyed in the login Keychain, and readable items hydrate live through the **Permission Host**. |
| Apple Intelligence disabled, hardware ineligible, or guardrail refusal on `classify --engine apple` | `--engine apple` call fails | Catch macOS 27 `LanguageModelError`: `.contextSizeExceeded` -> `input_too_long`; `.guardrailViolation`/`.refusal` -> `classification_refused`; other model availability/runtime failures -> `apple_foundation_model_unavailable` (naming `--engine d3`). Cancellation and input-prep errors propagate directly. |
| Cross-PR merge order with Core-first PR (`ADR 0018`) and End-of-Charter Photos freshness pass | Conflicts in `Package.swift` / `install-macos.sh` or multiple **Semantic Index** rebuilds | PR lands strictly after Core-first PR (zero `CobbleSchemas`/Scope Token edits, preserves `MLBridge` output-overflow path); five cumulative green slices revert in reverse dependency order (`5 -> 1`); coordinate rebuild with End-of-Charter freshness pass. |
| Concurrent mixed-size Decision 3.0 requests or long jobs on warm listener | RAM spike (~22.8 GB), deadlock, or search stalls | Services acquire one injected `SerialExecutionLane` once (no double-acquire in XPC server), `D3DynamicBucketRuntime` evicts idle peers before loading and after 5 idle minutes, and `--diarize` / `> 100 MB` audio run one-shot. |
| Regression after local install or v4 -> v3 downgrade | Broken `cobble-ml`, plist mismatch, or orphan v4 `index_lexical_fts` table on v3 rollback | Roll back via `git revert`, reinstall via `scripts/install-macos.sh --no-link-skills --with-tts --install-listener --sign-identity "Cobblesmith Local Code Signing"` (re-syncs the plist), delete `semantic-index.sqlite*` (or restore backup, since v3 `recreate()` does not drop `index_lexical_fts`), and run `cobble search index rebuild` (add `--include-media` to restore existing audio/image coverage). |

---

## Intentional Contract Changes

All contract changes are authorized by Charter Rule 2 (single-consumer internal Swift modules and contract/ADR simplification) and land together with updated ADRs, tests, and **Shipped Skills**:

| # | Contract Area | Before | After |
| --- | --- | --- | --- |
| 1 | **Model Listener** transport & routes | Loopback HTTP/1.1 on `127.0.0.1:30000` (`POST /v1/embeddings`, `/v1/audio/*`, `/v1/classify`, `GET /v1/models`, `GET /health`), `COBBLE_ML_LISTENER_URL`, `serve --port`, `serve --socket-activated` | Intentional compatibility break retiring loopback HTTP routes: internal native Mach XPC (`MachServices: dev.cobblesmith.model-listener`), `cobble-ml serve [--idle-timeout <duration>]`, `PeerCodeVerifier` signing requirement, chunked XPC data bytes (16-image / 12 MiB / 500-text classify limits, 100 MB warm audio cap); port 30000, `COBBLE_ML_LISTENER_URL`, `--port`, and `--socket-activated` removed |
| 2 | Ad-hoc install listener behavior | Wrote loopback HTTP plist on ad-hoc installs | Ad-hoc installs refuse `cobble ml listener install` with typed `listener_signing_required`; `install-macos.sh` retires any old HTTP plist on ad-hoc/no-ML upgrades and runs one-shot automatically |
| 3 | `cobble ml listener` & `cobble doctor` `ml.listener` | Managed `Sockets` HTTP plist on `127.0.0.1:30000` | Manages `MachServices` XPC plist (`ThrottleInterval = 0`); passive `launchctl print` status never wakes dormant (`pid == nil`) jobs and pings XPC `health` only when `pid` is live (qualifying the narrow exit race) |
| 4 | `cobble speak --kokoro-folded` & `ml.kokoroFoldedGenerator` | Accepted flag & config key (logged warning, silent no-op) | CLI flag removed atomically in Slice 3; legacy `ml.kokoroFoldedGenerator` key in `config.json` ignored without error |
| 5 | `cobble speak --model` | `phonon31m`, `kokoro-v3` (requires `cobble-ml` + `MLAudioTTS`) | Adds `apple` (`AVSpeechSynthesizer` in `cobble`, system default voice + `--voice`, compact WAV or Opus CAF resampling unsupported rates to 24 kHz); `phonon31m` stays default |
| 6 | `cobble transcribe --language` | No CLI flag; HTTP listener accepted and dropped `language` | Adds `--language <bcp47>` valid on `--engine apple` only (validated before FluidAudio handoff; usage error on `--engine fluid`) |
| 7 | `cobble classify --engine` & output shape | Decision 3.0 mini only (`probability` optional; `probabilities`, `bucket`, `modelRevision` present on D3) | Adds `--engine <d3\|apple>` on `cobble` only (default `d3`); adds `engine: ClassifyEngineKind?` on `ClassifyResult` and `ClassifyBatchResultItem`; `probabilities`, `bucket`, and `modelRevision` become optional (omitted on `--engine apple`) |
| 8 | **Semantic Index** schema & retrieval | Schema `v3`, dense-only vectors, character-window chunking | Schema `v4`, dense (`withSnapshot` + `forEachRow` zero-temp-sort cursor) + keyed contentless FTS5 (transactional delete+insert postings, AND single-word tokens, Reciprocal Rank Fusion `k = 60` reordering only; JSON `score` remains cosine), `NLTokenizer` sentence chunking preserving header/oversized/timed fallbacks |
| 9 | Internal SwiftPM targets & ADR 0013 boundary | `6` ML targets (`SmithMLContract`, `CobbleSemanticIndex`, `CobbleMLModels`, `CobbleAudioRuntime`, `CobbleModelListener`, `cobble-ml`); `AppleSpeechTranscriptionEngine` in `CobbleVoiceMemos`; ADR 0013 said "link zero ML" | `4` ML targets (`SmithMLContract`, `CobbleSemanticIndex`, internal-only `CobbleMLRuntime` with no external `.library` product, `cobble-ml`); `AppleSpeechTranscriptionEngine` & `AudioFormatEncoder` (plus DTOs) in `SmithMLContract`; `hummingbird` & `multipart-kit` removed (`36 -> 18` packages); ADR 0017 clarifies "no third-party weights, Core ML, FluidAudio, or SwiftNIO in `cobble`; Apple OS frameworks allowed" |

---

## Non-Functional Requirements

- **Security & Privacy:** `cobble` and `Cobblesmith.app` link zero `CobbleMLRuntime`, `FluidAudio`, `CoreML`, `Metal`, `SwiftNIO`, `Hummingbird`, `MultipartKit`, or copyleft `MLAudioTTS` symbols (verified by `TargetGraphBoundaryTests` and `BinaryFrameworkLinkageTests` against active debug, release, and `MLAudioTTS` product directories). `cobble-ml` holds zero macOS privacy grants and runs with Hardened Runtime and zero entitlements (set by the Core-first PR). Mach XPC applies `PeerCodeVerifier`'s signing policy via `xpc_connection_set_peer_code_signing_requirement` on both sides. `cobble` opens local files after protected-root checks and sends bounded bytes to the warm listener (one-shot `cobble-ml` still receives staged/caller paths as today). `semantic-index.sqlite` stays `0600` zero-plaintext with a Keychain-stored HMAC key (`kSecUseAuthenticationUIFail`).
- **Performance & Latency:** Warm XPC round-trip is `~20 ms` (`100 KB` payload) / `100.3 ms` cold Mach wake, plus in-process model time (`~4.7 ms` EmbeddingGemma 2, `~178 ms` D3 `E256`, `~73 ms` Parakeet Ultra, `~102 ms` Kokoro v3). Tier 1 native calls measure `265 ms` (direct `.m4a` Apple Speech), `0.68–1.55 s` (`AVSpeechSynthesizer`), and `762–782 ms` (`FoundationModels` text/image). Zero-temp-sort `withSnapshot` + `forEachRow` SQLite ranking bounds live blob RAM to one item's modality group (`<= 9 KB`), `EmbeddingGemma2MediaService` streams incremental 10-second PCM windows, and `D3DynamicBucketRuntime` caps idle buckets at 1 per kind (~11.4 GB RAM/bucket).
- **macOS Compatibility:** Targets macOS 27.0+ (`Package.swift` floor; live probes executed on macOS 27.2.1). Certificate-signed installs (local self-signed or Developer ID) run warm Mach XPC; ad-hoc installs, dev `.build` binaries, and non-Aqua SSH sessions run one-shot `cobble-ml`.

## Additional Resources

- [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md)
- [Calendar, Phone, and Shared Core Pruning (Core-first PR)](./cobble-calendar-phone-core-pruning.md)
- [Reminders Single-Backend Write Cutover and Domain Pruning](./cobble-reminders-pruning.md)
- [Photos Pruning](./cobble-photos-pruning.md)
- [Notes Pruning](./cobble-notes-pruning.md)
- [GLOSSARY.md](../../GLOSSARY.md)
- [CODING_STANDARDS.md](../../CODING_STANDARDS.md)
- [ADR 0013 (partially superseded by ADR 0017)](../adr/0013-opt-in-ml-runtime-outside-permission-host.md)
- [skills/transcribe/SKILL.md](../../skills/transcribe/SKILL.md)
- [skills/search/SKILL.md](../../skills/search/SKILL.md)

## Future Improvements

- **Unified stdin JSON for one-shot `cobble-ml`:** Replace the four remaining one-shot CLI mirror subcommands (`~220` lines) with the same JSON request structs used by Mach XPC if standalone `cobble-ml <verb>` CLI invocation is later retired.
- **Apple Mail removal coordination:** When `CobbleMail` is removed in its own PR, remove `.mail` from `SearchDomainKind` and `SearchHostSources+Domains.swift`.
- **Upstream `FluidAudio` local Nemotron 3, Kokoro & Phonon loaders:** If a future `FluidAudio` release adds public local-only loaders for `Nemotron3Models` (split `monolithic/` layout), Kokoro voice packs, and Phonon 31m without relying on `ModelHub.offlineMode`, remove the remaining `AudioModelLoader` serial lane.

---

## Numbered Acceptance Scenarios

1. **Mach XPC round-trip, admission/compute split, single-layer lane, commit checks & mutual pinning (automated anonymous endpoint; manual live LaunchAgent/rogue/SSH):** Over an in-process anonymous XPC endpoint, `ModelListenerXPCClient` and `ModelListenerXPCServer` round-trip `health`, `embed` (with `offline`), `classify` (enforcing `16`-image / `12 MiB` / JSON / `500`-text bounds, `imageIndex` validation, regular-file guards, and item vs. shared errors), `speak` (raw audio data + metadata), and plain `transcribe` (`<= 100 MB` audio data, `Codable` `RawTranscriptionOutput` round-tripping words & segments, with `offline`); a `3 s` authenticated `health` admission ping precedes compute so a `> 3 s` healthy compute op succeeds without fallback; services acquire the single injected `SerialExecutionLane` once without deadlocking while `health` and 30 s bucket eviction run outside it; cold offline `embed` never downloads or borrows an in-flight online load; every reply checks `commit` (`ml_version_mismatch` on skew); peer disconnect cancels both queued and running tasks; client-side unsatisfiable requirement raises `listener_peer_untrusted` without fallback; and server-side unsatisfiable requirement drops the peer without dispatching server work.
2. **XPC failure truth table, unified routing, passive diagnostics & installer matrix:** `MLBridge` routes `embed`, `classify`, `speak`, and plain `transcribe` (including `--offline` and memo/voicemail callers) over XPC on signed GUI installs, preserves Core-first's typed output-overflow path, keeps `--diarize`, `> 100 MB` audio, `embed-media`, and `score-photos --stream` one-shot, falls back to one-shot pre-admission (unloaded plist / SSH / `3 s` readiness timeout) or on `capability_not_built`, retries once within operation deadline on post-admission `XPC_ERROR_CONNECTION_INTERRUPTED` (then throws `ml_listener_unreachable` `retrySafe: true`), never falls back after an admitted operation times out, refuses `ml listener install` on ad-hoc installs (`listener_signing_required`), keeps `cobble doctor` / `ml listener status` passive via `launchctl print` (never waking `pid == nil` jobs), spawns `cobble-ml` once in `cobble ml status`, preserves `ServeMLCommand` `--idle-timeout` and bounded drain, and `scripts/install-macos.sh` handles all `(signed | ad-hoc | no-ML) × (loaded-running | loaded-idle | unloaded)` upgrade states (tested via shell stub + `ModelListenerLaunchAgent`'s injected `launchctl` callback).
3. **Tier 1 Apple Speech (`--engine apple`):** `cobble transcribe --engine apple --language <bcp47>` validates `--language` before FluidAudio handoff (rejecting `--language` with `--engine fluid` via `usageError`, exit `2`), threads `language` through both `TranscriptionService` configs, runs shared file/audio/duration pre-checks and `prepareIfNeeded()` (caching prepared locales by resolved `Locale`) on both `FileTranscriptionEngine` entry points, reads original assets directly without WAV staging, shifts Apple timestamps by nonzero start offset without double-shifting warm worker output, avoids spurious spaces in CJK/punctuation joins, and works with zero `cobble-ml` installed (using installed Apple language assets offline).
4. **Tier 1 Apple TTS (`--model apple`) & atomic `--kokoro-folded` removal:** `cobble speak --model apple` runs in-process inside `cobble` via an isolated `AVSpeechSynthesizer` session (zero `cobble-ml`, zero `MLAudioTTS`), copies samples inside the callback, converts multi-channel buffers to mono Float32, resolves once across terminal buffer / cancel / `30 s` watchdog, defaults to `AVSpeechSynthesisVoice(language: nil)` and resolves `--voice` by identifier or case-insensitive display name (`voice_not_found` listing installed voices on mismatch), encodes compact 44-byte WAV (guarding all 3 `UInt32` overflow sites) or Opus CAF (keeping `{8, 12, 16, 24, 48} kHz` and resampling unsupported rates to `24 kHz`) inside shared `AudioFormatEncoder`, refuses protected roots, rejects `.apple` on `cobble-ml` and the warm listener, removes `--kokoro-folded` atomically in Slice 3, and ignores legacy `ml.kokoroFoldedGenerator` in `config.json`.
5. **Tier 1 Apple Classification (`--engine apple`):** `cobble classify --engine apple` (flag on `cobble` only; rejected on `cobble-ml`) runs in-process via macOS 27 `FoundationModels` (`DynamicGenerationSchema(anyOf:)` with option descriptions in prompt instructions, `Attachment(imageURL:)` for `--image`/`--photo-id`), executes `--jsonl`/`--photo-id` sequentially with per-item errors and exit `5` on partial failure, emits `winner` and `engine: "apple"` (omitting `probability`, `probabilities`, `bucket`, `modelRevision`), maps macOS 27 `LanguageModelError` cases via the 3-row map (`contextSizeExceeded` -> `input_too_long`, `guardrailViolation`/`refusal` -> `classification_refused`, other model availability/runtime errors -> `apple_foundation_model_unavailable`) while letting cancellation and input-prep errors propagate untouched, and leaves `cobble search --rerank` strictly on Decision 3.0 mini.
6. **Strict-local Parakeet offline loading:** `FluidAudioTranscriptionEngine` loads Parakeet Ultra offline via `AsrModels.loadLocal(from:version:.ultra)` with zero `ModelHub` calls, returns `offline_model_unavailable` on missing/partial/corrupt caches, and retains `AudioModelLoader` serial isolation for Nemotron 3, Kokoro v3, and Phonon 31m so all cached models run offline with zero downloads.
7. **Streamed `Nemotron3Diarizer` parity, cancellation & caption fallback:** `StreamedDiarizer` feeds fixed 1-second 16 kHz PCM slices synchronously through `appendAudio` / `processBufferedAudio` / `finishStream`, matches `processComplete` (`maxProbDiff == 0` on fixture parity), cancels between slices with `defer { diarizer.reset() }`, and emits one duration-bounded unlabeled caption segment when diarized ASR returns text with empty word timings.
8. **Schema v4 Keychain preflight, transactional contentless FTS5, trigger cleanup & zero-temp-sort RRF:** Under the sync lock, `SemanticLexicalKey` resolves and validates `lexical_key_check` *before* opening a mutating writer or recreating v3 -> v4 (so locked Keychain leaves an existing v3/v4 index completely intact while auto-sync inside `cobble search` warns and searches dense-only); Schema v4 preserves all v3 columns/indexes (`media_hash`, `content_hash` BLOB, `text_complete` default `0`), adds `id INTEGER PRIMARY KEY` on `index_items`, replaces postings atomically (`DELETE` + `INSERT` by stable `id`) inside the text/vector transaction (so edited items stop matching old terms, empty text clears postings, and preserved complete text retains postings), cleans up FTS rows across all delete paths via `AFTER DELETE` trigger + `deleteTextModality` + `recreate()` drop, folds diacritics/width via `MailBodyTokens` rules, stores zero plaintext in `semantic-index.sqlite*`, runs inside one `withSnapshot` transaction via `forEachRow` with verified zero-temp-B-tree plans (`ORDER BY i.domain, i.account_scope, i.id` scoped; `ORDER BY i.id` unscoped) and single-item blob RAM, skips FTS5 on empty-token queries (`MATCH ''` avoided), applies identical scope/time-window/`vector_space_id` predicates, preserves pooled cosine + Messages dated slices + deterministic tie-break, reorders via RRF (`k = 60`) while keeping JSON `score` as cosine similarity, and leaves meaning-only queries unchanged when FTS returns 0 hits.
9. **`NLTokenizer` sentence chunking, fail-fast `AsyncThrowingChannel` prefetch & scoped media hashes:** `SemanticDocumentChunker.chunkTextRecord` packs whole `NLTokenizer(unit: .sentence)` sentences within existing body/header budgets (keeping the existing character-window splitter for oversized sentences and tokenizer-empty inputs, preserving header-only fallback, and keeping timed segments unchanged); `SemanticIndexSyncService` pipelines reads and embedding via `AsyncThrowingChannel` + `.buffer(policy: .bounded(1))` with producer-error flag checked before embedding and before saving each page, mutual sibling-task cancellation on either side's failure, intact prior committed batches, and deferred cursor/active-ID publication on incomplete slices; and `MediaIngestion` scopes hash lookups to candidate keys.
10. **Charter Rule 7 Reminders envelope guard, media encoder versioning & pinned `prefixHash`:** Reminders sync retains `HostPage` (`SearchHostSources+Domains.swift:40–46`), upserts returned reminders, and withholds `activeSourceIDs` whenever `page.warnings` is non-empty; `MediaIngestion` reads exact pinned audio/vision encoder revisions from `SmithMLContract` (`EmbeddingGemma2MediaRevisions`) and re-embeds only the affected media modality on revision bump while preserving shared text `vector_space_id`; and `SemanticVectorSpace.prefixHash` derives from `formatDocument(title: "<title-or-none>", text: "")` and `formatQuery("")` matching a pinned golden digest.
11. **Decision 3.0 bucket protection, single-pass batch prep, byte-exact SigLIP tokenizer, EXIF, windowed media & `PhotosScoreStreamChild`:** `D3DynamicBucketRuntime` keeps lazy coalesced loading, active leases, 1-idle-bucket-per-kind cap, and 5-minute idle unloading; `D3BatchClassifier` prepares EXIF-oriented dimensions and tokens once via `D3BatchBackend.prepare` (preserving order and per-line errors); `SigLIP2Tokenizer` wraps `EmbeddingGemma2Tokenizer.tokenize` (no `<bos>`, preserving existing overlength error and all `256,000` tokens); SigLIP rejects text/image dimension mismatches; shared `UprightImageLoader` covers warm XPC byte decode, D3, and SigLIP 2; `EmbeddingGemma2MediaService` decodes/converts incremental 10-second PCM windows preserving `< 0.5 s` tail discard and cancellation; `PhotosScoreStreamChild` enforces a `120 s` per-batch reply timeout and fails on unexpected nonzero child exit without tripping on `cobble`'s own `SIGTERM`; and numeric parity fixtures cover D3 and SigLIP 2 tokenizers and preprocessors.
12. **Fail-closed revision-path cache locks, vision-weight deduplication, accurate passive audio cache & offline bridge:** `ModelCacheManager` keys `open`/`flock` by revision directory path across both `prepare` and async `prune()` (locking candidate revisions before deleting so lock failures throw `model_cache_locked` leaving cache untouched) and retains the shared Decision 3.0 vision source blob (`b022b2e9…`) across one prepare pass before cleanup; `AudioRuntimeCapabilities.cachedModels` performs passive file-presence checks for Parakeet, Nemotron 3, Phonon 31m, and Kokoro v3; and production `MLBridge.embedTexts(offline: true)` tests prove cached offline embeds succeed and uncached offline embeds fail without downloading.
13. **Collapsed target graph, zero-ML/NIO/CoreML linkage boundary & real release+trait tests:** `Package.swift` drops `hummingbird` and `multipart-kit` (`36 -> 18` packages in `Package.resolved`), collapses `CobbleMLModels` + `CobbleAudioRuntime` + `CobbleModelListener` into internal-only `CobbleMLRuntime` (`6` ML targets -> `4`, dropping 3 external `.library` products), moves `AppleSpeechTranscriptionEngine` and `AudioFormatEncoder` (with DTOs) into `SmithMLContract`, updates `.github/workflows/ci.yml` and `THIRD_PARTY_NOTICES.md`, keeps `ClassifyPhotoIDTests.swift` in `CobbleSemanticIndexTests`, passes the active SwiftPM product directory into executable and linkage tests so debug, release, and `MLAudioTTS` release gates verify the actual built artifacts (`TargetGraphBoundaryTests` and `BinaryFrameworkLinkageTests`), verifies zero live stale HTTP/Kokoro symbols across `Sources/` and `Tests/` (explicitly exempting the negative legacy `"kokoroFoldedGenerator"` config test fixture), and passes debug, release, and `MLAudioTTS` debug + release test commands.
14. **Cohesive ADR 0017, coding standards, glossary & Shipped Skills:** `docs/adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md` is created, [ADR 0013](../adr/0013-opt-in-ml-runtime-outside-permission-host.md) records the superseded clauses, and `CODING_STANDARDS.md:32`, `GLOSSARY.md`, `README.md`, `docs/designs/cli-contract.md`, `docs/designs/cobble-ml-runtime.md`, `docs/designs/semantic-index-pass-2.md`, `skills/transcribe/SKILL.md`, and `skills/search/SKILL.md` match all 9 Intentional Contract Changes.

---

## Detailed Implementation Plan

This PR lands **after the Core-first PR** (`ADR 0018`, which removes `CobbleSchemas` and **Scope Tokens**) as **five cumulative, independently compilable, green-tested slices** inside one cohesive PR. Every slice passes `swift build --build-tests && swift test` (plus `--traits MLAudioTTS` where noted) on its own commit; reverting rolls back in reverse dependency order (`Slice 5 -> Slice 1`).

### Interface Contracts

#### 1. Native Mach XPC Wire, Server, Failure & Installer Contract (`Sources/SmithCore/PeerCodeVerifier.swift`, `Sources/SmithMLContract/ModelListenerXPC*.swift`, `Sources/CobbleMLRuntime/Listener/ModelListenerXPCServer.swift`)

```swift
// Sources/SmithCore/PeerCodeVerifier.swift
public enum PeerSigningPolicyResolution: Sendable, Equatable {
    case signed(requirement: String)
    case adHocOrUnsigned
}
extension LivePeerCodeVerifier {
    // Throws on Security framework errors (never treats an error as confirmed ad-hoc).
    public static func xpcPeerSigningPolicy() throws -> PeerSigningPolicyResolution
}

// Sources/SmithMLContract/ModelListenerXPCContract.swift
public enum ModelListenerXPC {
    public static let serviceName = MLRuntimePaths.listenerLabel // "dev.cobblesmith.model-listener"
    public static let defaultIdleTimeout = "15m"
    public static let readinessTimeout: Duration = .seconds(3)   // health/admission gate
    public static let maxAudioBytes = 104_857_600                // 100 MB; larger audio routes one-shot
    public static let maxClassifyBatchImages = 16                // existing chunk limit
    public static let maxClassifyBatchBytes = 12 * 1024 * 1024   // 12 MiB image bytes per chunk
    public static let maxClassifyTextOnlyItems = 500             // preserved text-only batch cap
    // XPC dictionary wire keys:
    //   Request: "op" (UTF-8 String), "payload" (UTF-8 JSON Data),
    //            optional "audio" (raw Data), optional "images" (xpc_array of xpc_data)
    //   Reply:   "payload" (UTF-8 JSON Data of ListenerReplyEnvelope<Body>),
    //            optional "audio" (raw encoded WAV/CAF Data for speak)
    public static let opKey = "op"
    public static let payloadKey = "payload"
    public static let audioKey = "audio"
    public static let imagesKey = "images"
}

public enum ModelListenerOperation: String, Codable, Sendable {
    case health, embed, classify, speak, transcribe
}

public struct ListenerEmbedRequest: Codable, Sendable, Equatable {
    public let texts: [String]
    public let offline: Bool
}
public struct ListenerClassifyItemRequest: Codable, Sendable, Equatable {
    public let id: String?
    public let kind: ClassifySchemaKind
    public let optionKeys: [String]
    public let optionDescriptions: [String: String]?
    public let question: String?
    public let text: String
    public let imageIndex: Int? // validated in 0 ..< images.count; rejected on out-of-bounds
}
public struct ListenerClassifyRequest: Codable, Sendable, Equatable {
    public let items: [ListenerClassifyItemRequest]
    public let offline: Bool
}
public struct ListenerSpeakRequest: Codable, Sendable, Equatable {
    public let text: String
    public let model: SpeechModelID // Slice 2 keeps phonon31m/kokoroV3; Slice 3 adds .apple (rejected by server)
    public let voice: String?
    public let format: SpeechAudioContainerFormat
    public let offline: Bool
    // Slice 2 retains `kokoroFolded: Bool` so Slice 2 stays green; Slice 3 deletes it atomically.
}
public struct ListenerTranscribeRequest: Codable, Sendable, Equatable {
    public let filenameHint: String
    public let offline: Bool
}

// Reply envelope: `body` and `error` are mutually exclusive (exactly one non-nil).
public struct ListenerReplyEnvelope<Body: Codable & Sendable>: Codable, Sendable {
    public let commit: String // checked on EVERY reply -> ml_version_mismatch on skew
    public let body: Body?
    public let error: ListenerWireError?
}
public struct ListenerWireError: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let exitCode: Int32
    public let remediation: String?
    public let retrySafe: Bool?
    public let retryAfterSeconds: Int? // preserved for model_compiling backoff
}
public struct ListenerHealth: Codable, Sendable, Equatable {
    public struct LoadedModel: Codable, Sendable, Equatable {
        public let id: String
        public let computeUnits: String
        public let idleSeconds: Int
    }
    public let status: String // "ok"
    public let version: String
    public let commit: String
    public let pid: Int32
    public let uptimeSeconds: Int
    public let residentBytes: UInt64
    public let idleSecondsRemaining: Int
    public let traits: [String]
    public let compilingModels: [String]
    public let loadedModels: [LoadedModel]
}
public struct ListenerSpeakReply: Codable, Sendable, Equatable {
    public let format: SpeechAudioContainerFormat
    public let model: SpeechModelID
    public let voice: String
    public let durationSeconds: Double
}
// Sources/SmithMLContract/TranscriptionModels.swift:
// Add Codable conformance to RawTranscriptionOutput (and its TranscriptWord / TranscriptSegment payloads)
// in Slice 2 so transcribe replies round-trip losslessly.
// Operation reply Body types:
//   health     -> ListenerHealth
//   embed      -> EmbeddedTextBatch
//   classify   -> [ClassifyBatchResultItem]
//   speak      -> ListenerSpeakReply (+ XPC key "audio" raw Data)
//   transcribe -> RawTranscriptionOutput

// Production server entry point (Sources/CobbleMLRuntime/Listener/ModelListenerXPCServer.swift):
public final class ModelListenerXPCServer: @unchecked Sendable {
    // Production MachServices entry point (composes internal services sharing ONE SerialExecutionLane):
    package static func live(
        serviceName: String = ModelListenerXPC.serviceName,
        idleTimeout: Duration = .seconds(900)
    ) throws -> ModelListenerXPCServer

    // Internal DI initializer for in-process anonymous endpoint tests (@testable import CobbleMLRuntime):
    // Anonymous listener created via xpc_connection_create(nil, queue); client connects via
    // xpc_connection_create_from_endpoint(xpc_endpoint_create(listener)).
    internal init(
        listener: xpc_connection_t,
        peerRequirement: String?,
        idleTimeout: Duration,
        embeddings: TextEmbeddingService,
        classifier: ListenerClassifier,
        audio: LiveListenerAudio,
        activity: ListenerActivity
    )
    package func run() async throws
    // Services (embeddings, classifier, audio) already acquire their shared injected SerialExecutionLane;
    // the XPC server NEVER re-acquires the lane around them (zero deadlock). Health & 30s eviction bypass it.
    // Peer disconnect cancels both queued and running Task handles registered under that peer connection.
}
```

**XPC Client Failure, Admission vs. Compute & Peer-Pinning Truth Table:**

| Phase & Condition | Client Action | Deadline / Retry |
| --- | --- | --- |
| **Policy setup:** `xpcPeerSigningPolicy()` throws Security error or `xpc_connection_set_peer_code_signing_requirement != 0` | Fail closed with typed `listener_peer_untrusted` on production Mach connections (never conflate with ad-hoc) | No retry |
| **Policy setup:** Confirmed `.adHocOrUnsigned` | `cobble ml listener install` throws `listener_signing_required`; `MLBridge` routes directly to one-shot | N/A |
| **Client-side peer mismatch:** `XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT` (checked *before* generic invalidation) | Fail closed with `listener_peer_untrusted` — **never** fall back to one-shot | No retry |
| **Pre-admission readiness (`health` ping):** `XPC_ERROR_CONNECTION_INVALID` or `3 s` readiness timeout (unloaded plist, `--plist-only`, non-Aqua SSH, slow respawn) | Fall back to one-shot `cobble-ml` (no compute started on listener) | `3 s` readiness gate |
| **Server-side peer mismatch:** Accepted peer rejected by server requirement -> client receives `XPC_ERROR_CONNECTION_INTERRUPTED` (server dispatches zero work) | Retry once; if still interrupted, throw `ml_listener_unreachable` (`retrySafe: true`) | 1 retry |
| **Post-admission compute:** `XPC_ERROR_CONNECTION_INTERRUPTED` (idle-exit race or memory-pressure kill) | Re-admit and retry compute once within remaining operation deadline; if retry fails, throw `ml_listener_unreachable` (`retrySafe: true`) | 1 retry bounded by op deadline |
| **Post-admission compute:** Operation deadline expires (`embed`/`classify`/`speak`: `600 s`; `transcribe`: `3,600 s`) | Cancel XPC connection and throw timeout error — **never** fall back to one-shot (avoids doubling 11.4 GB loads) | No fallback |
| **Any reply:** `commit != SmithCore.buildCommit` | Throw `ml_version_mismatch` — **never** fall back | No retry |
| **Any reply:** `error.code == "capability_not_built"` (e.g. `speak` without `MLAudioTTS`) | Fall back to one-shot `cobble-ml` (preserving existing `SpeechTransport` behavior) | No retry |
| **Any reply:** `error.code == "model_compiling"` | Sleep `error.retryAfterSeconds` (bounded by remaining operation deadline) and retry | Bounded by op deadline |

**Installer Upgrade Matrix (`scripts/install-macos.sh`, consolidated for both default upgrade and `--install-listener`):**

| Build / Signing Mode | Loaded Running or Loaded Idle | Unloaded (existing plist) | No existing plist |
| --- | --- | --- | --- |
| **Signed + `install_ml == 1`** | Run `cobble ml listener install` (refreshes `MachServices` plist & re-bootstraps) | Default: `cobble ml listener install --plist-only` (refreshes dormant plist without waking); with `--install-listener`: `cobble ml listener install` | Default: no-op; with `--install-listener`: `cobble ml listener install` |
| **Ad-hoc (`--sign-identity -`) + `install_ml == 1`** | Bootout & remove old HTTP/Mach plist; print notice that ad-hoc runs one-shot (exit 0 unless `--install-listener` was explicitly passed, which surfaces `listener_signing_required`) | Remove old plist; print notice | Default: no-op; `--install-listener`: fails with `listener_signing_required` |
| **`install_ml == 0` (`--no-ml`)** | Bootout & remove old plist | Remove old plist | No-op |

*(Any failed bootout or bootstrap prints the exact installed binary path, plist state, and remediation command and exits nonzero.)*

#### 2. Tier 1 Apple-Native & Shared Encoder Contracts (`Sources/SmithMLContract/`)

```swift
// Sources/SmithMLContract/SpeakContract.swift (Slice 3)
public enum SpeechModelID: String, Codable, Sendable, CaseIterable, ExpressibleByArgument {
    case apple
    case phonon31m
    case kokoroV3 = "kokoro-v3"
    public static let standard = SpeechModelID.phonon31m
}
// Removed atomically in Slice 3: `kokoroFolded` from SpeakRequest, SpeakContractOptions,
// ListenerSpeakRequest, LiveListenerAudio, SpeakCommand, SpeakMLCommand, SpeechSynthesisService.
// Legacy `ml.kokoroFoldedGenerator` key in `config.json` ignored without error.

// Sources/SmithMLContract/AudioFormatEncoder.swift (moved intact with SynthesizedPCM & EncodedAudioPayload in Slice 1)
public enum AudioFormatEncoder {
    public static func encode(_ pcm: SynthesizedPCM, format rawFormat: String) throws -> EncodedAudioPayload
    // Keeps native Opus rates {8, 12, 16, 24, 48} kHz untouched; resamples unsupported rates
    // (e.g., 22.05 kHz) to 24_000 Hz via AVAudioConverter for .caf.
    // Guards UInt32 overflow on sampleRate * 2, samples.count * 2, and 36 + dataBytes.
}

// Sources/SmithMLContract/ClassifyContract.swift (Slice 3)
public enum ClassifyEngineKind: String, Codable, Sendable, CaseIterable, ExpressibleByArgument {
    case d3, apple
}
public struct ClassifyResult: Codable, Sendable, Equatable {
    public let kind: ClassifySchemaKind
    public let engine: ClassifyEngineKind?
    public let winner: String?
    public let probability: Double?             // already optional; nil for apple
    public let probabilities: [String: Double]? // nil for apple
    public let bucket: String?                  // nil for apple
    public let modelRevision: String?           // nil for apple
}
// ClassifyBatchResultItem also gains optional `engine: ClassifyEngineKind?`.
// `--engine` flag is defined ONLY on `Sources/cobble/ClassifyCommand.swift` (rejected on `cobble-ml`).

// Sources/SmithMLContract/TranscriptionEngine.swift (Slice 3)
public struct EngineConfiguration: Sendable, Equatable {
    public let offline: Bool
    public let diarize: Bool
    public let language: String? // validated before FluidAudio handoff; valid on --engine apple only

    public init(offline: Bool = false, diarize: Bool = false, language: String? = nil) {
        self.offline = offline; self.diarize = diarize; self.language = language
    }
}

// Sources/SmithMLContract/EmbeddingGemma2MediaRevisions.swift (Slice 4; read by both CobbleSemanticIndex & ModelManifest)
public enum EmbeddingGemma2MediaRevisions {
    public static let audioRevision = "c0fefd0ab4c1140ab35fb582ddbe51b4f93205e1"
    public static let visionRevision = "f9d567d5f36c0a98773cdba26034b8185a353834"
}

// Tier 1 in-process Apple engines (zero CoreML / FluidAudio / MLAudioTTS):
// 1. AppleSpeechTranscriptionEngine: FileTranscriptionEngine
//    Retains both staged and direct original-asset entry points; caches prepared locales by resolved Locale;
//    TranscriptionService runs shared file/audio/duration pre-checks + prepareIfNeeded() before direct decode
//    and passes language into both EngineConfiguration construction sites (TranscriptionService.swift:40,77).
//    AppleSpeechTranscriptionEngine shifts timestamps by asset start offset; warm XPC worker output is not re-shifted.
//
// 2. AppleSpeechSynthesisEngine
//    Confines non-Sendable AVSpeechSynthesizer + AVSpeechUtterance to one isolated owner (serial queue / actor);
//    copies Int16/Float32 PCM samples inside toBufferCallback (downmixing multi-channel to mono Float32);
//    resolves continuation exactly once on terminal empty buffer, cancellation (stopSpeaking(.immediate)),
//    or 30 s watchdog; defaults to AVSpeechSynthesisVoice(language: nil); resolves --voice by id or
//    case-insensitive name; encodes via shared AudioFormatEncoder (preserving protected-root refusal).
//
// 3. AppleFoundationClassifyEngine
//    Uses macOS 27 FoundationModels SystemLanguageModel.default, DynamicGenerationSchema(name: "Choice",
//    anyOf: optionKeys) with option descriptions in prompt instructions, and Attachment(imageURL:).
//    Maps LanguageModelError: .contextSizeExceeded -> input_too_long; .guardrailViolation / .refusal ->
//    classification_refused; other availability/runtime failures -> apple_foundation_model_unavailable.
//    CancellationError and input/image-prep SmithErrors propagate untouched.
```

#### 3. Hybrid Semantic Index Schema v4 Delta, Key Preflight & Zero-Temp-Sort Streamed Fusion (`Sources/CobbleSemanticIndex/`)

Diff against the live v3 schema (`Sources/CobbleSemanticIndex/SemanticIndexDatabase.swift:287-301` — all v3 columns, types, defaults, and secondary indexes preserved):

```sql
-- SemanticIndexDatabase.schemaVersion = "4" (drops ensureTextCompletenessColumn() v3 ALTER shim)
CREATE TABLE IF NOT EXISTS index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS index_items (
    id INTEGER PRIMARY KEY,                 -- NEW explicit stable rowid alias (survives VACUUM)
    item_key TEXT UNIQUE NOT NULL,          -- preserved unique key (was PRIMARY KEY)
    domain TEXT NOT NULL, account_scope TEXT NOT NULL,
    source_id TEXT NOT NULL, chunk_id TEXT NOT NULL DEFAULT '', span_start INTEGER, span_end INTEGER,
    updated_at INTEGER NOT NULL, content_hash BLOB NOT NULL, media_hash BLOB,
    text_complete INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_index_items_domain_account ON index_items(domain, account_scope);
CREATE INDEX IF NOT EXISTS idx_index_items_domain_source ON index_items(domain, account_scope, source_id);
CREATE TABLE IF NOT EXISTS index_vectors (
    item_key TEXT NOT NULL REFERENCES index_items(item_key) ON DELETE CASCADE,
    vector_space_id TEXT NOT NULL, modality TEXT NOT NULL DEFAULT 'text', vec_768 BLOB NOT NULL,
    PRIMARY KEY (item_key, vector_space_id, modality)
);
CREATE VIRTUAL TABLE IF NOT EXISTS index_lexical_fts USING fts5(
    tokens, content = '', contentless_delete = 1, detail = none, tokenize = 'ascii'
);
CREATE TRIGGER IF NOT EXISTS trg_index_items_delete_fts AFTER DELETE ON index_items BEGIN
    DELETE FROM index_lexical_fts WHERE rowid = old.id;
END;
```

- **Key preflight & tokenization (`SemanticLexicalKey.swift`):** 32-byte random key in login Keychain (`dev.cobblesmith.semantic-index`, `kSecUseAuthenticationUIFail`, using `MailBodyIndexKey.swift:67-96` create/duplicate-race pattern; service tests inject a key-provider closure; CLI fixture env var `COBBLE_SEARCH_TEST_INDEX_KEY` requires *both* resolved alternate `HOME` and resolved index path outside real home, matching `MailBodyIndexKey.swift:32-50`). Under the sync lock, validate `SemanticLexicalKey` against `index_meta.lexical_key_check` (`HMAC(key, 0x00 || "cobblesmith-semantic-index-v4")`) **before** opening a mutating writer or triggering v3 -> v4 recreation:
  - First-use / intentional `rebuild`: create/load key and stamp `lexical_key_check`.
  - Locked Keychain (`errSecInteractionNotAllowed`): abort explicit `sync` / v3->v4 upgrade untouched (prior index survives); auto-sync inside `cobble search` catches, warns, and queries dense-only.
  - Missing/mismatched key against existing `lexical_key_check`: disable FTS5 on reads with warning to run `rebuild`; fail explicit `sync` with rebuild remediation.
  - Ports diacritic/case/width folding and split rules from `MailBodyTokens.swift:83-89`, hashing distinct single-word tokens via domain-tagged `HMAC<SHA256>` (`0x01 || token` -> `"t<16 hex>"`, no bigrams).
- **Transactional FTS5 posting replacement (`SemanticIndexSyncPage.swift`):** Inside the same SQLite write transaction that publishes an item's text and vector (`:67-100`), resolve the stable `index_items.id`, execute `DELETE FROM index_lexical_fts WHERE rowid = ?`, and when the token set is non-empty execute `INSERT INTO index_lexical_fts(rowid, tokens) VALUES (?, ?)`. Clearing text clears postings; when the existing write guard preserves an already-complete (`text_complete = 1`) text record, existing FTS5 postings are preserved untouched.
- **Zero-temp-sort streamed retrieval & RRF (`SemanticIndexQueryService.swift`):** Opens one read snapshot via **`SmithSQLiteDatabase.withSnapshot`** and streams rows via **`SmithSQLiteConnection.forEachRow`**:
  1. **Step A (skipped if 0 lexical tokens or FTS disabled — avoids SQLite `MATCH ''` error):** `SELECT rowid FROM index_lexical_fts WHERE index_lexical_fts MATCH ?` -> lightweight `Set<Int64>`.
  2. **Step B (same snapshot, proven zero `USE TEMP B-TREE` via `EXPLAIN QUERY PLAN`):**
     - Scoped (per `(domain, account_scope)` or `domain` tuple in `SemanticIndexScope`): `SELECT i.id, i.item_key, i.domain, i.account_scope, i.source_id, i.chunk_id, i.span_start, i.span_end, i.updated_at, v.modality, v.vec_768 FROM index_items i CROSS JOIN index_vectors v ON v.item_key = i.item_key WHERE i.domain = ? [AND i.account_scope = ?] AND v.vector_space_id = ? [AND time filters] ORDER BY i.domain, i.account_scope, i.id` (`SEARCH i USING INDEX idx_index_items_domain_account` -> `SEARCH v USING INDEX sqlite_autoindex_index_vectors_1`).
     - Unscoped: `... FROM index_items i CROSS JOIN index_vectors v ON v.item_key = i.item_key WHERE v.vector_space_id = ? [AND time filters] ORDER BY i.id` (`SCAN i` -> `SEARCH v USING INDEX sqlite_autoindex_index_vectors_1`).
  3. Because every item's modality rows (`text`, `audio`, `vision`) stream contiguously, live blob RAM holds only one item's modality group (`<= 9 KB`); each finished item pools normalized modalities via `VectorScorer`, computes cosine `score`, checks `lexicalMatched = ftsRowIDs.contains(i.id)` (inheriting exact scope/time-window/`vector_space_id` predicates), and retains only scalar ranking structs. Preserves Messages dated slices and deterministic tie-breaks; computes `rrf = 1/(60 + rank_dense) + (lexicalMatched ? 1/(60 + rank_lexical) : 0)` (missing lexical match adds `0`, preserving meaning-only order); deduplicates chunks by best RRF order while keeping JSON `score` equal to cosine similarity.

#### 4. `D3BatchBackend` & Shared EXIF Helper Contracts (`Sources/CobbleMLRuntime/Models/`)

```swift
// Sources/CobbleMLRuntime/Models/UprightImageLoader.swift (created in Slice 2 for warm XPC; reused by D3 & SigLIP in Slice 5)
// Supports both file URL and Data via CGImageSourceCreateThumbnailAtIndex with
// kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
// kCGImageSourceShouldCacheImmediately: true (matching EmbeddingGemma2Media.swift:232-249), plus
// orientedPixelSize(from:) applying EXIF orientation swaps (tags 5..8) for metadata-only D3 bucket planning.

public struct D3PreparedRequest: Sendable {
    public let request: D3ClassifyRequest
    public let plan: D3BucketPlan  // computed from EXIF-oriented dimensions matching actual decoded pixels
    public let tokenIDs: [Int]     // pre-tokenized once; image pixels decoded lazily at classify time
}
public protocol D3BatchBackend: Sendable {
    func prepare(_ request: D3ClassifyRequest) async throws -> D3PreparedRequest
    func classify(_ prepared: D3PreparedRequest) async throws -> ClassifyResult
}
```

---

### Slice 1 — Collapse Targets into Internal `CobbleMLRuntime` & Move Tier 1 Seams (HTTP Still Compiles & Passes)

**Slice Gate:** `swift build --build-tests && swift test` and `swift build --product cobble-ml --traits MLAudioTTS` pass with zero HTTP behavior changes yet.

| Action | Exact Path(s) | Rationale |
| --- | --- | --- |
| **Modify** | `Package.swift` | Collapse `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener` into one internal-only `CobbleMLRuntime` target (dropping the 3 external `.library` products; linked only by `cobble-ml` and its 4 ML test targets; keeping `hummingbird` & `multipart-kit` attached until Slice 2 completes); add direct `swift-async-algorithms` dep (`AsyncAlgorithms` on `CobbleSemanticIndex`). Keep `ClassifyPhotoIDTests.swift` in `CobbleSemanticIndexTests`. |
| **Modify** | `.github/workflows/ci.yml` (`line 78`) | Update `ml_traits_re` path regex from `CobbleMLModels\|CobbleAudioRuntime\|CobbleModelListener` to `CobbleMLRuntime` so TTS CI builds continue triggering. |
| **Create** | `Sources/CobbleMLRuntime/CobbleMLRuntime.swift` | Single **`package`-visible** `logSubsystem`, `logger(_:)`, and `signposter(_:)` helper replacing deleted `CobbleMLModels.swift` and duplicate helpers in `Sources/cobble-ml/CobbleML.swift` (`:14-23`) and `ClassifyMLCommand.swift` (`:23-24`). |
| **Delete** | `Sources/CobbleMLModels/CobbleMLModels.swift`, `Sources/CobbleSemanticIndex/CobbleSemanticIndex.swift` | Remove 5 `SmithMLContract` re-export typealiases and empty namespace file. |
| **Move & edit** | `Sources/CobbleVoiceMemos/AppleSpeechTranscriptionEngine.swift` -> `Sources/SmithMLContract/AppleSpeechTranscriptionEngine.swift` (remove self-`import SmithMLContract` at `:4`); `Sources/CobbleAudioRuntime/AudioFormatEncoder.swift` (moving `SynthesizedPCM` & `EncodedAudioPayload` alongside it) -> `Sources/SmithMLContract/AudioFormatEncoder.swift` (remove self-`import SmithMLContract` at `:4`) | Put zero-ML transcription and compact WAV/Opus encoder + DTOs in `SmithMLContract`. |
| **Move** | All 24 remaining files in `Sources/CobbleMLModels/**` -> `Sources/CobbleMLRuntime/Models/**`; 5 remaining files in `Sources/CobbleAudioRuntime/{AudioModelLoader,AudioModelWarmer,AudioRuntimeCapabilities,FluidAudioTranscriptionEngine,SpeechSynthesisService}.swift` -> `Sources/CobbleMLRuntime/Audio/`; 8 files in `Sources/CobbleModelListener/*.swift` -> `Sources/CobbleMLRuntime/Listener/` | Physical collapse into `CobbleMLRuntime`. |
| **Modify (all 15 source imports & logSubsystem)** | All **10** files in `Sources/cobble-ml/{ClassifyMLCommand,CobbleML,EmbedMLCommand,EmbedMediaMLCommand,MLStatusCommand,ScorePhotosMLCommand,ServeMLCommand,SpeakMLCommand,TranscribeMLCommand,WarmPruneMLCommands}.swift`; all **5** retained HTTP files moved into `Sources/CobbleMLRuntime/Listener/{AudioRoutes,ClassifyRoutes,EmbeddingsRoutes,LiveListenerAudio,ModelListenerServer}.swift` (drop retired `CobbleMLModels`/`CobbleAudioRuntime` imports and replace the 4 `CobbleMLModels.logSubsystem` uses at `ModelListenerServer.swift:164-165,235,313` with `CobbleMLRuntime.logSubsystem`); internal logger/signposter call sites in `Sources/CobbleMLRuntime/Models/{D3/D3DynamicBucketClassifier,EmbeddingGemma2/EmbeddingGemma2MediaService,EmbeddingGemma2/EmbeddingGemma2TextBackend,ModelCacheManager+Assets,ModelCacheManager}.swift` | Switch all 15 source files onto `CobbleMLRuntime` and `package` logger/signposter so Slice 1 compiles with HTTP intact. |
| **Modify (all 34 retained ML test files + boundary tests)** | All **34** retained ML test files importing retired modules: `Tests/CobbleAudioRuntimeTests/*.swift` (`10`, switching `AudioFormatEncoderTests.swift` to `import SmithMLContract`), `Tests/CobbleAudioTTSTests/SpeechSynthesisTests.swift` (`1`), `Tests/CobbleMLModelsTests/*.swift` (`16` retained after deleting `CobbleMLModelsTests.swift`; adding direct `import SmithMLContract` to the 4 alias consumers `CobbleMLCommandTests.swift:72`, `ModelCacheManagerTests.swift:29,118`, `ModelCacheManagerUnitTests.swift:158`, `TextEmbeddingRuntimeTests.swift:102,106`), `Tests/CobbleModelListenerTests/*.swift` (`7` retained after deleting `CobbleModelListenerTests.swift`); plus `Tests/CobbleMLBoundaryTests/TargetGraphBoundaryTests.swift`, `Tests/SmithCoreTests/CoreZeroDependenciesAcceptanceTests.swift`, `Tests/SmithIdentityTests/DomainIdentityMigrationAcceptanceTests.swift` | Exhaustive whole-tree import & target-list update (`36` HEAD test files minus `2` deleted ML smoke tests = `34` retained). |
| **Delete (3 smoke tests)** | `Tests/CobbleMLModelsTests/CobbleMLModelsTests.swift`, `Tests/CobbleModelListenerTests/CobbleModelListenerTests.swift`, `Tests/CobbleSemanticIndexTests/CobbleSemanticIndexTests.swift` | Delete three 10-line empty namespace smoke tests. |
| **Relocate (tests)** | `Tests/CobbleMLBoundaryTests/MapsSlice1AcceptanceTests.swift` & `MapsSlice2AcceptanceTests.swift` -> `Tests/CobbleMapsTests/`; `Tests/CobbleVoiceMemosTests/AppleSpeechTranscriptionEngineTests.swift` stays in `Tests/CobbleVoiceMemosTests/` (links `SmithMLContract`, never `FluidAudio`) | Colocate misfiled Maps tests; keep Apple Speech tests in a zero-FluidAudio target. |

---

### Slice 2 — Native Mach XPC Cutover, Unified Routing & HTTP Removal

**Slice Gate:** `swift build --build-tests && swift test && swift build --product cobble-ml --traits MLAudioTTS` passes with zero `Hummingbird`, `MultipartKit`, or `SwiftNIO` in `Package.resolved`.

| Action | Exact Path(s) | Rationale |
| --- | --- | --- |
| **Modify** | `Sources/SmithCore/PeerCodeVerifier.swift`, `Sources/SmithMLContract/TranscriptionModels.swift` | Add `LivePeerCodeVerifier.xpcPeerSigningPolicy() throws -> PeerSigningPolicyResolution` (never masking Security errors as ad-hoc); add `Codable` conformance to `RawTranscriptionOutput` (and its word/segment types) for lossless XPC transcription round-trips. |
| **Create** | `Sources/SmithMLContract/ModelListenerXPCContract.swift`, `Sources/SmithMLContract/ModelListenerXPCClient.swift`, `Sources/SmithMLContract/XPCModelTransports.swift`, `Sources/CobbleMLRuntime/Models/UprightImageLoader.swift` | Implement Interface Contract 1 (explicit wire keys, `retryAfterSeconds`, `3 s` readiness admission vs. compute deadline, exactly-once completion guard, client & server peer-rejection handling, full classify payload/500-item/imageIndex bounds, `kokoroFolded` kept through Slice 2 until Slice 3's atomic cut) and shared EXIF `UprightImageLoader` (used immediately by warm classify bytes). |
| **Create** | `Sources/CobbleMLRuntime/Listener/ModelListenerXPCServer.swift`, `Sources/CobbleMLRuntime/Listener/ListenerActivity.swift` (extracted from `ModelListenerServer.swift:16-90` + bounded `SIGTERM`/`SIGINT` drain), `Sources/CobbleMLRuntime/Listener/ListenerClassifier.swift` (extracted from `ClassifyRoutes.swift` using `UprightImageLoader` + 500-item & per-item error semantics), `Sources/CobbleMLRuntime/Listener/LiveListenerAudio.swift` (typed XPC audio bytes) | Implement `package static func live(...)` + `internal init(...)` Mach XPC server. Services acquire their single injected `SerialExecutionLane` internally (zero double-acquire deadlock); `health` and 30 s D3 eviction run outside; peer disconnect cancels both queued and running tasks; removes cold `service.preload()` shim. |
| **Modify** | `Sources/CobbleMLRuntime/Models/TextEmbeddingService.swift` | Thread per-request `offline: Bool` into actual cold cache loading (keying `CoalescedLoad` by `offline`) so cold warm-listener `--offline` requests never download or borrow an in-flight online download. |
| **Modify** | `Sources/SmithMLContract/ModelListenerContract.swift`, `ClassifyBatchContract.swift`, `Sources/SmithCore/DoctorMLReport.swift`, `Sources/cobble-ml/ServeMLCommand.swift`, `Sources/cobble/MLBridge.swift`, `Sources/cobble/MLCommands.swift`, `Sources/cobble/TranscribeCommand.swift`, `Sources/cobble/SearchHostSources+Domains.swift` (`:177–201`, memo transport caller) | Switch `ModelListenerLaunchAgent` plist to `MachServices` + `ThrottleInterval: 0` + `serve [--idle-timeout]` (refusing ad-hoc installs with `listener_signing_required`); preserve `ServeMLCommand` idle timeout + bounded drain and Core-first `MLBridge` output-overflow path; delete `port`, `COBBLE_ML_LISTENER_URL`, `--port`, `--socket-activated`; cut `MLBridge` + memo transport over to XPC transports (single-spawn `MLCLI.Status` via `MLBridge.verifiedStatus()`, keeping `--diarize` & `> 100 MB` one-shot); keep `DoctorMLReport` passive via `launchctl print` (never waking `pid == nil` jobs). |
| **Modify** | `scripts/install-macos.sh`, `Tests/SmithCoreTests/InstallerUnitTests.swift`, `InstallerAcceptanceTests.swift` | Implement the consolidated 3×3 installer upgrade matrix (retiring old HTTP plists on ad-hoc/no-ML upgrades without failing install; refreshing signed loaded/unloaded plists; reporting exact binary/plist state on failed bootout/bootstrap); stub child `cobble` at shell boundary and test real Swift LaunchAgent logic via `ModelListenerLaunchAgent`'s injected `launchctl` callback. |
| **Delete** | All 8 retired HTTP files (`Sources/CobbleMLRuntime/Listener/{AudioRoutes,ClassifyRoutes,CobbleModelListener,EmbeddingsRoutes,LaunchdSocket,ListenerSecurity,ModelListenerServer}.swift` + old HTTP `LiveListenerAudio.swift`), `Sources/SmithMLContract/ModelListenerClient.swift`, `Sources/SmithMLContract/AudioListenerTransport.swift` | Remove entire HTTP/multipart server and client stack. |
| **Modify** | `Package.swift`, `Package.resolved`, `THIRD_PARTY_NOTICES.md`, `Tests/CobblePhoneTests/VoicemailExportAndTranscribeAcceptanceTests.swift` (`:321–325`, remove retired `COBBLE_ML_LISTENER_URL` override) | Delete `hummingbird` and `multipart-kit` dependencies (`36 -> 18` packages) and remove Hummingbird/MultipartKit/NIO notices. |
| **Delete (tests)** | `Tests/CobbleModelListenerTests/{AudioRoutesAcceptanceTests,ClassifyRouteTests,EmbeddingsListenerAcceptanceTests,ListenerRoutesTests}.swift` | Remove retired HTTP route/multipart/middleware tests. |
| **Create / Rewrite (tests)** | Create `Tests/CobbleModelListenerTests/ModelListenerXPCIntegrationTests.swift`; rewrite `Tests/CobbleModelListenerTests/{ListenerTestSupport,ListenerLaunchAgentTests,AudioListenerTransportTests,ClassifyTransportTests,EmbeddingsTransportTests}.swift` | Exercise anonymous-endpoint XPC round-trip (including `RawTranscriptionOutput` words/segments), `> 3 s` admitted op without fallback, queued + running disconnect cancel, concurrent offline/online cold `embed` download count = 0, client & server peer-requirement rejection, every row of the failure truth table, and `ModelListenerLaunchAgent` plist logic via injected callback. |

---

### Slice 3 — Tier 1 Zero-Third-Party-Download Apple-Native Core & Atomic `--kokoro-folded` Removal

**Slice Gate:** `swift build --build-tests && swift test && swift build --product cobble-ml --traits MLAudioTTS` passes.

| Action | Exact Path(s) | Rationale |
| --- | --- | --- |
| **Modify** | `Sources/SmithMLContract/TranscriptionEngine.swift`, `Sources/SmithMLContract/MLContractOptions.swift`, `Sources/SmithMLContract/TranscriptionService.swift`, `Sources/SmithMLContract/AppleSpeechTranscriptionEngine.swift`, `Sources/cobble/TranscribeCommand.swift`, `Sources/cobble-ml/TranscribeMLCommand.swift` | Add `language: String?` to `EngineConfiguration` and `--language <bcp47>` to `TranscriptionOptions`; validate `--language` **before** FluidAudio handoff (usage error on `--engine fluid` and `cobble-ml`); thread `language` into both `TranscriptionService.swift:40,77` configs; keep both `FileTranscriptionEngine` entry points while running shared pre-checks + `prepareIfNeeded()` (prepared-locale cache keyed by resolved `Locale`) ahead of direct `AVURLAsset` decode; shift Apple timestamps by asset start offset without re-shifting warm worker output; fix `appendTranscriptPart` for CJK/punctuation joins. |
| **Create** | `Sources/SmithMLContract/AppleSpeechSynthesisEngine.swift` | Implement isolated `AVSpeechSynthesizer` session (one isolation owner, copying PCM samples inside callback, mono downmix, once-only completion across terminal buffer / cancel / `30 s` watchdog, system default `AVSpeechSynthesisVoice(language: nil)` + `--voice` lookup listing installed voices on `voice_not_found`, shared `AudioFormatEncoder`, protected-root refusal). |
| **Modify** | `Sources/SmithMLContract/SpeakContract.swift`, `Sources/SmithMLContract/AudioFormatEncoder.swift`, `Sources/SmithMLContract/ModelListenerXPCContract.swift`, `Sources/CobbleMLRuntime/Listener/LiveListenerAudio.swift`, `Sources/cobble/SpeakCommand.swift`, `Sources/cobble-ml/SpeakMLCommand.swift`, `Sources/CobbleMLRuntime/Audio/SpeechSynthesisService.swift` | Add `SpeechModelID.apple` (keeping `.phonon31m` default, naming `--model apple` in `capability_not_built`, rejecting `.apple` in `SpeakMLCommand` and `LiveListenerAudio` with `usageError`); remove `--kokoro-folded` / `kokoroFolded` **atomically** across wire, listener, contract, commands, and service (ignoring legacy `ml.kokoroFoldedGenerator` in `config.json`); update `AudioFormatEncoder` to keep native Opus rates `{8, 12, 16, 24, 48} kHz`, resample unsupported rates to `24 kHz` via `AVAudioConverter`, and guard all 3 `UInt32` overflow sites. |
| **Create** | `Sources/SmithMLContract/AppleFoundationClassifyEngine.swift` | Implement macOS 27 `FoundationModels` (`SystemLanguageModel.default`, `DynamicGenerationSchema(name: "Choice", anyOf: optionKeys)` with option descriptions in prompt instructions, `Attachment(imageURL:)`), catching `LanguageModelError` (`.contextSizeExceeded` -> `input_too_long`, `.guardrailViolation`/`.refusal` -> `classification_refused`, other availability/runtime errors -> `apple_foundation_model_unavailable`) while letting `CancellationError` and input-prep errors propagate. |
| **Modify** | `Sources/SmithMLContract/ClassifyContract.swift`, `Sources/SmithMLContract/ClassifyBatchContract.swift`, `Sources/cobble/ClassifyCommand.swift` | Add `ClassifyEngineKind`, `engine: ClassifyEngineKind?` on `ClassifyResult` and `ClassifyBatchResultItem`, optional `probabilities`/`bucket`/`modelRevision`; define `--engine <d3\|apple>` strictly on `ClassifyCommand.swift` (`cobble`-only); run single, `--jsonl`, and `--photo-id` sequentially under `--engine apple` with per-item errors and exit `5` on partial failure; keep `SearchReranker` strictly on `d3`. |
| **Modify (boundary doc)** | `CODING_STANDARDS.md` (`line 32`) | Update the `cobble` framework boundary note in the slice that introduces Apple OS frameworks into `SmithMLContract`. |
| **Create / Modify (tests)** | Create `Tests/CobbleVoiceMemosTests/AppleNativeCoreTests.swift` (zero-`FluidAudio` target: mockable TTS completion + deterministic FoundationModels DTO/schema/error tests; live Apple Intelligence & system-voice checks opt-in); update `Tests/CobbleVoiceMemosTests/AppleSpeechTranscriptionEngineTests.swift`, `Tests/CobbleAudioRuntimeTests/AudioFormatEncoderTests.swift`, `Tests/CobbleAudioTTSTests/SpeechSynthesisTests.swift` (preserving literal legacy `"kokoroFoldedGenerator"` tolerance test), `Tests/CobbleMLModelsTests/ClassifyContractTests.swift`, `Tests/CobbleSemanticIndexTests/ClassifyPhotoIDTests.swift` (CLI `--engine` selection, `cobble-ml` rejection, sequential `--jsonl`/`--photo-id` order, exit `5`), `Tests/CobbleSemanticIndexTests/SearchRerankTests.swift` | Verify Scenarios 3, 4, and 5 across both zero-`FluidAudio` and real CLI routes. |

---

### Slice 4 — Hybrid Semantic Index (Schema v4), Transactional FTS5 & Charter Rule 7 Freshness

**Slice Gate:** `swift build --build-tests && swift test` passes.

| Action | Exact Path(s) | Rationale |
| --- | --- | --- |
| **Create** | `Sources/SmithMLContract/EmbeddingGemma2MediaRevisions.swift`, `Sources/CobbleSemanticIndex/SemanticLexicalKey.swift` | Host full pinned media encoder SHAs on the zero-ML side (`ModelManifest` reads from here); implement Keychain-backed 32-byte HMAC key (`dev.cobblesmith.semantic-index`, `kSecUseAuthenticationUIFail`, `MailBodyIndexKey` create/race + dual alternate-HOME/index-path fixture guard + injectable key provider for tests), `lexical_key_check`, and `MailBodyTokens` diacritic/width-folding single-word tokenization. |
| **Modify** | `Sources/CobbleSemanticIndex/SemanticIndexDatabase.swift`, `SemanticIndexDatabase+Sources.swift`, `SemanticIndexSyncPage.swift` | Bump `schemaVersion = "4"` using Interface Contract 3 (`id INTEGER PRIMARY KEY`, `index_lexical_fts`, `AFTER DELETE` trigger); drop `ensureTextCompletenessColumn()` and `sqlObserver` (updating both callers `SemanticIndexSyncService.swift:179` & `SemanticIndexReadbackAndSyncTests.swift:301`; keeping `itemCount`); update `recreate()` to drop `index_lexical_fts`; perform transactional `DELETE` + conditional `INSERT` of FTS5 postings by stable `item.id` in `SemanticIndexSyncPage` (preserving postings when write guard keeps complete text); explicitly delete FTS row in `deleteTextModality`. |
| **Modify** | `Sources/CobbleSemanticIndex/SemanticIndexQueryService.swift`, `SemanticIndexSyncService.swift`, `SemanticDocumentChunker.swift`, `MediaIngestion.swift`, `Sources/SmithMLContract/SearchContract.swift`, `Sources/cobble/SearchCommand.swift`, `Sources/cobble/SearchHostSources+Domains.swift` (`:40–46`) | Validate `SemanticLexicalKey` under sync lock **before** opening a mutating writer or recreating v3 -> v4; stream vector scoring inside `SmithSQLiteDatabase.withSnapshot` via `SmithSQLiteConnection.forEachRow` using proven zero-temp-sort plans (`ORDER BY i.domain, i.account_scope, i.id` scoped; `ORDER BY i.id` unscoped) with single-item blob RAM, skipping FTS5 on 0-token queries (`MATCH ''` avoided), preserving pooled cosine + Messages dated slices + tie-breaks + AND RRF (`k = 60`, cosine `score`); replace `PagePrefetchChannel` with `AsyncThrowingChannel` + `.buffer(policy: .bounded(1))` + producer-error checks before embedding and saving + mutual task cancellation; switch `SemanticDocumentChunker.chunkTextRecord` to `NLTokenizer(unit: .sentence)` preserving body/header budgets and oversized-sentence/header-only/timed fallbacks; scope `MediaIngestion` hash reads to candidate keys and track `EmbeddingGemma2MediaRevisions`; derive `SemanticVectorSpace.prefixHash` from `formatDocument(title: "<title-or-none>", text: "")` + `formatQuery("")`; retain Reminders `HostPage` envelope in `SearchHostSources+Domains.swift:40–46` so non-empty `page.warnings` withholds `activeSourceIDs`. |
| **Create / Modify (tests)** | Create `Tests/CobbleSemanticIndexTests/SemanticIndexLexicalFTS5Tests.swift`; update `SemanticIndexAcceptanceTests.swift`, `SemanticIndexReadbackAndSyncTests.swift` (updating `:301`), `SemanticIndexSyncTests.swift`, `SemanticIndexV2ChunkingAndQueryTests.swift`, `MultimodalIngestionTests.swift` | Verify Scenarios 8, 9, and 10: locked-Keychain v3 survival, edit old-term removal, empty-token query, scoped exclusion, `EXPLAIN QUERY PLAN` zero-temp-sort verification, Messages & mixed-modality parity, buffered-page + consumer-fail prefetch tests, oversized/header-only/timed chunking, Reminders partial-page upsert without prune, and pinned `prefixHash` digest. |

---

### Slice 5 — Verified `CobbleMLRuntime` & `PhotosScoreStreamChild` Fixes, Release/Trait Gates & Docs

**Slice Gate:** Full debug, release, and `MLAudioTTS` debug + release gate (`swift build && swift test && swift test -c release && swift build --product cobble --traits MLAudioTTS && swift build --product cobble-ml --traits MLAudioTTS && swift test --traits MLAudioTTS --filter CobbleAudioTTSTests && swift test -c release --traits MLAudioTTS --filter CobbleAudioTTSTests && swiftlint lint --strict`).

| Action | Exact Path(s) | Rationale |
| --- | --- | --- |
| **Modify** | `Sources/CobbleMLRuntime/Audio/{FluidAudioTranscriptionEngine,AudioModelLoader,AudioRuntimeCapabilities}.swift` | Switch Parakeet offline loads to `AsrModels.loadLocal(from:version:.ultra)` (retaining `AudioModelLoader` serial lane for Nemotron 3, Kokoro v3, and Phonon 31m); replace `QueuedCancellation` + `DiarizerBox` with ~40-line serialized `StreamedDiarizer` actor (1-second synchronous PCM slices, `Task.checkCancellation()` between slices, `defer { diarizer.reset() }`, concatenating chunk probabilities + frame count); emit duration-bounded unlabeled caption cue when diarized ASR has text with empty words; fix passive `AudioRuntimeCapabilities.cachedModels` checks (Parakeet `AsrModels.modelsExist`, Nemotron 3 `monolithic/` + `.bin`, FluidAudio TTS cache root without creating dirs). |
| **Modify** | `Sources/CobbleMLRuntime/Models/{D3/D3BatchClassifier,D3/D3MiniClassifier,D3/D3ImagePreprocessor,SigLIP2/SigLIP2Tokenizer,SigLIP2/SigLIP2CoreMLTowerLoader,EmbeddingGemma2/EmbeddingGemma2Media,EmbeddingGemma2/EmbeddingGemma2MediaService,EmbeddingGemma2/WindowedTextEmbedder,EmbeddingGemma2/EmbeddingGemma2TextBackend,ModelCacheManager,ModelCacheManager+Assets,ModelManifest}.swift`, `Sources/cobble-ml/WarmPruneMLCommands.swift`, `Sources/cobble/PhotosScoreStreamChild.swift` | Implement `D3BatchBackend.prepare` (single-pass EXIF-oriented dimensions + tokenization, preserving sort order & per-item errors; keeping `D3DynamicBucketRuntime`); unify `SigLIP2Tokenizer` over `EmbeddingGemma2Tokenizer.tokenize` (no `<bos>`, preserving overlength error); reject SigLIP dimension mismatches; adopt `UprightImageLoader` in D3 & SigLIP 2; stream incremental 10-second PCM windows in `EmbeddingGemma2MediaService` preserving `< 0.5 s` tail discard and cancellation; delete dead `WindowedTextEmbedder.embed`/`planWindows`/`PooledResult` and backend forwarding `EmbeddingGemma2TextBackend.l2Normalized` (keeping shared `WindowedTextEmbedder.l2Normalized`); key `ModelCacheManager` `open`/`flock` by revision directory path across prepare and async `prune()` (locking candidate revisions before deleting so lock failure throws `model_cache_locked` leaving cache untouched; updating `WarmPruneMLCommands.swift` to `await`); retain shared Decision 3.0 vision source blob (`b022b2e9…`) in pass-scoped staging until all buckets compile; read media revisions from `EmbeddingGemma2MediaRevisions`; harden `PhotosScoreStreamChild.swift` with a `120 s` per-batch reply timeout via `SmithCore.AsyncTimeout.withTimeout` and `.exited(code != 0)` detection without tripping on `cobble`'s own `SIGTERM`. |
| **Modify (test harness)** | `Tests/SmithTestSupport/{TestCLI,AudioFixtureBuilder}.swift`, `Tests/CobbleMLBoundaryTests/BinaryFrameworkLinkageTests.swift`, `Tests/SmithCoreTests/InstallerAcceptanceTests.swift` | Resolve executable and linkage test binaries from the active SwiftPM configuration/trait product directory (rather than hardcoding debug paths) so `swift test -c release` and trait-enabled release tests verify real release artifacts. |
| **Create / Modify (docs)** | Create `docs/adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md`; modify `docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md`, `GLOSSARY.md`, `README.md`, `docs/designs/cli-contract.md`, `docs/designs/cobble-ml-runtime.md`, `docs/designs/semantic-index-pass-2.md`, `skills/transcribe/SKILL.md`, `skills/search/SKILL.md` | Document ADR 0017, superseded ADR 0013 clauses, Mach XPC **Model Listener**, Tier 1 Apple core, Schema v4 FTS5, and all 9 Contract Changes using exact **Model Listener**, **Semantic Index**, and **Shipped Skill** glossary terms. |
| **Delete / Create / Modify (tests)** | Delete `Tests/CobbleMLModelsTests/WindowedTextEmbedderTests.swift`; create `Tests/CobbleMLModelsTests/TokenizerAndPreprocessorParityTests.swift`; update `Tests/CobbleAudioRuntimeTests/{LocalTranscriptionUnitTests,LocalTranscriptionAcceptanceTests,DiarizationUnitTests,DiarizationAcceptanceTests,TranscriptionEdgeCaseTests}.swift`, `Tests/CobbleMLModelsTests/{D3BatchClassifierTests,EmbeddingGemma2MediaTests,SigLIP2ScoringUnitTests,TextEmbeddingRuntimeTests,WindowedTextEmbeddingBoundaryTests,ModelCacheManagerTests,ModelCacheManagerUnitTests,CobbleMLCommandTests}.swift`, `Tests/CobblePhotosTests/PhotosScoreStreamChildTests.swift` (or existing stream-child suite), `Tests/CobbleSemanticIndexTests/SemanticIndexAcceptanceTests.swift` (production `MLBridge.embedTexts(offline: true)` cached/uncached check), `Tests/CobbleMLBoundaryTests/{TargetGraphBoundaryTests,BinaryFrameworkLinkageTests}.swift`, `Tests/CobbleVoiceMemosTests/PackagingAndSkillAcceptanceTests.swift` | Enforce Scenarios 6, 7, 11, 12, 13, and 14 (retargeting `WindowedTextEmbeddingBoundaryTests` off deleted `planWindows`/`embed` onto `slidingWindows`/`pooled` and `TextEmbeddingRuntimeTests` onto shared `l2Normalized`; verifying `PhotosScoreStreamChild` timeout + nonzero exit; verifying zero stale live HTTP/Kokoro symbols while exempting negative legacy `"kokoroFoldedGenerator"` fixture). |

---

### Acceptance Scenario -> Exact Test Mapping

| Scenario | Test File(s) | Required Assertions |
| --- | --- | --- |
| **1** (Mach XPC wire, admission split, lane, commit, pinning) | `Tests/CobbleModelListenerTests/ModelListenerXPCIntegrationTests.swift`, `ListenerTestSupport.swift` | Anonymous-endpoint round-trip for all 5 ops (including `RawTranscriptionOutput` words/segments); `> 3 s` healthy compute op admitted via `3 s` health ping without fallback; 16-image / 12 MiB / JSON / 500-text bounds & `imageIndex` validation; single-layer `SerialExecutionLane` (no deadlock) with `health`/eviction outside; concurrent offline/online cold `embed` download count = 0; `ml_version_mismatch` on every reply; queued & running disconnect cancel; client-side `listener_peer_untrusted` and server-side rejection (zero server work dispatched). |
| **2** (Routing, fallback, passive status, installer matrix) | `Tests/CobbleModelListenerTests/{ListenerLaunchAgentTests,AudioListenerTransportTests,ClassifyTransportTests,EmbeddingsTransportTests}.swift`, `Tests/CobblePhoneTests/VoicemailExportAndTranscribeAcceptanceTests.swift`, `Tests/SmithCoreTests/{InstallerUnitTests,InstallerAcceptanceTests}.swift` | Every row of the XPC admission/compute/fallback truth table (including no fallback on admitted timeout); `--offline` over XPC; memo & voicemail callers; Core-first `MLBridge` output overflow; `--diarize` & `> 100 MB` one-shot; ad-hoc `listener_signing_required`; passive `launchctl print` status; single-spawn `cobble ml status`; `ServeMLCommand` idle timeout & drain; all 3×3 installer matrix states via shell stub + injected `launchctl` callback. |
| **3** (Tier 1 Apple Speech) | `Tests/CobbleVoiceMemosTests/{AppleSpeechTranscriptionEngineTests,AppleNativeCoreTests}.swift` | Both `FileTranscriptionEngine` entry points; `--language` validated before FluidAudio handoff (exit `2` on `--engine fluid` & `cobble-ml`); `language` threaded into both `TranscriptionService` configs; shared pre-checks + `prepareIfNeeded()` + prepared-locale cache; direct `AVURLAsset` input; nonzero start-offset without warm double-shift; CJK/punctuation join; zero `cobble-ml` needed. |
| **4** (Tier 1 Apple TTS & atomic Kokoro cut) | `Tests/CobbleVoiceMemosTests/AppleNativeCoreTests.swift`, `Tests/CobbleAudioRuntimeTests/AudioFormatEncoderTests.swift`, `Tests/CobbleAudioTTSTests/SpeechSynthesisTests.swift` | Isolated `AVSpeechSynthesizer` mockable completion (terminal buffer, cancel, `30 s` watchdog, Int16/Float32 & mono downmix) + opt-in live voice check; system default voice + `--voice` lookup/`voice_not_found`; compact 44-byte WAV + 3 `UInt32` overflow guards; native Opus rates preserved & unsupported rates resampled to `24 kHz`; protected-root refusal; `.apple` rejected on `cobble-ml` & listener; `--kokoro-folded` removed & legacy `"kokoroFoldedGenerator"` config tolerated. |
| **5** (Tier 1 FoundationModels classify) | `Tests/CobbleVoiceMemosTests/AppleNativeCoreTests.swift`, `Tests/CobbleMLModelsTests/ClassifyContractTests.swift`, `Tests/CobbleSemanticIndexTests/{ClassifyPhotoIDTests,SearchRerankTests}.swift` | Deterministic schema/DTO/error tests in zero-`FluidAudio` target + opt-in live Apple Intelligence check; CLI route tests in `ClassifyPhotoIDTests` (`--engine` selection, `cobble-ml` rejection, sequential `--jsonl`/`--photo-id` order, exit `5` on partial failure); `engine: "apple"` with optional fields omitted; macOS 27 `LanguageModelError` 3-row map (cancel & input-prep errors propagate); `search --rerank` requires `d3`. |
| **6** (Strict-local Parakeet offline & AudioModelLoader) | `Tests/CobbleAudioRuntimeTests/{LocalTranscriptionUnitTests,LocalTranscriptionAcceptanceTests,TranscriptionEdgeCaseTests}.swift`, `Tests/CobbleAudioTTSTests/SpeechSynthesisTests.swift` | Parakeet offline calls `AsrModels.loadLocal` (`offline_model_unavailable` on missing/partial/corrupt); `AudioModelLoader` guards Nemotron 3, Kokoro v3, and Phonon 31m offline with zero downloads on missing cache. |
| **7** (Streamed diarizer & caption cue) | `Tests/CobbleAudioRuntimeTests/{DiarizationUnitTests,DiarizationAcceptanceTests}.swift` | 1 s synchronous slice streaming matches `processComplete` (`maxProbDiff == 0`); mid-stream cancel resets via `defer { diarizer.reset() }`; diarized ASR with text & empty words emits one unlabeled segment. |
| **8** (Schema v4 Keychain preflight, transactional FTS5 & zero-temp-sort RRF) | `Tests/CobbleSemanticIndexTests/{SemanticIndexLexicalFTS5Tests,SemanticIndexAcceptanceTests,SemanticIndexReadbackAndSyncTests}.swift` | Locked-Keychain v3 survival (preflight before writer/recreate); transactional edit replaces postings (old terms stop matching, empty text clears, preserved complete text retains); `id INTEGER PRIMARY KEY` + `AFTER DELETE` trigger + `deleteTextModality` + `recreate()` leave zero orphan FTS rows; `lexical_key_check` mismatch disables FTS + warns; auto-sync in `search` downgrades on locked Keychain; zero plaintext in `semantic-index.sqlite*`; `EXPLAIN QUERY PLAN` verifies zero temp B-tree under `withSnapshot` + `forEachRow`; empty-token query skips FTS5; scoped exclusion, Messages & mixed-modality parity, AND RRF (`k = 60`) with cosine `score`. |
| **9** (`NLTokenizer`, fail-fast prefetch, scoped media hashes) | `Tests/CobbleSemanticIndexTests/{SemanticIndexLexicalFTS5Tests,SemanticIndexV2ChunkingAndQueryTests,SemanticIndexSyncTests,MultimodalIngestionTests}.swift` | `NLTokenizer` sentence packing within body/header budgets + oversized unpunctuated sentence, header-only, and timed-segment tests; `AsyncThrowingChannel` + `.bounded(1)` buffered-page-then-producer-error and consumer-error-while-producer-blocked tests; scoped media hash reads without `sqlObserver`. |
| **10** (Charter Rule 7 Reminders envelope & encoder revisions) | `Tests/CobbleSemanticIndexTests/{SemanticIndexReadbackAndSyncTests,MultimodalIngestionTests}.swift` | Reminders `HostPage` with `warnings` upserts returned reminders while withholding `activeSourceIDs` (zero prunes); `EmbeddingGemma2MediaRevisions` bump re-embeds only affected modality; `prefixHash` matches pinned golden digest. |
| **11** (D3, SigLIP, EXIF, windowed media & `PhotosScoreStreamChild`) | `Tests/CobbleMLModelsTests/{D3DynamicBucketTests,D3IdleBucketTests,D3BatchClassifierTests,EmbeddingGemma2MediaTests,TokenizerAndPreprocessorParityTests,SigLIP2ScoringUnitTests,TextEmbeddingRuntimeTests,WindowedTextEmbeddingBoundaryTests}.swift`, `Tests/CobblePhotosTests/PhotosScoreStreamChildTests.swift` | D3 bucket cap/leases/eviction intact; `D3BatchBackend.prepare` EXIF-oriented dimensions, order & per-item errors (rotated + corrupt inputs); byte-exact `SigLIP2Tokenizer` 256,000-token parity (no `<bos>`, overlength error preserved); SigLIP dimension mismatch; `UprightImageLoader` parity across warm XPC/D3/SigLIP; incremental 10 s `EmbeddingGemma2MediaService` windows with short/multiwindow/`< 0.5 s` tail fixtures; `PhotosScoreStreamChild` `120 s` reply timeout + nonzero exit check (no SIGTERM false positive). |
| **12** (Revision-path cache locks, dedupe, audio cache & offline bridge) | `Tests/CobbleMLModelsTests/{ModelCacheManagerTests,ModelCacheManagerUnitTests,CobbleMLCommandTests}.swift`, `Tests/CobbleSemanticIndexTests/SemanticIndexAcceptanceTests.swift` | Revision-path `open`/`flock` failure -> `model_cache_locked` leaving cache untouched across prepare & async `prune()` (multi-candidate contention); shared vision source blob (`b022b2e9…`) downloaded once per prepare pass; passive `AudioRuntimeCapabilities` checks; production `MLBridge.embedTexts(offline: true)` cached/uncached bridge tests. |
| **13** (Collapsed graph, linkage & real release+trait tests) | `Tests/CobbleMLBoundaryTests/{TargetGraphBoundaryTests,BinaryFrameworkLinkageTests}.swift`, `Tests/CobbleMapsTests/{MapsSlice1AcceptanceTests,MapsSlice2AcceptanceTests}.swift`, `Tests/CobbleSemanticIndexTests/ClassifyPhotoIDTests.swift`, `Tests/SmithCoreTests/CoreZeroDependenciesAcceptanceTests.swift`, `Tests/SmithIdentityTests/DomainIdentityMigrationAcceptanceTests.swift` | Internal-only `CobbleMLRuntime` (`6` ML targets -> `4`); `hummingbird`/`multipart-kit`/`NIO` absent from `Package.resolved` (`18` packages); active-config product directory verifies zero `CoreML`/`Metal`/`FluidAudio`/`NIO`/`Hummingbird`/`MLAudioTTS` in debug, release, and `MLAudioTTS` `cobble`; zero live stale HTTP/Kokoro symbols across `Sources/` & `Tests/` (exempting `"kokoroFoldedGenerator"` negative fixture); debug, release, and `MLAudioTTS` release tests pass. |
| **14** (ADR 0017, standards & Shipped Skills) | `Tests/CobbleVoiceMemosTests/PackagingAndSkillAcceptanceTests.swift` | ADR 0017 present, ADR 0013 annotated, `CODING_STANDARDS.md:32`, `GLOSSARY.md`, `README.md`, `docs/designs/*`, and **Shipped Skills** match all 9 Contract Changes. |

### Verification Plan

- **Compilation, Release & Trait Gates (exact commands aligned across Slice 5 and Scenario 13):**
  - Per-slice: `swift build --build-tests && swift test`
  - Final PR gate:
    ```bash
    swift build && swift test && swift test -c release \
      && swift build --product cobble --traits MLAudioTTS \
      && swift build --product cobble-ml --traits MLAudioTTS \
      && swift test --traits MLAudioTTS --filter CobbleAudioTTSTests \
      && swift test -c release --traits MLAudioTTS --filter CobbleAudioTTSTests \
      && swift test -c release --traits MLAudioTTS --filter BinaryFrameworkLinkageTests \
      && swift test -c release --filter CobbleMLBoundaryTests \
      && swiftlint lint --strict
    ```
    *(Executable and linkage tests resolve binaries from the active SwiftPM configuration/trait product directory; anonymous XPC and fixture-key tests stay enabled in release builds.)*
- **Live Signed macOS 27.2.1 Verification (manual; back up `~/Applications/Cobblesmith.app`, `~/.local/bin/cobble`, `~/.local/opt/cobble/current/`, `~/Library/LaunchAgents/dev.cobblesmith.model-listener.plist`, and `~/.local/state/cobble/semantic-index.sqlite*` first; install with `scripts/install-macos.sh --no-link-skills --with-tts --sign-identity "Cobblesmith Local Code Signing"` or your local signing identity; restore backups if rolling back):**
  1. Verify `Sockets` -> `MachServices` upgrade migration across loaded-running, loaded-idle, and unloaded signed plists plus ad-hoc upgrade cleanup, and verify `codesign -d --entitlements -` confirms zero entitlements on `cobble-ml`.
  2. Exercise `cobble doctor` (dormant `pid == nil` listener stays asleep), `cobble ml status` (single spawn, accurate cache list), warm Mach XPC `embed`, `classify`, `speak`, and plain `transcribe --offline`, ad-hoc rogue rejection (both client and server sides), and non-Aqua SSH fallback to one-shot.
  3. Exercise Tier 1 zero-third-party-download commands (`cobble transcribe --engine apple --language en-US`, `cobble speak --model apple` WAV + Opus CAF, `cobble classify --engine apple` text + image).
  4. Exercise Schema v4 `cobble search index rebuild --include-media`, exact-ID hybrid query, edit-then-re-sync old-term removal, locked-Keychain v3 survival, and `strings semantic-index.sqlite*` (main DB, `-wal`, and `-shm`) to confirm zero indexed plaintext words.
