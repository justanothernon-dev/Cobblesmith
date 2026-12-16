# Opt-in Core ML and Audio Runtime (`cobble-ml`)

- **Author:** justanothernon-dev
- **Status:** Superseded by docs/architecture.md, ADR 0013, and ADR 0017 (PRs #66-#67 moved cobble-ml to Mach XPC, Schema v4, and retired Kokoro TTS).
- **Date:** 2026-12-07

--------------------------------------------------------------------------------

## Current runtime

[ADR 0017](../adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md) and the [ML runtime pruning design](../redesign/cobble-ml-pruning.md) supersede the HTTP transport, module layout, and Semantic Index storage in the original design below. [ADR 0018](../adr/0018-core-pruning-schema-scope-retirement-and-hardened-host.md) governs signing and retires the JSON Schema and Scope Token contracts.

### Model Listener and one-shot execution

- The **Model Listener** is internal Mach XPC. A per-user LaunchAgent registers `dev.cobblesmith.model-listener` under `MachServices` with `ThrottleInterval = 0` and starts `cobble-ml serve` on demand. `serve` accepts `--idle-timeout <duration>`, and the default idle timeout is 15 minutes. The old HTTP routes, port, listener URL override, and HTTP serving flags were removed.
- Both sides apply the same `PeerCodeVerifier` signing policy. `MLBridge` verifies the same build commit before sending work and checks the commit on replies. Warm requests carry text and bounded media bytes. Classification chunks contain at most 16 images, 12 MiB of payload, and 500 text items. Warm transcription accepts at most 100 MB per file and supports `--offline`.
- `MLBridge` uses one-shot execution when the listener is unavailable before compute admission or reports `capability_not_built`. An admitted connection interruption gets one retry within the operation deadline. Untrusted peers, mismatched commits, and admitted compute timeouts surface as errors. Diarization, larger audio, media embeddings, and streaming photo scoring use one-shot execution.
- `cobble ml listener install` requires certificate signing and reports `listener_signing_required` on ad-hoc builds. Signed upgrades refresh loaded jobs and rewrite unloaded plists without bootstrapping them. Ad-hoc and `--no-ml` upgrades unload the previous listener and remove its plist. The installer reports the binary and plist state on an unload or bootstrap failure.
- `cobble doctor` and `cobble ml listener status` inspect `launchctl print` and only request XPC health when the job has a PID. A dormant job stays dormant. If the running process exits between the PID check and the health call, that call can restart it. Status and health checks leave model caches untouched.

### Apple system engines and third-party model boundary

- `cobble transcribe --engine apple --language <bcp47>` uses the original media asset with SpeechTranscriber. It works with installed Apple speech language assets offline. `--language` is Apple-only and is validated before any FluidAudio handoff.
- `cobble speak` synthesizes speech through `cobble-ml` using `phonon31m` (`en_us_Miles` default, optional `--voice` and `--temperature`), which requires `MLAudioTTS`. The shared encoder writes compact WAV or Opus CAF, resampling unsupported Opus rates to 24 kHz. Both native macOS `AVSpeechSynthesizer` and Kokoro (`kokoro-v3`, `--model`) were retired on 2026-12-10. The `--kokoro-folded` flag was removed and legacy `ml.kokoroFoldedGenerator` config keys are ignored.
- `cobble classify --engine apple` uses Foundation Models on-device, including image and batch inputs. It returns `engine: "apple"` and `winner` and omits `probability`, `probabilities`, `bucket`, and `modelRevision`. `d3` remains the default and the only engine for search reranking. The engine flag belongs to `cobble`.
- The ML targets are `SmithMLContract`, `CobbleSemanticIndex`, `CobbleMLRuntime`, and `cobble-ml`. `CobbleMLRuntime` is internal and absorbs the previous model, audio, and listener targets. `SmithMLContract` owns `AppleSpeechTranscriptionEngine`, `AudioFormatEncoder`, and their shared audio types. The HTTP server dependencies Hummingbird, MultipartKit, and SwiftNIO are gone. `cobble` and the **Permission Host** can link Apple OS frameworks while excluding third-party model weights, Core ML, Metal, FluidAudio, SwiftNIO, and copyleft `MLAudioTTS` resources.

### Semantic Index Schema v4

`CobbleSemanticIndex` stores contentless FTS5 postings keyed with the login Keychain alongside vectors. It replaces postings and vector rows transactionally, and applies the same domain, account, time, and vector-space filters when combining all-word matches and streamed cosine ranking. Reciprocal Rank Fusion (`k = 60`) changes ordering while JSON `score` stays cosine similarity. Sentence chunking preserves timed slices and fallbacks for oversized sentences and headers. Sync checks the Keychain before opening a writer or upgrading a v3 store. An existing v4 index can continue serving meaning-only results with a warning when its word key is unavailable. See the [search Shipped Skill](../../skills/search/SKILL.md).

---

## Original approved design

The following design records the initial rollout and its historical acceptance criteria.

## Overview

Cobblesmith (`cobble`) is an agent-first, Swift-first macOS integration layer for Apple apps and media (terminology follows [GLOSSARY.md](../../GLOSSARY.md)). Today, a single `cobble` executable links every domain module, including `CobbleTranscription` (`FluidAudio` with the `Diarizer` trait and `TSRP`, an embedded-transcript parser for Apple Voice Memos). `scripts/install-macos.sh` copies and signs that same binary inside `Cobblesmith.app` as the on-demand **Permission Host** ([ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)). Shared runtime infrastructure lives in `Smith*` core modules (`SmithCore`, `SmithSQLite`, `SmithSubprocess`, and a new zero-ML `SmithMLContract`).

This design moves all local ML and audio model execution out of `cobble` and `Cobblesmith.app` into one sibling executable product inside the same `Cobblesmith` Swift package: **`cobble-ml`**. Separating ML code into `cobble-ml` leaves `cobble` and `Cobblesmith.app` with zero ML, audio-model, or HTTP server dependencies (Apple frameworks plus existing non-ML packages only), free of copyleft components. All five opt-in capabilities share this single staged roadmap because they share one `cobble-ml` binary, one Core ML dependency boundary, one model cache manifest, and one unified-memory budget on Apple Silicon (macOS 27), while shipping across seven independent pull-request slices:

1. **Text, audio, and image embeddings (`EmbeddingGemma 2` Core ML)** served through both a `launchd` socket-activated loopback HTTP **Model Listener** (`Hummingbird 2` / `SwiftNIO` on `127.0.0.1:30000`) and `cobble` CLI routes, replacing ad-hoc external `llama-server` runs for local OpenAI-compatible clients.
2. **On-demand text-to-speech and warm speech-to-text (`FluidAudio`)** behind Cobblesmith's opt-in `MLAudioTTS` package trait (`Phonon 31m` default and `Kokoro` ANE v3 behind a runtime setting, plus warm `Parakeet Ultra` and `Nemotron-3` speaker diarization) over both `cobble` CLI routes and loopback HTTP (`/v1/audio/speech` emitting `wav` and `.caf` Opus; `/v1/audio/transcriptions`).
3. **A local Semantic Index (`cobble search --domain …`)** hosted inside `cobble`'s zero-ML graph on `SmithSQLite` (no `GRDB`) that stores zero plaintext **Email** or **Message** bodies — only canonical keys, metadata, and `vector_space_id`-tagged 768-d vectors — calling `cobble-ml` solely to compute embedding vectors and hydrating readable results at query time via the **Permission Host** under the caller's **Scope Token**.
4. **Fast GPU photo label scoring (`SigLIP 2 Base-256`)** exposed as read-only JSON **Label Scores** over bounded temporary previews exported from the **Photo Library**, piping into existing `cobble photos album add` and `cobble photos edit` **Write Lanes**.
5. **Dynamic-bucket text and image classification (`Decision 3.0 mini`)** for structured triage workflows (such as classifying **Emails**, **Messages**, and receipts) that loads only the requested sequence-length or image bucket on demand instead of loading all six buckets eagerly, staged last alongside optional `EmbeddingGemma 2` Vision/Audio ingestion.

## The Problem

Four structural problems block running local Core ML models and on-demand speech alongside Cobblesmith today:

1. **Adding SwiftPM ML traits to the single `cobble` binary would leak copyleft assets and ML crash risk into the signed Permission Host.** `Package.swift` builds one `cobble` executable that `scripts/install-macos.sh` copies into `Cobblesmith.app` and signs. Today, `CobbleTranscription` enables only FluidAudio's non-copyleft `Diarizer` trait, so no GPL code enters `Cobblesmith.app`. However, SwiftPM traits apply across the build graph: enabling FluidAudio's `TTS` trait on the single `cobble` binary would link GPL-3.0-or-later / CC-BY-SA-4.0 `LuxTtsG2pResources` directly into `Cobblesmith.app` ([ADR 0003](../adr/0003-fluidaudio-and-tsrp-for-transcription-and-memos.md)), unsigned builds fail the mutual `LOCAL_PEERTOKEN` code-signing check ([ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)), and heavy Core ML / Metal workloads would sit inside the same process that holds macOS privacy grants and active **Write Lanes**.
2. **Local HTTP clients fail silently when no on-demand model server listens, while always-on servers waste RAM.** Local OpenAI-compatible HTTP clients on the same Mac (such as local session viewers, study tools, and voice-note assistants configured against `127.0.0.1:30000/v1`) cannot call one-shot Swift CLIs over HTTP. Stopping an external `llama-server` leaves background embedding jobs failing silently, while cold CLI transcription incurs a ~26-second first-time Core ML compile stall after installs or macOS updates (and ~1–3 seconds of weight reload per run thereafter). Keeping 1.3–16 GB of models resident all day wastes unified memory when most runs are ad-hoc.
3. **Existing search is lexical and per-domain, while naive vector stores expose plaintext outside Full Disk Access.** Existing `cobble mail search`, `cobble messages search`, and `cobble photos query` run live exact or metadata queries against Apple stores. Cross-domain meaning search ("find the dentist receipt across **Emails**, **Messages**, and Voice Memos") does not exist. Copying plaintext **Emails** and **Messages** into an ordinary `0600` vector database would expose raw inbox text to any process running under the user account without macOS Full Disk Access or a **Scope Token** (weaker than `CobbleMail`'s keyed-hash index in [ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)).
4. **Stock upstream Core ML wrappers carry packaging, RAM, and contract traps.** Importing `FluidUse v0.4.0` wholesale drags in untraited `FluidAudio` (activating GPL `TTS`) plus ~30 demo targets; stock `D3Manager.load()` eagerly loads all six `d3-mini` buckets (~16 GB RAM) even for a short text request; `EmbeddingGemma 2` Core ML caps text at 512 tokens while downstream chunkers emit 512–1,200-token chunks; and macOS `afconvert` cannot encode MP3 (`rc=1`), whereas native `wav` and `.caf` Opus succeed without external encoders.

## Goals

- **Zero ML or HTTP code inside `cobble` and `Cobblesmith.app`:** Move `FluidAudio`, Core ML, `Hummingbird 2` / `SwiftNIO`, and `MLAudioTTS`-gated code into `cobble-ml` and its library targets, verified by automated dependency-graph, symbol, and SwiftLint checks.
- **Explicit ADR replacement and glossary alignment:** Record [ADR 0013](../adr/0013-opt-in-ml-runtime-outside-permission-host.md) quoting the exact superseded clauses in ADRs 0003, 0004, 0005, and 0012, append dated changelog lines to each superseded ADR, and define **Semantic Index**, **Label Score**, and **Model Listener** in [GLOSSARY.md](../../GLOSSARY.md).
- **Zero-idle-RAM, compute-only loopback Model Listener:** Wake `cobble-ml` on demand via `launchd` socket activation (`127.0.0.1:30000`) for both local OpenAI-compatible HTTP clients and listener-backed `cobble` CLI commands, loading only the requested model lazily and exiting back to 0 MB RAM after the idle timeout.
- **Safe embeddings contract for multi-client use:** Pass raw strings unmodified on `/v1/embeddings` (zero automatic prefixing), emit a distinct Core ML model ID (`embeddinggemma-2-coreml-<rev>`), and apply deterministic sliding-window mean pooling for inputs longer than 512 tokens.
- **On-demand TTS and warm ASR on tagged `FluidAudio` releases:** Use tagged `FluidAudio` version ranges (`from: "0.18.5"`, bumping to `"0.18.6"` once tagged; zero `branch:` pins), keep `Diarizer` enabled by default for `Nemotron-3`, gate TTS behind `MLAudioTTS` (`Phonon 31m` default, `Kokoro` ANE v3 via runtime flag), emit `wav` and `.caf` Opus, and keep `--engine apple` working inside `cobble` with zero ML dependencies.
- **Zero-plaintext Semantic Index inside `cobble`:** Keep `CobbleSemanticIndex` storage, SQL filtering, **Scope Token** checks, and live hydration inside `cobble` (zero ML dependencies, zero `Cobble*` Apple-domain imports), storing zero plaintext **Email** or **Message** bodies and calling `cobble-ml` solely for 768-d vectors.
- **Read-only GPU `SigLIP 2` photo label scoring:** Export bounded preview images via `--max-size`, score on GPU without ANE contention, and emit read-only **Label Score** JSON that pipes into existing Photos **Write Lane** commands.
- **Dynamic-bucket `Decision 3.0 mini` classification:** Adapt the Apache-2.0 Core ML managers from `FluidUse` into `CobbleMLModels`, load only the requested `d3-mini` bucket on demand with 5-minute idle eviction, and remove source `.mlpackage` bundles after `.mlmodelc` compilation.
- **CI, passive diagnostics, and typed errors:** Verify default and `--traits MLAudioTTS` builds in CI with synthetic test doubles, keep `cobble doctor` passive without waking a dormant listener, publish identical Draft 2020-12 `cobble schema` outputs across builds, and return typed `SmithError` codes when optional ML components or caches are absent.

## Non-Goals

- **Linking any ML framework, `FluidAudio`, `MLAudioTTS`, or `Hummingbird 2` / `SwiftNIO` into `cobble` or `Cobblesmith.app`:** Excluded so the **Permission Host** stays free of copyleft components and ML crash risk.
- **Exposing Apple data, Semantic Index queries, or local filesystem paths over HTTP:** The loopback **Model Listener** accepts bytes only and returns vectors, audio bytes, or transcript JSON.
- **Adding `--semantic` or `--vector` flags to existing domain `search` commands (`cobble mail search`, `cobble messages search`, `cobble photos query`):** Excluded so live Apple-store commands keep exact semantics, native query grammars, and stable `cobble schema` contracts.
- **Adding a built-in `--apply` write path inside `SigLIP 2` photo scoring:** Excluded in favor of piping read-only **Label Score** JSON into existing Photos **Write Lane** commands (`cobble photos album add` / `edit`).
- **Pinning `FluidAudio` to `branch: "main"` in `Package.swift`:** Excluded because floating branch pins break reproducible builds and downstream SwiftPM version resolution.
- **Adding `GRDB`, `index_fts` hybrid search, two-stage 256-d Matryoshka scans, `aac` TTS output, `Paradee-8M`, `-query`/`-doc` embedding aliases, a custom ANE priority scheduler, or dual-compute-unit `SigLIP 2` spill in v1:** Excluded to keep the v1 runtime small and measurable; revisit only when measured bottlenecks require them.
- **`Decision 3.0` `E4096` bucket (until measured), `Decision 3.0` video support, and a real-time full-duplex microphone/speaker voice agent:** Deferred to follow-on designs.
- **Preserving backward-compatible GGUF vectors inside existing local vector stores:** Excluded; existing local vector stores rebuild once on Core ML under the new model ID.

## Open Questions

- **Question 1 (Pre-Slice-1 spike — Swift 6.4+ trait forwarding):** Run a minimal `Package.swift` check on Swift 6.4 / Xcode 27.2 (macOS 27) verifying that Cobblesmith's `MLAudioTTS` package trait forwards to FluidAudio's `TTS` trait on `CobbleAudioRuntime` without leaking into `cobble`. **Pre-decided fallback:** if SwiftPM package-trait forwarding fails, gate `TTS` compilation behind a `cobble-ml`-only Swift compilation condition / trait wrapper while keeping `cobble` unmodified.
- **Question 2 (Pre-Slice-1 spike — `Hummingbird 2` `launch_activate_socket` handoff on macOS 27):** Run a small spike verifying `launch_activate_socket("CobbleModelListener", ...)` handed into `SwiftNIO` `ServerBootstrap.withBoundSocket(fd)` wrapping `HummingbirdCore`'s `HTTP1Channel` handles startup, concurrent requests, and idle shutdown on macOS 27. **Pre-decided fallback:** if `launch_activate_socket` fails under macOS 27 LaunchAgent constraints, bind `127.0.0.1:30000` directly in `cobble-ml serve` under `KeepAlive: false` and document explicit listener start/idle exit.
- **Question 3 (Slice 2 measurement — First-compile timing):** Measure first-time ANE compilation time for `EmbeddingGemma 2` Text on M5 Pro to tune `cobble ml warm` timeouts and replace the provisional `Retry-After: 30` header value. *(The v1 Semantic Index privacy posture — FileVault + `0600` permissions without per-vector encryption — is settled and recorded in ADR 0013.)*
- **Question 4 (Slice 2 integration — External local HTTP client headers and `503` retry):** Confirm during Slice 2 live integration that local HTTP clients invoke `/v1/embeddings` and `/v1/audio/*` from backend processes (sending no `Origin` header) and retry appropriately on HTTP `503` + `Retry-After`.

## Critical User Journeys (CUJs)

### CUJ 1: Local client sends embeddings to a dormant socket-activated Model Listener

- **Given:** `cobble-ml` is installed via `scripts/install-macos.sh`, `.mlmodelc` models were pre-compiled with `cobble ml warm`, the `launchd` socket job holds `127.0.0.1:30000`, and no `cobble-ml` process is running (0 MB RAM).
- **When:** A local OpenAI-compatible client sends `POST http://127.0.0.1:30000/v1/embeddings` with a batch of pre-prefixed texts.
- **Then:** `launchd` starts `cobble-ml` via `launch_activate_socket`, `CoalescedLoad` loads only `EmbeddingGemma 2` Text on ANE (leaving all other models unloaded at 0 MB) without adding prefixes, returns 768-d L2-normalized vectors under `embeddinggemma-2-coreml-<rev>` (with `usage.prompt_tokens` and `X-Embedding-Windowed: true` when >512-token windowing runs), serves follow-up burst requests warm, and exits back to 0 MB RAM after `ml.listenerIdleTimeout` (`15m`).

### CUJ 2: Local client or CLI synthesizes speech or transcribes audio via the Model Listener

- **Given:** `cobble-ml` was built with `--traits MLAudioTTS` and the `launchd` **Model Listener** is installed on `127.0.0.1:30000`.
- **When:** A local HTTP client sends `POST /v1/audio/speech` (`wav` or `.caf` Opus) or `POST /v1/audio/transcriptions` (`multipart/form-data`), or a user runs `cobble speak --out reply.wav "Hello"` or `cobble transcribe clip.m4a`.
- **Then:** `cobble-ml` rejects any non-loopback `Host` or any `Origin` header (`403`), lazily loads only the requested `FluidAudio` model (`Phonon 31m`, `Kokoro` v3, or `Parakeet Ultra`) without touching `Cobblesmith.app`, returns valid `wav`, `.caf` Opus, or transcript JSON, and keeps the model warm for follow-up calls until idle exit.

### CUJ 3: Agent runs semantic search without bypassing Scope Tokens

- **Given:** The user ran `cobble search index sync` (defaulting to text-first domains `mail`, `messages`, `memos` allowed by the **Scope Token**) and an agent holds a **Scope Token** limited to Mail (`<account-alias>`) with no Messages grant.
- **When:** The agent runs `cobble search "dentist receipt" --domain mail,messages`.
- **Then:** `cobble` requests the query vector from `cobble-ml` (via the **Model Listener** when installed, or one-shot `cobble-ml embed` fallback), filters `semantic-index.sqlite` in SQL by allowed domains and account scopes under `ScopePolicy.swift` / `ScopeStore.swift`, scores 768-d vectors locally via `Accelerate`, hydrates matching IDs over one warm **Permission Host** connection under the caller's **Scope Token**, returns ranked ADR 0012 slim JSON with zero deleted-item text and zero Messages leakage, and prints a staleness warning if `syncedAt` is older than `24h`.

### CUJ 4: User scores Photo Library Media Assets with GPU `SigLIP 2` and curates a review Album

- **Given:** The user wants to isolate receipts, whiteboards, and blurry captures from recent **Media Assets** in the **Photo Library** (custom zero-shot categories not covered by Apple Photos' built-in `screenshot` subtype or fixed scene labels).
- **When:** The user runs `cobble photos score --labels "receipt,whiteboard,blurry,handwritten-note" --since 30d`.
- **Then:** `cobble` asks `Cobblesmith.app` to export bounded temporary previews (`--max-size 512`), hands each 32-asset batch to `cobble-ml score-photos` running `SigLIP 2 Base-256` on GPU (zero ANE load), deletes temporary previews after each batch, and prints read-only **Label Score** JSON that pipes into `cobble photos album add "Receipts Review"` through the existing Photos **Write Lane**.

### CUJ 5: Offline `cobble transcribe` runs with zero ML code in `Cobblesmith.app`

- **Given:** `Cobblesmith.app` and `cobble-ml` are installed together, and `Cobblesmith.app` links zero `FluidAudio` or Core ML targets.
- **When:** A caller runs `cobble transcribe clip.m4a` (local file), `cobble transcribe clip.m4a --diarize` (`Nemotron-3` speaker diarization), `cobble transcribe --memo <id>` (Voice Memo requiring Full Disk Access), or `cobble transcribe --engine apple clip.m4a`.
- **Then:** `--engine apple` runs directly in `cobble` via Apple `Speech` with zero `cobble-ml` dependency. Plain `--engine fluid` routes through `MLBridge` (reusing the warm **Model Listener** when installed, or falling back to one-shot `cobble-ml transcribe`); `--diarize` runs one-shot `cobble-ml transcribe --diarize`; and `--memo` asks `Cobblesmith.app` to stage the Voice Memo audio into a `0700` temp directory before calling `cobble-ml`, deleting the temp directory in a `defer` block and returning ADR 0012 JSON (or `capability_not_built` if `cobble-ml` is absent).

### CUJ 6: Ad-hoc `Decision 3.0 mini` classification loads only the needed bucket

- **Given:** `cobble-ml` has compiled `d3-mini` buckets cached on disk and none are loaded in memory.
- **When:** A caller classifies a 200-token receipt note or a 400-token **Email** via `cobble classify`.
- **Then:** `cobble-ml` dynamically loads only the matching text bucket (`E256` for ≤ 256 tokens; `E640` for 400 tokens, ~3.6 GB) and embeddings table instead of all six buckets (~16 GB), returns calibrated probabilities in one forward pass, frees RAM on exit for one-shot CLI calls, and evicts idle buckets after `5m` (`ml.d3BucketIdleTimeout`) during multi-item batch classification runs.

--------------------------------------------------------------------------------

## Technical Plan (Architecture)

### 1. System Topology and Hard Binary Boundary

`Cobblesmith` remains one SwiftPM repository with two disjoint executable graphs. `cobble` (copied and signed inside `Cobblesmith.app` as the **Permission Host**) has zero ML, audio-model, or HTTP server dependencies — it links only Apple frameworks (`Foundation`, `URLSession`, `Accelerate`, `Speech`, `PhotoKit`, etc.), existing non-ML packages, `SmithMLContract`, and `CobbleSemanticIndex`. `cobble-ml` owns every ML model, `FluidAudio`, and `Hummingbird 2` (`SwiftNIO`), and is installed beside `Cobblesmith.app` at `~/.local/opt/cobble/current/cobble-ml` (never inside the app bundle).

```text
+------------------------------------------------------------------------------+
|  Cobblesmith.app / cobble  (zero ML, zero FluidAudio, zero SwiftNIO)         |
|  - Permission Host v2 (Unix socket, LOCAL_PEERTOKEN, Scope Tokens via        |
|    ScopePolicy/ScopeStore, Write Lanes, DomainRegistry)                      |
|  - Apple domains: Mail, Messages, Calendar, Contacts, Reminders, Photos,     |
|    CobbleVoiceMemos (TSRP + Apple Speech + internal memos stage)             |
|  - [CobbleSemanticIndex] SmithSQLiteWritableDatabase + Accelerate vDSP_dotpr |
|    (3 tables, zero plaintext, zero Cobble* imports; hydrates via Host)       |
|  - [SmithMLContract] shared CLI option groups, DTOs, schema descriptors      |
|  - MLBridge: URLSession -> 127.0.0.1:30000 Model Listener when installed     |
|    (embeddings, speak, plain transcribe) OR SmithSubprocess cobble-ml        |
+----------------------+-----------------------------------+-------------------+
                       |                                   |
                       | 1. Stage Voice Memo (0700/0600)   | 2. Compute-only vectors/
                       |    or bounded preview (512 px)    |    audio/scores/classify
                       |    (one-shot cobble-ml fallback   |    (Model Listener HTTP
                       |    or CLI-only commands)          |    or cobble-ml subprocess)
                       v                                   v
+------------------------------------------------------------------------------+
|  cobble-ml  (separate executable product, installed outside Cobblesmith.app) |
|                                                                              |
|  [CobbleMLModels]        EmbeddingGemma 2 (ANE text / GPU audio+vision),     |
|                          SigLIP 2 Base-256 (GPU), lazy-bucket D3 mini (GPU), |
|                          SHA-verified ModelManifest (uses SmithCore's        |
|                          CoalescedLoad; zero dependency on AudioRuntime)     |
|  [CobbleAudioRuntime]    FluidAudio (from: "0.18.5", Diarizer on by default, |
|                          opt-in MLAudioTTS -> FluidAudio TTS: Phonon 31m +   |
|                          Kokoro v3), AudioToolbox wav / .caf Opus            |
|  [CobbleModelListener]   Hummingbird 2 (SwiftNIO + swift-multipart-kit),     |
|                          launchd socket activation on 127.0.0.1:30000        |
+--------------------------------------+---------------------------------------+
                                       ^
                                       | HTTP loopback (compute-only: bytes in,
                                       | vectors/audio out; zero file paths)
        +------------------------------+------------------------------+
        |                              |                              |
  cobble CLI (MLBridge)      Local Embedding / Study        Local Voice Assistant
  (/v1/embeddings, speech,   HTTP Clients (/v1/embeddings,  (/v1/audio/speech .caf,
   plain transcriptions)      /v1/audio/speech wav)          /v1/audio/transcriptions)
```

**Target dependency DAG (no cycles, zero ML in `cobble`):**

- `SmithCore` -> *(Foundation, zero ML; owns `CoalescedLoad.swift`, `ScopePolicy.swift`, `ScopeStore.swift`)*
- `SmithSQLite` -> `SmithCore` *(owns `SmithSQLiteWritableDatabase.swift`, reusing `SmithSQLiteValue` `.blob`/`.real`)*
- `SmithMLContract` -> `SmithCore`, `ArgumentParser` *(shared zero-ML DTOs, option groups, `TranscriptionEngine`, `TranscriptionModels`, `TranscriptionService`, `TranscriptExporter`, `TranscriptExportCommitter`, `MediaAudioDecoder`, `SpeakerAligner`, schema descriptors)*
- `CobbleVoiceMemos` -> `SmithCore`, `SmithMLContract`, `TSRP` *(read-only Voice Memos, `AppleSpeechTranscriptionEngine`, `VoiceMemoStagingService`)*
- `CobbleSemanticIndex` -> `SmithCore`, `SmithSQLite`, `SmithMLContract`, `Accelerate` *(zero `Cobble*` Apple-domain imports, zero ML)*
- `cobble` -> existing Apple domain targets + `CobbleVoiceMemos` + `CobbleSemanticIndex` + `SmithMLContract` *(zero `FluidAudio`, zero `CoreML`, zero `Hummingbird`/`NIO`)*
- `CobbleMLModels` -> `SmithCore`, `SmithMLContract` *(zero dependency on `CobbleAudioRuntime` or `FluidAudio`)*
- `CobbleAudioRuntime` -> `SmithCore`, `SmithMLContract`, `FluidAudio` *(default `Diarizer`; opt-in `MLAudioTTS` -> `FluidAudio` `TTS`)*
- `CobbleModelListener` -> `SmithCore`, `SmithMLContract`, `CobbleMLModels`, `CobbleAudioRuntime`, `Hummingbird`, `MultipartKit`
- `cobble-ml` -> `SmithCore`, `SmithMLContract`, `CobbleMLModels`, `CobbleAudioRuntime`, `CobbleModelListener`

### 2. SwiftPM Package Graph, Traits, Process Contract, and Installer Split

- **Target split in `Package.swift`:**
  - Delete the emptied `CobbleTranscription` library target and `.library` product after splitting its 15 source files across `SmithCore` (`CoalescedLoad.swift`), `SmithMLContract` (7 zero-ML transcription/export/decoder files), `CobbleVoiceMemos` (6 Voice Memos + `AppleSpeechTranscriptionEngine` files plus new `VoiceMemoStagingService.swift`), and `CobbleAudioRuntime` (`FluidAudioTranscriptionEngine.swift`).
  - Add package coordinates with tagged version ranges (`from:`):
    - `https://github.com/FluidInference/FluidAudio.git`, `from: "0.18.5"` (keep `Diarizer` enabled by default; conditionally enable `TTS` when Cobblesmith's package trait `MLAudioTTS` is active; bump floor to `"0.18.6"` once tagged; zero `branch:` pins).
    - `https://github.com/hummingbird-project/hummingbird.git`, `from: "2.0.0"`.
    - `https://github.com/vapor/multipart-kit.git`, `from: "4.7.0"` (verify latest Swift 6-compatible minor in Slice 3).
  - Add library targets `SmithMLContract`, `CobbleVoiceMemos`, `CobbleSemanticIndex`, `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener`, plus executable product `cobble-ml`.
  - Add six test targets (`CobbleMLBoundaryTests`, `CobbleVoiceMemosTests`, `CobbleAudioRuntimeTests`, `CobbleMLModelsTests`, `CobbleModelListenerTests`, `CobbleSemanticIndexTests`) with explicit dependencies.
- **Zero-ML boundary gates:**
  - `swift build --product cobble` builds only `cobble` and its non-ML graph.
  - `TargetGraphBoundaryTests` parses `swift package show-dependencies --format json` and fails if `cobble`, `CobbleVoiceMemos`, `CobbleSemanticIndex`, or `SmithMLContract` transitively depends on `FluidAudio`, `CobbleMLModels`, `CobbleAudioRuntime`, `CobbleModelListener`, `Hummingbird`, or `NIO`.
  - A `.swiftlint.yml` custom rule forbids `#if MLAudioTTS` inside `Sources/cobble/` so `cobble` contains zero trait-conditional branches.
  - Post-build verification runs `nm -u` / `nm -gU` against `Cobblesmith.app/Contents/MacOS/cobble` to prove zero `FluidAudio`, `CoreML`, or `NIO` symbols are statically linked.
- **Installer (`scripts/install-macos.sh`):**
  - Default posture: build both `cobble` (`swift build -c release --product cobble` with default traits) and `cobble-ml` (`swift build -c release --product cobble-ml`). Add `--no-ml` to skip `cobble-ml`, `--with-tts` to pass `--traits MLAudioTTS` when building `cobble-ml`, and `--install-listener` to invoke `cobble ml listener install` after staging.
  - Stage `cobble-ml` inside `$staged_cli/cobble-ml` under the existing atomic `publish` / `restore` trap, install to `~/.local/opt/cobble/current/cobble-ml` with launcher `~/.local/bin/cobble-ml` (outside `Cobblesmith.app/Contents/MacOS/` so ML rebuilds never invalidate TCC approvals), and sign `cobble-ml` with the same `signing_args` used for `$staged_cli/cobble`.
  - Honor `COBBLE_PREBUILT_BIN_DIR/cobble-ml` when prebuilt binaries are supplied.
  - On upgrade, stop or restart any running `dev.cobblesmith.model-listener` job via `launchctl kickstart -k gui/$(id -u)/dev.cobblesmith.model-listener` (if running) or `launchctl bootout` + re-bootstrap so stale binaries never linger.

#### 2.1 `cobble <-> cobble-ml` Process and Transport Contract (`MLBridge`)

1. **Listener-first transport (Slices 2–3 onward):**
   - For HTTP-served operations — embedding batches (`POST /v1/embeddings`), speech synthesis (`POST /v1/audio/speech`), and plain `cobble transcribe --engine fluid` without `--diarize` (`POST /v1/audio/transcriptions`) — `MLBridge` checks whether `~/Library/LaunchAgents/dev.cobblesmith.model-listener.plist` is installed and loaded (or `127.0.0.1:30000` is already listening). When available (and `--offline` is not blocked by an unreachable listener), `MLBridge` calls `http://127.0.0.1:30000` using Apple's built-in `URLSession` (zero `SwiftNIO` in `cobble`). This wakes only the requested model lazily via `CoalescedLoad`, avoids repeating ~1–3 s weight loads across burst CLI calls, and avoids holding duplicate copies of a model in RAM.
   - When the **Model Listener** is not installed (for example in CI or `--no-listener` setups), or for operations the HTTP listener does not serve (`cobble transcribe --diarize`, `cobble photos score`, `cobble classify`, `cobble ml warm|prune|status`), `MLBridge` spawns the sibling `cobble-ml` executable via `SmithSubprocess` as a one-shot process that frees model RAM on exit.
   - Slice 1 starts `cobble transcribe --engine fluid` via the subprocess path; Slice 2 adds `MLBridge`'s `URLSession` listener path for `/v1/embeddings`; Slice 3 extends it to `/v1/audio/speech` and plain `/v1/audio/transcriptions`.
2. **Binary lookup order (subprocess path):**
   - Resolve sibling executable next to the resolved `cobble` binary -> `~/.local/opt/cobble/current/cobble-ml` -> `PATH`. If missing, return typed `SmithError(code: "capability_not_built", exitCode: .usageError)` naming the exact build command (`swift build -c release --product cobble-ml` or `--traits MLAudioTTS`).
3. **Commit compatibility check:**
   - `cobble-ml status` returns flat JSON `{version, commit, traits, cachedModels}`. `MLBridge` compares `commit` against `cobble`'s `embeddedCommit` (on subprocess launch and via `GET /health` when using the listener) and fails with `SmithError(code: "ml_version_mismatch", exitCode: .usageError)` on mismatch.
4. **Output and exit-code pass-through:**
   - `cobble-ml` emits final ADR 0012 `stdout` JSON (`{results:[...]}` or `{error:{...}}`) and standard `cobble` exit codes (`0`, `2`, `3`, `4`, `5`, `10`) directly. `MLBridge` forwards `stdout` and exit codes verbatim without re-wrapping.
5. **`cobble-ml` subcommands by slice:**
   - **Slice 1:** `transcribe`, `status`
   - **Slice 2:** `+ serve`, `warm`, `prune`, `embed` *(internal subprocess command used by `CobbleSemanticIndex` fallback and tests)*
   - **Slice 3:** `+ speak`
   - **Slice 6:** `+ score-photos`
   - **Slice 7:** `+ classify`
6. **CLI routing in `Sources/cobble/`:**
   - `CommandRoute.local(...)` routes local-file `cobble transcribe --engine fluid`, `cobble speak`, `cobble classify`, and `cobble ml warm|prune|listener`.
   - `CommandRoute.callerHandoff` (closure property on `CommandRoute`) routes `cobble transcribe --memo <id>` and `cobble photos score`:
     - For `--memo <id>`, `Cobblesmith.app` exposes an internal host-only `memos stage <id>` route that copies the local Voice Memo audio file into a `0700` directory under `NSTemporaryDirectory()/cobble-memo-stage-<uuid>/` with a `0600` file, returns `{stagedPath, tempDir, memo}` JSON, and throws typed `SmithError(code: "voice_memo_icloud_only", retrySafe: false)` (reusing `LiveTSRPVoiceMemosStore`'s existing iCloud check) if offloaded. `TranscribeCommand` in `cobble` removes `tempDir` in a `defer` block on both success and failure.
     - For `cobble photos score`, `Cobblesmith.app` exports bounded `512 px` temporary previews per 32-asset batch into a `0700` directory, `cobble` invokes `cobble-ml score-photos`, and `cobble` deletes the batch directory in a `defer` block before starting the next batch.
   - `cobble transcribe --engine apple` continues running inside `cobble` via `CobbleVoiceMemos`'s `AppleSpeechTranscriptionEngine` with zero `cobble-ml` dependency.
   - Every build publishes the same Draft 2020-12 `cobble schema` definitions from `SmithMLContract`.

### 3. Model Listener (`CobbleModelListener` — `launchd` Socket Activation + `Hummingbird 2`)

- **Lifecycle and zero idle RAM:**
  - `cobble ml listener install` is the sole writer of `~/Library/LaunchAgents/dev.cobblesmith.model-listener.plist` (invoked by `scripts/install-macos.sh --install-listener`). The plist declares:
    - `Label`: `dev.cobblesmith.model-listener`
    - `ProgramArguments`: `["$HOME/.local/opt/cobble/current/cobble-ml", "serve", "--socket-activated"]`
    - `RunAtLoad`: `false`
    - `KeepAlive`: `false`
    - `Sockets.CobbleModelListener`: `{ SockNodeName: "127.0.0.1", SockServiceName: "30000", SockType: "stream" }`
  - For local development and testing, `cobble-ml serve --port <N>` binds `127.0.0.1:<N>` directly (refusing `0.0.0.0` or non-loopback interfaces).
  - When dormant, **no `cobble-ml` process runs** (0 MB RAM). On the first TCP connection, `launchd` starts `cobble-ml serve --socket-activated`, which calls `launch_activate_socket("CobbleModelListener", ...)` and hands the pre-bound file descriptor into `SwiftNIO` `ServerBootstrap.withBoundSocket(fd)` wrapping `HummingbirdCore`'s `HTTP1Channel`.
  - **Lazy per-model loading:** Waking the **Model Listener** for one route loads only the single model requested by that route through `CoalescedLoad` (for example, `/v1/embeddings` loads only `EmbeddingGemma 2` Text; `Parakeet Ultra` and TTS remain unloaded at 0 MB until requested).
  - One ANE serial actor and one GPU serial actor prevent concurrent graph thrashing.
  - **Uniform idle exit:** The listener exits with status `0` (returning the socket to `launchd`) once `ml.listenerIdleTimeout` (default `"15m"`, configurable in `~/.config/cobble/config.json`) elapses with zero in-flight requests.
- **Cold-compile handling:**
  - `cobble ml warm` compiles `.mlpackage` bundles into cached `.mlmodelc` directories and deletes the source `.mlpackage` afterward once verified.
  - If a live request hits an uncompiled model (for example after a macOS update clears the ANE cache), `cobble-ml` starts one background compile via `CoalescedLoad` and responds immediately with HTTP `503 Service Unavailable` and `Retry-After: 30` (provisional pending Open Question 3 measurement) so clients retry instead of timing out past 120 s.
- **Security model (compute-only loopback boundary):**
  - Bound to `127.0.0.1:30000` only. Reject any request with a non-loopback `Host` header (`403`) or any `Origin` header (`403`) so browser pages cannot reach the listener.
  - Accept **bytes only** (JSON text or `multipart/form-data` audio uploads capped at 100 MB, returning `413` above the cap). Never accept local filesystem paths, never hold a **Scope Token**, and never read Apple stores or `semantic-index.sqlite`.
  - Because all routes are compute-only and any process under the same macOS user can already reach loopback, no `0600` bearer token file is added.
- **HTTP API surface:**

| Endpoint | Request / Response Contract |
| --- | --- |
| `POST /v1/embeddings` | OpenAI-compatible JSON (`input`, `model`). Model ID `embeddinggemma-2-coreml-<rev>` performs **raw pass-through with zero automatic prefixing**. Returns 768-d L2-normalized floats, `usage.prompt_tokens`, and `X-Embedding-Windowed: true` whenever >512-token sliding-window pooling runs. |
| `POST /v1/audio/speech` | OpenAI-compatible JSON (`input`, `model`, `voice`, `response_format`). Supports `wav` (uncompressed PCM WAV) and `caf` / `opus` (native `AudioToolbox` `.caf` Opus). Returns `400 unsupported_audio_format` for `mp3` or `aac`. Defaults to `Phonon 31m` (`Apache-2.0`); exposes `kokoro-v3` (standard Kokoro v3 default, beta folded all-ANE generator behind `--kokoro-folded` / `ml.kokoroFoldedGenerator: true`). Returns `501 capability_not_built` if built without `MLAudioTTS`. |
| `POST /v1/audio/transcriptions` | OpenAI-compatible `multipart/form-data` parsed by `swift-multipart-kit` (100 MB body cap; `413` above cap). Form fields: `file` (required audio bytes), `model` (optional, defaults to `parakeet-ultra`), `language` (optional ISO-639-1), `response_format` (`json` or `verbose_json`, default `json`). Decodes audio via `MediaAudioDecoder` and runs warm `Parakeet Ultra` through `CoalescedLoad`, returning `{text, language?, durationSeconds?, segments?, words?}`. |
| `GET /health` | Flat JSON `{status, version, commit, pid, uptimeSeconds, residentBytes, idleSecondsRemaining, traits, compilingModels, loadedModels: [{id, computeUnits, idleSeconds}]}`. |
| `GET /v1/models` | OpenAI-compatible model list reporting installed/cached Core ML and `FluidAudio` model IDs and pinned Hugging Face commit SHAs. |

- **User-facing `cobble speak` CLI contract:**
  - `cobble speak <text | --text-file path> --out <path> [--model phonon31m|kokoro-v3] [--voice <id>] [--format wav|caf] [--kokoro-folded] [--offline]`
  - Writes audio bytes to `--out` (never raw binary to `stdout`) and prints ADR 0012 JSON `{path, format, model, voice, durationSeconds, bytes}` on `stdout`. Routes through `MLBridge` (using the **Model Listener** when installed, else one-shot `cobble-ml speak`).

### 4. Core ML Manager Extraction, Cache Layout, and Dynamic-Bucket `D3Manager` (`CobbleMLModels`)

- **Vendored Apache-2.0 managers:** Adapt the ~2.5k LOC of `EmbeddingGemma2/`, `SigLIP2/`, and `D3/` from `FluidUse v0.4.0` directly into `Sources/CobbleMLModels/` with upstream commit SHA and Apache-2.0 attribution recorded in `THIRD_PARTY_NOTICES.md`. This eliminates `FluidUse`'s untraited `FluidAudio` dependency and ~30 demo targets.
- **Model cache layout and manifest (`ModelManifest.swift` + `ModelCacheManager.swift`):**
  - Core ML weights live at `~/Library/Caches/Cobblesmith/models/<repo-slug>/<commit-sha>/` (downloaded via `URLSession` and verified by SHA-256 against `ModelManifest.swift`; `FluidAudio` continues to use `~/Library/Application Support/FluidAudio/Models/`).
  - `cobble ml warm [--models embeddings,asr,tts,siglip2,d3-mini]` defaults to `embeddings,asr` (plus `tts` if `MLAudioTTS` is compiled — ~1.2 GB total). `siglip2` (~400 MB) and `d3-mini` (~16 GB) stay opt-in via `--models` so default `warm` does not surprise disk usage. `--offline` disables all downloads and returns `model_not_cached`.
  - After compiling `.mlpackage` -> `.mlmodelc` and verifying the compiled bundle, `warm` deletes the source `.mlpackage` to avoid 2× disk footprint.
  - `cobble ml prune` deletes any directory under `~/Library/Caches/Cobblesmith/models/` whose `<commit-sha>` is not referenced by the current `ModelManifest.swift`.
- **Hardware placement (fixed at load time):**
  - `EmbeddingGemma 2` Text: `.cpuAndNeuralEngine` (ANE target, upstream M5 Pro benchmark: 644 texts/s via `pack_256`).
  - `EmbeddingGemma 2` Audio / Vision (Slice 7): `.cpuAndGPU`.
  - `SigLIP 2 Base-256`: `.cpuAndGPU` (upstream M5 Pro benchmark: `3.5 ms`/image, zero ANE contention; unload the 539 MB text tower immediately after embedding the active label set).
  - `Decision 3.0 mini` (`FluidInference/d3-coreml`, `mini/`): `.cpuAndGPU` (text + image only; no video).
- **Sliding-window text embeddings (`WindowedTextEmbedder.swift`, Slice 4):**
  - Enabled unconditionally whenever total token count (including any caller-supplied prefix) exceeds 512 Gemma tokens.
  - Parameters: window size `450` tokens, stride `386` tokens (`64`-token overlap), keeping any non-empty final tail window without dropping tokens. Keep any detected leading `title: ... | text: ` or `task: ... | query: ` prefix only on window 0 (never synthesize a prefix on later windows). Embed each window on ANE, compute the arithmetic mean, L2-normalize the result, and set `X-Embedding-Windowed: true`.
- **Dynamic bucket loading in `D3Manager` (Slice 7):**
  - Replace eager 6-bucket loading with an actor cache keyed by bucket ID (`text: [E256, E640, E1536]`, `vision: [P320, P1536, P3072]`). Each call tokenizes first, picks the smallest bucket that fits (failing with `input_too_long` above `E1536`), loads only that bucket through `SmithCore`'s `CoalescedLoad`, and records a last-used timestamp for `ml.d3BucketIdleTimeout` (default `"5m"` in `~/.config/cobble/config.json`) eviction during multi-item batch runs (one-shot `cobble classify` frees RAM immediately on process exit).
- **User-facing `cobble classify` CLI contract (Slice 7):**
  - `cobble classify --schema choice|noul|score --options <json> [--text <str> | --text-file <path>] [--image <path>]`
  - Prints ADR 0012 JSON `{kind, winner?, probability?, probabilities, bucket, modelRevision}`.

### 5. Privacy-Preserving Semantic Index (`CobbleSemanticIndex` inside `cobble`)

- **Isolation and ownership invariant:**
  - `CobbleSemanticIndex` sits inside `cobble`'s zero-ML target graph and depends only on `SmithCore`, `SmithSQLite`, `SmithMLContract`, and `Accelerate` — **zero `Cobble*` Apple-domain imports and zero ML frameworks**.
  - Keeping storage, SQL filtering, **Scope Token** enforcement (`Sources/SmithCore/ScopePolicy.swift`, `Sources/SmithCore/ScopeStore.swift`), and live hydration inside `cobble` eliminates circular `cobble -> cobble-ml -> cobble` calls, keeps **Scope Tokens** out of `cobble-ml`, and lets hydration reuse one warm **Permission Host** connection.
  - Extract `Sources/CobbleMail/MailBodyIndexDatabase.swift` into shared `Sources/SmithSQLite/SmithSQLiteWritableDatabase.swift` (reusing existing `SmithSQLiteValue` `.blob` and `.real` cases, `BEGIN IMMEDIATE` transactions, and `0600` + `isExcludedFromBackup` file creation) and migrate `CobbleMail` to it in Slice 5 so writable SQLite has one owner.
- **Storage layout (`~/.local/state/cobble/semantic-index.sqlite`, `0600`, backup-excluded via `URLResourceValues.isExcludedFromBackup`):**
  - **Privacy posture (ADR 0013):** Stores zero plaintext **Email** or **Message** bodies. Unencrypted 768-d vectors and item metadata (`source_id`, `account_scope`, `updated_at`) are protected by `0600` file permissions and FileVault as an accepted v1 risk.
  - **Three tables (`schema_version = 3`):**
    1. `index_meta (key TEXT PRIMARY KEY, value TEXT)` — stores `schema_version`, per-domain/per-account `synced_at` watermarks, and incremental cursors (`cursor:messages`). Any `schema_version` mismatch triggers a full rebuild.
    2. `index_items (item_key TEXT PRIMARY KEY, domain TEXT NOT NULL, account_scope TEXT NOT NULL, source_id TEXT NOT NULL, chunk_id TEXT NOT NULL DEFAULT '', span_start INTEGER, span_end INTEGER, updated_at INTEGER NOT NULL, content_hash BLOB NOT NULL, media_hash BLOB, text_complete INTEGER)` — indexed on `(domain, account_scope)` and `(domain, account_scope, source_id)`.
    3. `index_vectors (item_key TEXT NOT NULL, vector_space_id TEXT NOT NULL, modality TEXT NOT NULL DEFAULT 'text', vec_768 BLOB NOT NULL, PRIMARY KEY (item_key, vector_space_id, modality))` — stores 768-d L2-normalized floats tagged with `vector_space_id` (`<model_rev>:768:<prefix_hash>`). Queries refuse to compare mismatched `vector_space_id` rows.
- **Per-domain ingestion specification (`cobble search index sync [--domain mail,messages,memos,photos,calendar,reminders,contacts]`):**
  - **Default domains when `--domain` is omitted:** all seven domains (`mail`, `messages`, `memos`, `photos`, `calendar`, `reminders`, `contacts`) intersected with the caller's **Scope Token** grants (soft-skipping ungranted TCC domains with a warning on default sync while failing closed when explicitly requested via `--domain`). `--include-media` remains opt-in for GPU pixel and raw-audio vectors.
  - **Canonical prefixes (feeding `prefix_hash`):** query prefix `"task: search result | query: "`, document prefix `"title: <title-or-none> | text: "`.
  - **Multi-slice chunking, cursors, and tombstoning:** `item_key = "<domain>:<account_scope>:<source_id>"` (or `"<domain>:<account_scope>:<source_id>#<chunk_id>"` for additional/session slices), `content_hash = SHA-256(canonical_text)`. Conversations backfill full history (skipping self-chats, detected when the only participant is the chat's own `last_addressed_handle` or `account_login`, and Conversations matched by `ml.searchExcludeConversations`, which the next sync also deletes from the index) into 3-hour / ~900-character **Turn** slices (`span_start`..`span_end`), tracking `cursor:messages` for incremental updates, rewinding to the original start of any slice crossed by the cutoff, and hydrating matched `[spanStart, spanEnd]` windows live; Emails batch-read local `.emlx` bodies in 900-character slices up to 3,600 characters (skipping unchanged Emails with fully indexed bodies and avoiding redundant Contacts resolution); Voice Memos transcribe un-transcribed local recordings in memory with `Parakeet Ultra` (`--inline`); Photos index captions, keywords, named **Persons**, **Albums**, places, scene/document labels, and Live Text OCR (`psi 1203` / `leo 4120`). Whole-record domains deduplicate multi-slice matches by maximum slice score (`max-sim`). The index keeps partial Email and Voice Memo text searchable. It marks a record complete after every expected slice is stored. Explicit sync retries incomplete text for unchanged records. Automatic catch-up leaves those records searchable with their existing slices. If a body or transcript is unavailable during a sync, the index keeps any existing text slices. A summary or title can stand in until the first text slices are available. An inline Conversation read failure skips the hit and preserves its slice. A successful read with zero Turns removes only that slice.

| Domain | Included by Default | Source Command (via Permission Host) | Embedded Fields | `account_scope` |
| --- | :---: | --- | --- | --- |
| `mail` | Yes | `cobble mail search --all` + `mail read --ids` | Subject + **Sender** + sliced local `.emlx` body | **Mail Account** alias |
| `messages` | Yes | `cobble messages index-scan` + `thread --since/--before` | **Conversation** title + 3-hour / 900-char **Turn** slices | `"default"` |
| `memos` | Yes | `cobble memos list --all` + `Parakeet Ultra` fallback | Voice Memo title + embedded or in-memory ASR transcript slices | `"default"` |
| `photos` | Yes (`--include-media` opt-in for pixels) | `cobble photos query --all --include-search-labels` | Title + caption + keywords + **Persons** + **Albums** + places + scene/document labels + Live Text OCR | `"default"` |
| `calendar` | Yes | `cobble calendar events --all-calendars --all` | **Event** title + **Calendar** + location + notes + URL | `"default"` |
| `reminders` | Yes | `cobble reminders list --all-lists --state all --limit 500`, cursor-paged | **Reminder** title + **Reminder List**/**Section** + tags + notes (first 500 characters) + open **Subtasks** | `"default"` |
| `contacts` | Yes | `cobble contacts find "" --all` | **Contact Card** display name + nickname + organization + **Handles** | `"default"` |

- **Query and hydration flow (`cobble search "<query>" [--domain …] [--since <bound>] [--before <bound>] [--no-sync] [--limit 25] [--account <alias>]`):**
  1. Resolve allowed domains and accounts from `ScopePolicy.swift` / `ScopeStore.swift` intersected with `--domain` and `--account`. When an initialized v3 index is older than `ml.searchAutoSyncAfterMinutes` (default `15`) and `--no-sync` is omitted, run an incremental delta sync first. Return `search_index_not_ready` (`retrySafe: true`) if no indexed vectors exist for the allowed scope.
  2. Call `MLBridge` (`POST /v1/embeddings` on the **Model Listener** or `cobble-ml embed` fallback) with the canonical query prefix to get the 768-d query vector.
  3. Filter `index_items` + `index_vectors` in SQL by `domain`, `account_scope`, `vector_space_id`, and optional `--since` / `--before` bounds (`COALESCE(span_end, updated_at) >= ?`, `COALESCE(span_start, updated_at) <= ?`).
  4. Score all matching `vec_768` blobs via `Accelerate` `vDSP_dotpr`, keeping the highest-scoring slice per `source_id` for whole-record domains and distinct dated session slices for `messages`.
  5. Hydrate top candidates over one warm **Permission Host** connection (using `messages thread --since <spanStart> --before <spanEnd+1> --all` for sliced **Conversations**), dropping deleted or scope-denied items and tombstoning disappeared records or empty deleted slices.
  6. Print ADR 0012 slim JSON `{domain, account?, id, score, spanStart?, spanEnd?, item}` and emit a line-1 warning if `now - syncedAt > ml.searchStaleAfterHours` (default `24`, configurable in `~/.config/cobble/config.json`).
- **Index lifecycle commands:** `cobble search index status`, `cobble search index sync [--domain …]`, and `cobble search index rebuild` emit flat singleton JSON objects (added to ADR 0012's flat-singleton list) carrying `syncedAt`, counts per domain, `vectorSpaceId`, and any staleness warning.

### 6. GPU `SigLIP 2` Photo Label Scoring Pipeline

- **Preview export seam:** Add optional `maxDimension: CGFloat = Self.maxDimension` to `PhotoKitPreviewExporter.render(assetID:allowNetwork:timeoutSeconds:maxDimension:)` (`Sources/CobblePhotos/Export/PhotoKitPreviewExporter.swift`) and `--max-size <px>` on `cobble photos export --variant preview` (capping the longest edge at `<px>` pixels). Keep `PhotosFaceCropExporter.swift` unchanged.
- **Batch execution (`cobble photos score --labels <csv> [--ids <csv> | --since <window> | --album <name>] [--limit <N>] [--threshold <0..1>] [--max-size 512]`):**
  1. `cobble` resolves matching **Media Asset** IDs via `Cobblesmith.app` (or uses explicit `--ids`).
  2. In bounded batches (default 32 **Media Assets** per batch), `Cobblesmith.app` exports temporary `512 px` (longest edge) JPEG previews into a private `0700` temp directory.
  3. `cobble` invokes `cobble-ml score-photos`, which embeds the active label set once on `SigLIP 2`'s text tower, immediately unloads the 539 MB text tower, scores all previews on GPU (upstream M5 Pro benchmark: `3.5 ms`/image), and returns results; `cobble` deletes each batch's temporary JPEGs in a `defer` block before starting the next batch.
  4. Output is read-only ADR 0012 slim JSON `{mediaAssetId, label, score, degraded?, modelRevision, labelSetHash}` where `--threshold` filters emitted rows (default `0.0` = emit all), `labelSetHash` is SHA-256 of sorted normalized labels, and `degraded` is `Bool?` (`true` only when PhotoKit's `.fastFormat` fallback ran). Output pipes into `jq` -> `cobble photos album add "Receipts Review"` (following [ADR 0007](../adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md)'s reversible review-**Album** pattern) or `cobble photos edit --add-keyword`.
  5. Note: Built-in Apple Photos media subtypes (such as `screenshot`) and `PhotosSearchIndexReader` scene labels already cover standard categories; `SigLIP 2` targets arbitrary custom zero-shot prompts (such as `"receipt,whiteboard,blurry,handwritten-note"`).

### 7. Observability, Diagnostics, and CI

- **Structured logging:** Add `os.Logger(subsystem: "dev.cobblesmith.ml", category: …)` plus `OSSignposter` intervals for model compile, model load, `D3` bucket load/eviction, and HTTP requests (keeping CLI `stdout` ADR 0012 JSON and `stderr` quiet on success).
- **Passive `cobble doctor` integration:** Extend `Sources/SmithCore/DoctorAndAuthorize.swift`, `Sources/SmithCore/DoctorAndAuthorizeServices.swift`, and `Tests/SmithCoreTests/DoctorJSONCompatibilityTests.swift` with an `ml` JSON object `{binaryPath?, commit?, versionMatches, traits, licenses, cachedModels, listener: {plistInstalled, running, pid?, health?}, semanticIndex: {present, syncedAt?, vectorSpaceId?}}`. To stay passive, `cobble doctor` runs `launchctl print gui/<uid>/dev.cobblesmith.model-listener` first and calls `GET /health` **only** when a live PID is already reported — never waking a dormant socket or triggering downloads.
- **CI matrix:** Keep existing macOS 27 default build/test/lint jobs validating `swift build --product cobble` + `swift test` + `swiftlint --strict` + `swift package plugin --allow-writing-to-package-directory swiftlint --strict`, and add an `all-traits` macOS 27 job running `swift build --product cobble-ml --traits MLAudioTTS` and `swift test --traits MLAudioTTS` with synthetic test doubles (zero Hugging Face downloads).

--------------------------------------------------------------------------------

## Alternatives Considered

### Alternative A: Adding opt-in traits directly onto the single `cobble` executable product

- **Pros:** Keeps one installed binary (`cobble`) and avoids inter-process communication for local ML commands.
- **Cons:** SwiftPM traits apply across the build graph, and `scripts/install-macos.sh` copies and signs `cobble` inside `Cobblesmith.app`. Enabling FluidAudio's `TTS` trait links GPL-3.0-or-later `LuxTtsG2pResources` into the **Permission Host**, unsigned builds fail the mutual `LOCAL_PEERTOKEN` check ([ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)), and heavy Core ML / Metal workloads sit inside the **Permission Host** (which stays resident up to its 2-hour idle timeout per ADR 0004) alongside active **Write Lanes**.
- **Reason for Rejection:** Breaks copyleft isolation and crash isolation for the signed **Permission Host**.

### Alternative B: Hosting Core ML, TTS, and the Semantic Index in a separate private repository

- **Pros:** Isolates multi-GB model code, opt-in `MLAudioTTS` traits, and local search indexing completely outside the public `Cobblesmith` repository.
- **Cons:** Duplicates CLI installation (`scripts/install-macos.sh`), `cobble doctor`, `cobble schema`, and release coordination across two separate Swift repositories.
- **Reason for Rejection:** Splits the unified CLI and installer contract; keeping `cobble-ml` as an opt-in executable product inside the `Cobblesmith` package preserves one build, one schema surface, and clear license notices while isolating `Cobblesmith.app` completely (per author decision).

### Alternative C: Keeping `FluidAudio` (`Parakeet Ultra`) inside `cobble` while putting warm ASR and Core ML in `cobble-ml`

- **Pros:** Keeps `--engine fluid` available in `--product cobble`-only builds without building `cobble-ml`.
- **Cons:** Leaves `FluidAudio` statically linked into `Cobblesmith.app`, duplicates `FluidAudio` ownership and version management across two targets, and enlarges the **Permission Host** binary (while `AppleSpeechTranscriptionEngine` via `--engine apple` already provides zero-ML transcription inside `cobble`).
- **Reason for Rejection:** Leaves ML dependencies inside `Cobblesmith.app` with dual runtime ownership; moving all `FluidAudio` code into `cobble-ml` keeps one ML runtime owner and zero ML dependencies in `Cobblesmith.app` (per author decision).

### Alternative D: Persistent `KeepAlive` `launchd` daemon or warm ML service inside `Cobblesmith.app`

- **Pros:** Eliminates the ~0.3–2 s reload from cached `.mlmodelc` on the first request after idle periods.
- **Cons:** Holds ~1.3 GB (embeddings + audio) to ~5 GB (with 1 lazy `d3-mini` bucket) of unified memory indefinitely when idle, and running inside `Cobblesmith.app` mixes incompatible crash and lifecycle domains.
- **Reason for Rejection:** `launchd` socket activation with idle exit achieves 0 MB idle RAM while keeping models warm across bursts for both HTTP clients and CLI commands.

### Alternative E: Hand-rolled HTTP/1.1 + multipart parser on raw `Network.framework` (or `Vapor 4`)

- **Pros:** `Network.framework` adds zero SwiftPM dependencies; `Vapor 4` has broad community adoption.
- **Cons:** `Network.framework` exposes raw TCP streams with no HTTP/1.1 keep-alive or `multipart/form-data` parser for `/v1/audio/transcriptions`, raising protocol-bug risk. `Vapor 4` brings heavier pre-Swift-6 `EventLoopFuture` APIs than needed for five local routes.
- **Reason for Rejection:** `Hummingbird 2` (`SwiftNIO` + `swift-http-types` + `swift-multipart-kit`) scoped inside `cobble-ml` provides standard Swift 6 HTTP and multipart handling while keeping `SwiftNIO` completely out of `cobble` and `Cobblesmith.app` (per author decision).

### Alternative F: Apple built-in ML frameworks (`NaturalLanguage`, `AVSpeechSynthesizer`, `Vision` / `PhotosSearchIndexReader`) instead of Core ML / `FluidAudio`

- **Pros:** Zero external model downloads and zero third-party SwiftPM dependencies.
- **Cons:** `NaturalLanguage` sentence embeddings lack 768-d cross-modal audio/vision parity and OpenAI-compatible serving; `AVSpeechSynthesizer` voices sound synthetic compared to neural `Phonon 31m` / `Kokoro` v3; and `Vision` / `PhotosSearchIndexReader` cover fixed Apple scene categories rather than arbitrary user-defined zero-shot prompts. (Apple's `Speech` framework is already retained in `cobble` as `--engine apple`.)
- **Reason for Rejection:** Cannot meet neural TTS quality, 768-d OpenAI-compatible embeddings, or arbitrary zero-shot photo labeling requirements; Apple's `Speech` and `PhotosSearchIndexReader` remain used where they fit (`--engine apple` and standard Photos scene indexing).

### Alternative G: XPC or Unix domain socket transport instead of loopback HTTP

- **Pros:** Avoids TCP port binding and browser `Origin` considerations.
- **Cons:** Standard OpenAI-compatible local tools speak HTTP to `http://127.0.0.1:<port>/v1` and cannot talk to a custom Unix socket or Mach XPC service without adding a separate HTTP proxy.
- **Reason for Rejection:** Loopback HTTP (`127.0.0.1:30000`) with `Host`/`Origin` `403` enforcement serves both local OpenAI-compatible HTTP clients and `cobble`'s `URLSession`-based `MLBridge` directly without an extra proxy.

### Alternative H: Importing `FluidInference/FluidUse` wholesale as a SwiftPM dependency

- **Pros:** Pulls upstream `EmbeddingGemma2`, `SigLIP2`, and `D3` managers without vendoring files.
- **Cons:** `FluidUse v0.4.0` declares `swift-tools-version: 6.0`, depends on untraited `FluidAudio` (transitively activating GPL-3.0 `LuxTtsG2pResources`), includes ~30 demo targets, and eagerly loads all six `d3-mini` buckets (~16 GB) in `D3Manager.load()`.
- **Reason for Rejection:** Adapting the ~2.5k LOC of the three Apache-2.0 managers into `CobbleMLModels` (with `THIRD_PARTY_NOTICES.md` attribution) eliminates the transitive GPL trap and enables dynamic per-bucket `D3` loading immediately.

### Alternative I: Storing plaintext in the Semantic Index (via `GRDB` / `sqlite-vec`) or adding per-vector Keychain AES-GCM encryption

- **Pros:** Plaintext storage returns snippets without hydrating through the **Permission Host**; per-vector AES-GCM encryption hardens vectors against same-user disk reads.
- **Cons:** Storing plaintext **Emails** and **Messages** in an ordinary `0600` file leaks raw inbox bodies outside Full Disk Access and **Scope Tokens**, leaves deleted-item ghosts until re-sync, and pulls ~40k+ LOC of `GRDB`. Conversely, per-vector AES-GCM encryption adds key-management complexity without stopping a same-user process that can already invoke `cobble` or read the Keychain item once unlocked.
- **Reason for Rejection:** A zero-plaintext three-table `SmithSQLite` index protected by `0600` permissions + FileVault, with live hydration via the **Permission Host** under the caller's **Scope Token**, balances privacy and simplicity for v1 (per-vector encryption remains deferred until a stronger threat model is needed).

### Alternative J: Adding `--semantic` or `--vector` flags onto existing domain `search` commands

- **Pros:** Shorter command for single-domain semantic search (`cobble mail search "..." --semantic`).
- **Cons:** Mixes live exact Apple-store queries and domain grammars (such as fail-fast Mail operators) with an asynchronous approximate index, splits each domain's `cobble schema` output contract ([ADR 0012](../adr/0012-slim-single-json-output-contract.md)), and risks circular ingestion.
- **Reason for Rejection:** Preserving exact live semantics on existing domain commands requires a dedicated `cobble search --domain …` surface.

### Alternative K: Built-in `--apply` photo mutation flag inside `SigLIP 2` photo scoring

- **Pros:** One command to score and tag or file **Media Assets**.
- **Cons:** Auto-writing iCloud-synced keywords across hundreds of **Media Assets** is hard to undo if a threshold is loose, and duplicates the existing Photos **Write Lane**, `--dry-run`, and **Write Receipts**.
- **Reason for Rejection:** `cobble photos score` stays read-only and pipes JSON into existing `cobble photos album add` (preferring reversible review **Albums**) or `cobble photos edit`.

### Alternative L: Tracking `FluidAudio` `main` via a `branch:` pin in `Package.swift`

- **Pros:** Picks up post-`v0.18.5` `Kokoro` v3 commits immediately without waiting for a release tag.
- **Cons:** Breaks reproducible builds, exposes transcription to untagged commits, and violates SwiftPM's rule against versioned packages depending on floating branch pins.
- **Reason for Rejection:** Tagged version ranges (`from: "0.18.5"`, bumped to `"0.18.6"` once tagged) preserve reproducible builds while keeping the beta folded `Kokoro` v3 generator behind a runtime flag.

### Alternative M: Eager all-bucket `d3-mini` loading (~16 GB), dynamic `SigLIP 2` ANE-to-GPU spill, or monolithic `LFM3-Audio-2B`

- **Pros:** Eager loading avoids patching `D3Manager`; `LFM3-Audio-2B` bundles ASR and TTS in one model.
- **Cons:** Eager loading wastes ~11 GB RAM on unused size buckets; Core ML `MLModelConfiguration.computeUnits` is fixed at load time so dynamic ANE-to-GPU spill is impossible without double-loading; `LFM3-Audio-2B` enforces a single-context lock, uses 960 ms streaming chunks, offers only 2 voices, and carries a revenue-capped license (`<$10M`).
- **Reason for Rejection:** Dynamic per-bucket `D3` loading cuts resident RAM to ~4–5 GB, loading `SigLIP 2` directly on `.cpuAndGPU` eliminates ANE contention with zero dual-load logic, and `Phonon 31m` / `Kokoro` v3 + `Parakeet Ultra` avoid `LFM3`'s context lock and license cap.

--------------------------------------------------------------------------------

## Risks & Mitigations

| Risk / Failure Mode | Impact | Mitigation |
| --- | --- | --- |
| **1. Unreleased `FluidAudio` `0.18.6` tag** | Folded all-ANE `Kokoro` v3 generator is not yet in `0.18.5`. | Target tagged `from: "0.18.5"` today (`Phonon 31m` + `Parakeet Ultra` + `Nemotron-3` work immediately); bump floor to `"0.18.6"` once tagged and gate folded `Kokoro` v3 behind `--kokoro-folded` / `ml.kokoroFoldedGenerator: true`. |
| **2. Hugging Face model availability / upstream weight churn** | Model downloads fail or silently change vector distributions. | Pin exact repo IDs, commit SHAs, and SHA-256 digests in `ModelManifest.swift`; support `--offline` using cached `.mlmodelc` bundles; include `<model_rev>` in `vector_space_id`. |
| **3. Multi-GB model disk footprint** | Default `warm` could consume ~18 GB or 2× space if `.mlpackage` files remain on disk. | Default `cobble ml warm` downloads only `embeddings,asr` (+ `tts` if built, ~1.2 GB), keeping `siglip2` (~400 MB) and `d3-mini` (~16 GB) opt-in; delete source `.mlpackage` after `.mlmodelc` verification; expose `cobble ml prune`. |
| **4. Semantic Index sync cost on large mailboxes or Photo Libraries** | Initial sync takes minutes if every domain is embedded unconditionally. | Default `cobble search index sync` to text-first domains (`mail`, `messages`, `memos`), keeping `photos` opt-in; skip unchanged items via `content_hash = SHA-256(canonical_text)` and batch texts (`batch_size <= 32`). |
| **5. Long Emails or transcripts exceeding 512 Gemma tokens** | Naive truncation drops the second half of receipts or threads. | Enable deterministic sliding-window mean pooling (`450`-token windows, stride `386`, `64`-token overlap) unconditionally in Slice 4 for inputs > 512 tokens. |
| **6. Temporary Voice Memo copies outside Full Disk Access** | Uncleaned temp audio files expose private recordings on disk. | `Cobblesmith.app` stages audio into `0700` dir / `0600` file under `NSTemporaryDirectory()/cobble-memo-stage-<uuid>/`, and `TranscribeCommand` removes `tempDir` in a `defer` block on both success and failure (verified by `VoiceMemoStagingTests`). |
| **7. Large audio uploads on `/v1/audio/transcriptions`** | Oversized multipart payloads exhaust RAM. | Enforce a 100 MB request body cap in `CobbleModelListener` returning HTTP `413` above the limit; direct callers with multi-hour recordings to `cobble transcribe` local files. |
| **8. Head-of-line blocking on the single ANE serial actor** | A large embedding batch can briefly delay a concurrent TTS request on ANE. | Keep client embedding batches bounded (`batch_size <= 32`, ~50 ms/batch on M5 Pro) and load `SigLIP 2` on `.cpuAndGPU`; avoid building a custom priority scheduler unless real latency proves it necessary. |
| **9. Third-party license drift (opt-in copyleft `TTS` trait)** | Accidental GPL linkage into `Cobblesmith.app` or undocumented weight licenses. | Isolate `MLAudioTTS` inside `cobble-ml` only, enforce zero-ML boundary tests + SwiftLint `#if MLAudioTTS` ban + `nm` symbol checks, and maintain the Model Inventory & License Table below and `THIRD_PARTY_NOTICES.md`. |

### Model Inventory & License Table

| Model | Role | Compute Unit | License | Pinned Source |
| --- | --- | --- | --- | --- |
| `EmbeddingGemma 2` Text | 768-d text embeddings (HTTP + Semantic Index) | `.cpuAndNeuralEngine` | Gemma Terms of Use (weights) / Apache-2.0 (Core ML wrapper) | `FluidInference/embeddinggemma-2-coreml` (commit SHA pinned in `ModelManifest.swift`) |
| `EmbeddingGemma 2` Audio / Vision *(Slice 7)* | Optional multimodal embeddings | `.cpuAndGPU` | Gemma Terms of Use / Apache-2.0 wrapper | `FluidInference/embeddinggemma-2-coreml` (pinned SHA) |
| `Parakeet Ultra` | Offline & warm ASR (`cobble transcribe`, `/v1/audio/transcriptions`) | `.cpuAndNeuralEngine` (`FluidAudio`) | CC-BY-4.0 / Apache-2.0 (`FluidAudio`) | `FluidAudio` (`from: "0.18.5"`) |
| `Nemotron-3` | Speaker diarization (`cobble transcribe --diarize`) | `.cpuAndNeuralEngine` (`FluidAudio` `Diarizer`) | NVIDIA Open Model / Apache-2.0 (`FluidAudio`) | `FluidAudio` (`from: "0.18.5"`, `Diarizer` trait) |
| `Phonon 31m` *(opt-in `MLAudioTTS`)* | Default neural TTS (`/v1/audio/speech`, `cobble speak`) | `.cpuAndNeuralEngine` (`FluidAudio` `TTS`) | Apache-2.0 (weights); `FluidAudio` `TTS` trait links GPL-3.0-or-later / CC-BY-SA-4.0 `LuxTtsG2pResources` | `FluidAudio` (`TTS` trait) |
| `Kokoro` v3 *(opt-in `MLAudioTTS`)* | Optional neural TTS (folded all-ANE behind `--kokoro-folded`) | `.cpuAndNeuralEngine` (`FluidAudio` `TTS`) | Apache-2.0 (weights); `FluidAudio` `TTS` trait links GPL-3.0-or-later / CC-BY-SA-4.0 `LuxTtsG2pResources` | `FluidAudio` (`from: "0.18.6"` once tagged) |
| `SigLIP 2 Base-256` | Zero-shot **Media Asset** label scoring (`cobble photos score`) | `.cpuAndGPU` | Apache-2.0 | `FluidInference/siglip2-base-patch16-256-coreml` (pinned SHA) |
| `Decision 3.0 mini` *(Slice 7)* | Dynamic-bucket text + image classification (`cobble classify`) | `.cpuAndGPU` | Apache-2.0 | `FluidInference/d3-coreml` (`mini/`, pinned SHA) |

--------------------------------------------------------------------------------

## Non-Functional Requirements

- **Security & Privacy:**
  - `Cobblesmith.app` holds all macOS TCC approvals; `cobble-ml` holds zero TCC approvals and never opens Apple SQLite databases directly.
  - The **Model Listener** binds to `127.0.0.1:30000` only, rejects non-loopback `Host` and any `Origin` header (`403`), accepts zero filesystem paths, and caps multipart upload bodies at 100 MB (`413`).
  - `~/.local/state/cobble/semantic-index.sqlite` is created `0600`, excluded from Time Machine and iCloud backups, stores zero plaintext **Email** or **Message** bodies (unencrypted 768-d vectors and item metadata protected by `0600` + FileVault as an accepted v1 risk in ADR 0013), filters `domain` and `account_scope` in SQL inside `cobble`, and hydrates live text through the **Permission Host** under the caller's **Scope Token**.
  - Public repository safety: zero personal names, real **Handles**, local home paths, private tracker IDs, or private tool references in committed code, tests, fixtures, ADRs, or **Shipped Skills**.
- **Performance & Resource Budgets:**
  - **Recommended hardware:** ≥ 16 GB unified memory for embeddings, audio, and `SigLIP 2`; ≥ 32 GB unified memory for concurrent `d3-mini` buckets.
  - **Idle RAM when dormant:** **0 MB** (`launchd` socket activation; no resident `cobble-ml` process).
  - **Resident RAM when warm (targets):** ~1.3 GB with embeddings + audio loaded; up to ~5 GB with one lazy `d3-mini` bucket loaded (compared to ~16 GB if stock eager `d3-mini` loads all 6 buckets).
  - **Throughput / latency benchmarks & targets:** `< 1 ms` loopback HTTP overhead *(target)*; `EmbeddingGemma 2` Text ~644 texts/s on ANE *(upstream M5 Pro benchmark)*; `SigLIP 2` ~3.5 ms/image on GPU *(upstream M5 Pro benchmark)*; `Phonon 31m` ~20 ms first audio / 19–25× real time *(upstream M5 Pro benchmark)*; `d3-mini` ~160 ms/question *(upstream M5 Pro benchmark)*.
  - **Configurable timeouts (`~/.config/cobble/config.json`):** `ml.listenerIdleTimeout` (default `"15m"`), `ml.d3BucketIdleTimeout` (default `"5m"`), `ml.searchStaleAfterHours` (default `24`), `ml.kokoroFoldedGenerator` (default `false`).
  - **Disk hygiene:** `cobble ml warm` deletes source `.mlpackage` bundles after verifying `.mlmodelc`; `cobble photos score` deletes temporary `512 px` JPEG batches immediately after each 32-asset batch.
- **Rollout & Rollback:**
  - **Optional Slice 0 operational stopgap (outside PRs):** Keep an external `llama-server` running on port `30000` with zero repository changes until Slice 2 is verified.
  - **Rebuild & rollback for existing local vector stores:** Back up any existing local vector store before switching to `embeddinggemma-2-coreml-<rev>`. Rollback is `launchctl bootout gui/$(id -u)/dev.cobblesmith.model-listener`, restarting the prior embedding server on port `30000`, and restoring the backup — zero port-config change required.
  - **Migration note for `--product cobble`-only builders:** Building only `--product cobble` without `cobble-ml` leaves zero ML/HTTP dependencies in `cobble` (free of copyleft components). `cobble transcribe --engine apple` continues working without `cobble-ml`, while `--engine fluid` (the default) returns typed `capability_not_built` with exact build instructions (`scripts/install-macos.sh` builds both `cobble` and `cobble-ml` by default).

## Additional Resources

- [ADR 0003 — `FluidAudio` (`Diarizer`) and read-only `TSRP`](../adr/0003-fluidaudio-and-tsrp-for-transcription-and-memos.md)
- [ADR 0004 — On-demand `Cobblesmith.app` Permission Host and CLI contract](../adr/0004-on-demand-permission-host-and-cli-contract.md)
- [ADR 0005 — Keep watch state in the consumer](../adr/0005-the-consumer-owns-watch-state.md)
- [ADR 0007 — Split Photos between read-only SQLite and PhotoKit writes](../adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md)
- [ADR 0011 — Split Mail between SQLite reads and Mail writes](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)
- [ADR 0012 — Slim single-JSON output contract](../adr/0012-slim-single-json-output-contract.md)
- [CODING_STANDARDS.md](../../CODING_STANDARDS.md) and [GLOSSARY.md](../../GLOSSARY.md)

## Future Improvements

- **Upstream `FluidAudio` trait split:** Submit a small upstream PR splitting `LuxTtsG2pResources` into its own opt-in trait (using existing `#if canImport(LuxTtsG2pResources)` guards) so Apache-2.0 TTS models compile without GPL assets.
- **Out-of-band `FluidAudio` release watcher:** Optional scheduled check monitoring `FluidInference/FluidAudio` releases for `0.18.6+` and new Core ML releases without using `branch:` pins in `Package.swift`.
- **Optional `Paradee-8M` CPU TTS fallback & FTS5 hybrid search:** Add `Paradee-8M` or a keyed-hash `index_fts` table + 256-d two-stage scan only if measured CPU-only fallback or >100k-vector search latency requires them.
- **Full-duplex live voice agent:** Add an in-process `AVAudioEngine` conversation loop (`LocalVQE` -> `Silero VAD` -> streaming ASR -> LLM -> `Phonon 31m` barge-in) sharing the same `.mlmodelc` cache in a follow-on design.
- **Future Apple domain indexing:** Once native Notes and Call History/Voicemail modules ship ADR 0012 `cobble schema` outputs and `get` commands, register them as additional domains in `CobbleSemanticIndex` without core schema changes.
- **Measured `d3-mini` `E4096` bucket and `sqlite-vec`:** Add `E4096` only after long-document classification demand is measured, and evaluate `sqlite-vec` only if the **Semantic Index** outgrows ~500k vectors in RAM.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Implementation runs in seven sequential PR slices (after the optional user-run Slice 0 operational stopgap outside PRs). Each slice ships green tests, updated schemas, and updated docs/**Shipped Skills**.

### Target Files to Create, Modify, Move, or Delete (Unified Implementation List)

#### Slice 1 — ADR, Glossary, `cobble-ml` Product Split, Voice Memos Extraction & CI

1. **`docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md`** *(Create)*
   - **Type / Scope:** Architecture Decision Record
   - **Proposed Changes:** Record the decision to host all ML models (`FluidAudio`, Core ML) and the `Hummingbird 2` **Model Listener** inside `cobble-ml` while keeping `CobbleSemanticIndex` on `cobble`'s zero-ML side. Quote the exact superseded clauses from ADR 0003 (linking `FluidAudio` in `CobbleTranscription` and rejecting `TTS`), ADR 0004 (line 17 zero `launchd` and in-process `FluidAudio` transcription), ADR 0005 (lines 11–12 listening port / `SwiftNIO`), and ADR 0012 (extending the six flat singletons to `cobble search index status|sync|rebuild` and `cobble ml status`). Document the accepted v1 Semantic Index privacy posture (`0600` + FileVault), the `--product cobble`-only migration note for `--engine fluid`, and the single-package rationale.
2. **`docs/adr/0003-fluidaudio-and-tsrp-for-transcription-and-memos.md`** *(Modify)*, **`docs/adr/0004-on-demand-permission-host-and-cli-contract.md`** *(Modify)*, **`docs/adr/0005-the-consumer-owns-watch-state.md`** *(Modify)*, **`docs/adr/0012-slim-single-json-output-contract.md`** *(Modify)*
   - **Type / Scope:** ADR Changelogs
   - **Proposed Changes:** Append one dated changelog line to each ADR linking to ADR 0013 and quoting the superseded clause.
3. **`GLOSSARY.md`** *(Modify)*
   - **Type / Scope:** Ubiquitous Language
   - **Proposed Changes:** Add a new `## Local ML Runtime` section defining **Semantic Index**, **Label Score**, and **Model Listener** (with Avoid lists distinguishing them from **Permission Host** and **Scope Token**).
4. **`Package.swift`** *(Modify)*, **`Package.resolved`** *(Modify)*, **`.swiftlint.yml`** *(Modify)*, **`CODING_STANDARDS.md`** *(Modify)*
   - **Type / Scope:** SwiftPM Manifest, Lint Boundary & Path Docs
   - **Proposed Changes:** Delete the emptied `CobbleTranscription` library target and `.library` product from `Package.swift`; add `SmithMLContract`, `CobbleVoiceMemos`, `CobbleSemanticIndex`, `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener` library targets plus executable product `cobble-ml`; add package dependencies (`FluidAudio` `from: "0.18.5"` with `Diarizer` enabled by default and `TTS` gated by package trait `MLAudioTTS`; `hummingbird.git` `from: "2.0.0"`; `multipart-kit.git` `from: "4.7.0"`); declare all six new `.testTarget` entries (`CobbleMLBoundaryTests`, `CobbleVoiceMemosTests`, `CobbleAudioRuntimeTests`, `CobbleMLModelsTests`, `CobbleModelListenerTests`, `CobbleSemanticIndexTests`) with exact dependencies; update `Package.resolved`; add a `.swiftlint.yml` custom rule banning `#if MLAudioTTS` in `Sources/cobble/`; update `CODING_STANDARDS.md` references to removed `Sources/CobbleTranscription/` paths.
5. **`Sources/SmithCore/CoalescedLoad.swift`** *(Move from `Sources/CobbleTranscription/CoalescedLoad.swift`)*
   - **Type / Scope:** Shared Concurrency Helper (zero ML dependencies)
   - **Proposed Changes:** Move `CoalescedLoad.swift` into `SmithCore` as `public` so both `CobbleMLModels` and `CobbleAudioRuntime` share it without creating any cross-dependency.
6. **`Sources/SmithMLContract/`** *(Create + Move 7 files from `Sources/CobbleTranscription/`)*
   - **Type / Scope:** Zero-ML Shared CLI Contract Target (imported by both `cobble` and `cobble-ml`)
   - **Proposed Changes:** Move `TranscriptionEngine.swift` (removing `FluidAudioTranscriptionEngine` instantiation from `TranscriptionEngineKind.makeEngine()` so `cobble` instantiates only `AppleSpeechTranscriptionEngine` and routes `.fluid` to `MLBridge`), `TranscriptionModels.swift`, `TranscriptionService.swift`, `TranscriptExporter.swift`, `TranscriptExportCommitter.swift`, `MediaAudioDecoder.swift`, and `SpeakerAligner.swift` into `SmithMLContract`; add shared `ArgumentParser` option groups, request/response DTOs, and schema descriptors (`MLContractOptions.swift`, `MLStatusModels.swift`) so `cobble` and `cobble-ml` share one CLI contract.
7. **`Sources/CobbleVoiceMemos/`** *(Create + Move 6 files from `Sources/CobbleTranscription/`)*
   - **Type / Scope:** Zero-ML Voice Memos & Apple Speech Library Target (linked by `cobble`)
   - **Proposed Changes:** Move `LiveTSRPVoiceMemosStore.swift`, `MemosDomainDescriptor.swift`, `VoiceMemosModels.swift`, `VoiceMemosService.swift`, `VoiceMemosStore.swift`, and `AppleSpeechTranscriptionEngine.swift` into `CobbleVoiceMemos`; create `Sources/CobbleVoiceMemos/VoiceMemoStagingService.swift` exposing an internal host-only `memos stage <id>` action that copies a downloaded Voice Memo into a `0700` directory (`NSTemporaryDirectory()/cobble-memo-stage-<uuid>/`) with a `0600` audio file, returning `{stagedPath, tempDir, memo}` JSON and throwing `SmithError(code: "voice_memo_icloud_only", retrySafe: false)` if offloaded.
8. **`Sources/CobbleAudioRuntime/`** *(Create + Move 1 file from `Sources/CobbleTranscription/`)*
   - **Type / Scope:** Audio ML Library Target (linked only by `cobble-ml`)
   - **Proposed Changes:** Move `FluidAudioTranscriptionEngine.swift` into `CobbleAudioRuntime` (keeping `FluidAudio` `Diarizer` enabled by default so `cobble transcribe --diarize` preserves `Nemotron-3` speaker diarization).
9. **`Sources/cobble-ml/CobbleML.swift`** *(Create)*, **`Sources/cobble-ml/TranscribeMLCommand.swift`** *(Create)*, **`Sources/cobble-ml/MLStatusCommand.swift`** *(Create)*
   - **Type / Scope:** `cobble-ml` Executable Entry Point (Slice 1 subcommands: `transcribe`, `status`)
   - **Proposed Changes:** Define the `ArgumentParser` root command for `cobble-ml` hosting `transcribe` and `status` in Slice 1 (returning flat `{version, commit, traits, cachedModels}` JSON on `status`), using shared `SmithMLContract` options, `os.Logger(subsystem: "dev.cobblesmith.ml", ...)`, `OSSignposter`, and ADR 0012 JSON output + exit codes.
10. **`Sources/cobble/MLBridge.swift`** *(Create)*, **`Sources/cobble/Cobble.swift`** *(Modify)*, **`Sources/cobble/MemosCommand.swift`** *(Modify)*, **`Sources/cobble/TranscribeCommand.swift`** *(Modify)*, **`Sources/cobble/DoctorAuthorizeCommands.swift`** *(Modify)*, **`Sources/cobble/SchemaDescriptors+PhotosAndTranscription.swift`** *(Modify)*, **`Sources/SmithCore/DoctorAndAuthorize.swift`** *(Modify)*, **`Sources/SmithCore/DoctorAndAuthorizeServices.swift`** *(Modify)*
    - **Type / Scope:** `cobble` CLI Facade, Passive Diagnostics & Schemas
    - **Proposed Changes:** Replace `import CobbleTranscription` with `import CobbleVoiceMemos` / `import SmithMLContract` in `Cobble.swift`, `MemosCommand.swift`, and `TranscribeCommand.swift`; add `MLBridge` resolving sibling `cobble-ml` (sibling -> `~/.local/opt/cobble/current/cobble-ml` -> `PATH`), verifying `commit` via `cobble-ml status` (`ml_version_mismatch` on mismatch), forwarding ADR 0012 stdout/exit codes verbatim, and returning `capability_not_built` when absent; route `--engine apple` in-process, `--engine fluid` local files via `CommandRoute.local(...)` -> `MLBridge`, and `--memo <id>` via `CommandRoute.callerHandoff` (`memos stage <id>` + `defer` cleanup of `tempDir`); extend `DoctorAndAuthorize` with passive `ml` reporting (`binaryPath?`, `commit?`, `versionMatches`, `traits`, `licenses`, `cachedModels`, `listener`, `semanticIndex`); publish full Draft 2020-12 schemas across all builds.
11. **`scripts/install-macos.sh`** *(Modify)*
    - **Type / Scope:** macOS Build & Signing Installer
    - **Proposed Changes:** Build both `cobble` and `cobble-ml` by default (add `--no-ml` to skip `cobble-ml`, `--with-tts` for `--traits MLAudioTTS`, and `--install-listener` delegating to `cobble ml listener install`); stage `cobble-ml` inside `$staged_cli/cobble-ml` under the atomic `publish` / `restore` trap and sign with `signing_args` outside `Cobblesmith.app`; honor `COBBLE_PREBUILT_BIN_DIR/cobble-ml`; restart/stop any running `dev.cobblesmith.model-listener` job on upgrade.
12. **`.github/workflows/ci.yml`** *(Modify)*
    - **Type / Scope:** CI Pipeline
    - **Proposed Changes:** Gate default job with `swift build --product cobble`, `swift test`, `swiftlint --strict`, `swift package plugin --allow-writing-to-package-directory swiftlint --strict`, and `nm` symbol verification on `cobble`; add an `all-traits` macOS 27 job running `swift build --product cobble-ml --traits MLAudioTTS` and `swift test --traits MLAudioTTS` using synthetic test doubles.
13. **Test Migrations & Boundary Suites:**
    - **`Tests/CobbleMLBoundaryTests/TargetGraphBoundaryTests.swift`** *(Create)* — parse `swift package show-dependencies --format json` proving zero ML/`SwiftNIO` transitive dependencies on `cobble`, `CobbleVoiceMemos`, `CobbleSemanticIndex`, and `SmithMLContract`.
    - **`Tests/CobbleVoiceMemosTests/`** *(Create + Move 7 files from `Tests/CobbleTranscriptionTests/`)* — move `VoiceMemosAcceptanceTests.swift`, `VoiceMemosFixtureStore.swift`, `VoiceMemosUnitTests.swift`, `AppleSpeechTranscriptionEngineTests.swift`, `MemoTranscriptionAcceptanceTests.swift`, `MemoTranscriptionUnitTests.swift`, and `PackagingAndSkillAcceptanceTests.swift` (updated for `cobble-ml` + `scripts/install-macos.sh` flags); create `Tests/CobbleVoiceMemosTests/VoiceMemoStagingTests.swift`.
    - **`Tests/CobbleAudioRuntimeTests/`** *(Create + Move 10 files from `Tests/CobbleTranscriptionTests/`)* — move `AudioFixtureBuilder.swift`, `BatchAndExportAcceptanceTests.swift`, `BatchAndExportUnitTests.swift`, `CLIContractTranscriptionAcceptanceTests.swift`, `DiarizationAcceptanceTests.swift`, `DiarizationUnitTests.swift`, `LocalTranscriptionAcceptanceTests.swift` (updated to assert `FluidAudio` on `CobbleAudioRuntime` and `TSRP` on `CobbleVoiceMemos`), `LocalTranscriptionUnitTests.swift`, `TranscriptExportCommitterTests.swift`, and `TranscriptionEdgeCaseTests.swift`; delete empty `Tests/CobbleTranscriptionTests/`.
    - **`Tests/SmithIdentityTests/DomainIdentityMigrationAcceptanceTests.swift`** *(Modify)*, **`Tests/SmithCoreTests/DoctorAuthorizeAcceptanceTests.swift`** *(Modify)*, **`Tests/SmithCoreTests/DoctorJSONCompatibilityTests.swift`** *(Modify)*, **`Tests/CobbleSchemaContractTests/SchemaContractTests.swift`** *(Modify + golden fixtures)* — update `CobbleTranscription` references, verify passive `cobble doctor` `ml` JSON, and lock CLI schemas.

#### Slice 2 — `CobbleMLModels` (`EmbeddingGemma 2`) & Socket-Activated Model Listener

14. **`Sources/CobbleMLModels/ModelManifest.swift`** *(Create)*, **`Sources/CobbleMLModels/ModelCacheManager.swift`** *(Create)*
    - **Type / Scope:** Pinned Hugging Face Manifest & `.mlmodelc` Lifecycle
    - **Proposed Changes:** Pin Hugging Face repo IDs, commit SHAs, expected `.mlmodelc` targets, and SHA-256 checksums for `EmbeddingGemma 2`, `SigLIP 2 Base-256`, and `Decision 3.0 mini`; store caches under `~/Library/Caches/Cobblesmith/models/<repo-slug>/<commit-sha>/` downloaded via `URLSession`; implement `warm [--models ...]` (defaulting to `embeddings,asr` + `tts` if built; compiling `.mlpackage` -> `.mlmodelc`, verifying, deleting source `.mlpackage`), `prune`, and `--offline` -> `model_not_cached`.
15. **`Sources/CobbleMLModels/EmbeddingGemma2/`** *(Create — adapted from `FluidUse v0.4.0` Apache-2.0)*
    - **Type / Scope:** Pure-Swift Core ML Text Embeddings Manager
    - **Proposed Changes:** Adapt `EmbeddingGemma2Manager`, tokenizer, and `mmap` `embeddings.bf16` loader on `.cpuAndNeuralEngine` (`embed_32..512` + `pack_256`), wrapped behind `SmithCore`'s `CoalescedLoad` and an ANE serial actor. Record upstream commit SHA and Apache-2.0 notice in `THIRD_PARTY_NOTICES.md`.
16. **`Sources/CobbleModelListener/LaunchdSocket.swift`** *(Create)*, **`Sources/CobbleModelListener/ListenerSecurity.swift`** *(Create)*, **`Sources/CobbleModelListener/ModelListenerServer.swift`** *(Create)*, **`Sources/CobbleModelListener/EmbeddingsRoutes.swift`** *(Create)*
    - **Type / Scope:** `Hummingbird 2` Loopback HTTP Server
    - **Proposed Changes:** Call `launch_activate_socket("CobbleModelListener", ...)` and bind `SwiftNIO` `ServerBootstrap.withBoundSocket(fd)` around `HummingbirdCore`'s `HTTP1Channel` (with `--port <N>` loopback-only dev mode); enforce loopback `Host` check and reject any `Origin` header (`403`); serve `POST /v1/embeddings` (raw pass-through `embeddinggemma-2-coreml-<rev>` with zero automatic prefixing, `usage.prompt_tokens`, `503` + provisional `Retry-After: 30` while compiling), `GET /health`, and `GET /v1/models`; implement configurable `ml.listenerIdleTimeout` (`15m`) idle exit and `os.Logger` signposts.
17. **`Sources/cobble-ml/ServeWarmPruneCommands.swift`** *(Create)*, **`Sources/cobble-ml/EmbedMLCommand.swift`** *(Create)*, **`Sources/cobble-ml/CobbleML.swift`** *(Modify)*, **`Sources/cobble/MLCommands.swift`** *(Create)*, **`Sources/cobble/MLBridge.swift`** *(Modify)*, **`Sources/SmithCore/DoctorAndAuthorizeServices.swift`** *(Modify)*
    - **Type / Scope:** CLI Wiring (`cobble ml warm|prune|listener`, `cobble-ml serve|embed`) & Passive Listener Probe
    - **Proposed Changes:** Expose `cobble ml warm`, `cobble ml prune`, and `cobble ml listener install|uninstall|status` (sole writer of `~/Library/LaunchAgents/dev.cobblesmith.model-listener.plist`); add internal `cobble-ml embed` subprocess fallback; wire `MLBridge`'s `URLSession` listener-first transport for embeddings (with one-shot subprocess fallback); wire `DoctorAndAuthorizeServices` to check `launchctl print gui/<uid>/dev.cobblesmith.model-listener` first and probe `GET /health` only when a live PID exists.
18. **`Tests/CobbleModelListenerTests/EmbeddingsListenerAcceptanceTests.swift`** *(Create)*, **`Tests/CobbleMLModelsTests/ModelCacheManagerTests.swift`** *(Create)*
    - **Type / Scope:** HTTP Contract, Security, Cache & Passive Doctor Tests
    - **Proposed Changes:** Verify raw pass-through embeddings, non-loopback `Host` and `Origin` `403` rejection, `CoalescedLoad` deduplication across 4 concurrent cold requests, `503` + `Retry-After`, `/health`, `/v1/models`, injected-clock idle exit (`0`), `MLBridge` listener-first + subprocess fallback, default selective `warm` (~1.2 GB) + `.mlpackage` removal + `prune` + `--offline`, and passive `doctor` probe leaving a dormant socket asleep.

#### Slice 3 — Audio HTTP Endpoints (`/v1/audio/speech`, `/v1/audio/transcriptions`) & Opt-in `MLAudioTTS` Trait

19. **`Sources/CobbleAudioRuntime/SpeechSynthesisService.swift`** *(Create)*, **`Sources/CobbleAudioRuntime/AudioFormatEncoder.swift`** *(Create)*
    - **Type / Scope:** Opt-in `#if MLAudioTTS` Speech Engine & Native Audio Encoders
    - **Proposed Changes:** Guard `FluidAudio` TTS backends (`Phonon 31m` default; `Kokoro` v3 with standard default and beta folded all-ANE behind `--kokoro-folded` / `ml.kokoroFoldedGenerator: true`) under `#if MLAudioTTS`, returning `capability_not_built` when compiled without the trait; encode `wav` and native `AudioToolbox` `.caf` Opus (returning `unsupported_audio_format` for `mp3` and `aac`).
20. **`Sources/CobbleModelListener/AudioRoutes.swift`** *(Create)*
    - **Type / Scope:** Compute-Only Audio HTTP Routes
    - **Proposed Changes:** Serve `POST /v1/audio/speech` and `POST /v1/audio/transcriptions` under the same loopback `Host`/`Origin` `403` middleware; parse `multipart/form-data` audio uploads via `swift-multipart-kit` (`file`, `model`, `language?`, `response_format?`) with a 100 MB body cap (`413` above cap); decode audio via `MediaAudioDecoder` and run warm `Parakeet Ultra` through `CoalescedLoad`, returning `{text, language?, durationSeconds?, segments?, words?}`.
21. **`Sources/cobble/SpeakCommand.swift`** *(Create)*, **`Sources/cobble/MLBridge.swift`** *(Modify)*, **`Sources/cobble-ml/SpeakMLCommand.swift`** *(Create)*, **`Sources/cobble-ml/CobbleML.swift`** *(Modify)*, **`Sources/SmithMLContract/SpeakContract.swift`** *(Create)*, **`THIRD_PARTY_NOTICES.md`** *(Modify)*, **`skills/transcribe/SKILL.md`** *(Modify)*, **`README.md`** *(Modify)*
    - **Type / Scope:** CLI `cobble speak`, Listener Reuse for Audio CLI, License Notices & Docs
    - **Proposed Changes:** Add `cobble speak --out <path>` writing audio to `--out` and ADR 0012 JSON to `stdout`; extend `MLBridge`'s `URLSession` listener-first path to `cobble speak` and plain `cobble transcribe --engine fluid` (without `--diarize`), keeping automatic one-shot `cobble-ml` fallback when the listener is not installed or when `--diarize` is passed; document `FluidUse` (Apache-2.0), opt-in `FluidAudio` `TTS` / `LuxTtsG2pResources` (GPL-3.0-or-later / CC-BY-SA-4.0), and runtime-downloaded model licenses (`Phonon 31m`, `Kokoro`, `Parakeet Ultra`, `Nemotron-3`, `EmbeddingGemma 2`, `SigLIP 2`, `Decision 3.0 mini`) in `THIRD_PARTY_NOTICES.md` and `README.md`.
22. **`Tests/CobbleModelListenerTests/AudioRoutesAcceptanceTests.swift`** *(Create)*, **`Tests/CobbleAudioRuntimeTests/AudioFormatEncoderTests.swift`** *(Create)*
    - **Type / Scope:** Unit & Acceptance Tests
    - **Proposed Changes:** Verify `Host`/`Origin` `403` rejection on audio routes, `wav` and `.caf` Opus header validity, `400 unsupported_audio_format` on `mp3`/`aac`, `multipart/form-data` schema and 100 MB cap (`413`), warm `Parakeet Ultra` stub transcription, `cobble speak` absent-trait `capability_not_built`, and `MLBridge` listener-first + subprocess fallback for `speak` and `transcribe`.

#### Slice 4 — Long-Chunk Windowed Embeddings

23. **`Sources/CobbleMLModels/EmbeddingGemma2/WindowedTextEmbedder.swift`** *(Create)*, **`Sources/CobbleModelListener/EmbeddingsRoutes.swift`** *(Modify)*
    - **Type / Scope:** Deterministic >512-Token Sliding-Window Mean Pooling
    - **Proposed Changes:** Split any input exceeding 512 Gemma tokens (including leading prefix) into `450`-token windows with stride `386` (`64`-token overlap), keeping any non-empty tail window, keeping any detected leading `title:` / `task:` prefix only on window 0, embedding each window on ANE, returning the L2-normalized arithmetic mean, and setting `X-Embedding-Windowed: true`.
24. **`Tests/CobbleMLModelsTests/WindowedTextEmbedderTests.swift`** *(Create)*
    - **Type / Scope:** Unit Tests
    - **Proposed Changes:** Verify inputs ≤ 512 tokens bypass windowing (`X-Embedding-Windowed` absent) and a 1,200-token input produces exactly `ceil((1200 - 450) / 386) + 1 = 3` windows, sets `X-Embedding-Windowed: true`, and matches the L2-normalized mean of the 3 mock window vectors within `1e-5`.

#### Slice 5 — Privacy-Preserving Semantic Index (`CobbleSemanticIndex`) & `cobble search`

25. **`Sources/SmithSQLite/SmithSQLiteWritableDatabase.swift`** *(Create)*, **`Sources/CobbleMail/MailBodyIndexDatabase.swift`** *(Modify / Migrate)*
    - **Type / Scope:** Shared Read-Write SQLite Owner
    - **Proposed Changes:** Extract `MailBodyIndexDatabase` into `SmithSQLiteWritableDatabase` (reusing existing `SmithSQLiteValue` `.blob` and `.real` cases, `BEGIN IMMEDIATE` transactions, and `0600` + `isExcludedFromBackup` file creation) and migrate `CobbleMail` to it so writable SQLite has one owner.
26. **`Sources/CobbleSemanticIndex/SemanticIndexDatabase.swift`** *(Create)*, **`Sources/CobbleSemanticIndex/SemanticIndexModels.swift`** *(Create)*, **`Sources/CobbleSemanticIndex/SemanticIndexSyncService.swift`** *(Create)*, **`Sources/CobbleSemanticIndex/SemanticIndexQueryService.swift`** *(Create)*, **`Sources/CobbleSemanticIndex/VectorScorer.swift`** *(Create)*
    - **Type / Scope:** Zero-Plaintext Semantic Index Library (linked by `cobble`, zero ML & zero `Cobble*` imports)
    - **Proposed Changes:** Implement the 3-table `SmithSQLiteWritableDatabase` schema (`index_meta`, `index_items`, `index_vectors`), `schema_version` full-rebuild trigger, `vector_space_id` mismatch guard, single-pass 768-d `Accelerate` `vDSP_dotpr` scoring, per-domain ingestion (defaulting to `mail`, `messages`, `memos` with `photos` opt-in; calling `MLBridge` solely for vectors), tombstoning on missing `source_id` / `*_not_found`, and hydration over one warm **Permission Host** connection under `ScopePolicy.swift` / `ScopeStore.swift`.
27. **`Sources/cobble/SearchCommand.swift`** *(Create)*, **`Sources/cobble/SchemaDescriptors+Apps.swift`** *(Modify)*, **`Sources/SmithMLContract/SearchContract.swift`** *(Create)*, **`Sources/SmithCore/ScopePolicy.swift`** *(Modify)*, **`Sources/SmithCore/ScopeStore.swift`** *(Modify)*
    - **Type / Scope:** CLI `cobble search` & Scope Compatibility
    - **Proposed Changes:** Add `cobble search "<query>" [--domain …] [--limit 25] [--account <alias>]` and flat singletons `cobble search index status|sync|rebuild` (emitting `syncedAt`, counts, `vectorSpaceId`, and line-1 staleness warning after `ml.searchStaleAfterHours`, default `24`); ensure `ScopePolicy` ignores unknown optional capability keys in `scopes.json` without failing closed.
28. **`Tests/CobbleSemanticIndexTests/SemanticIndexAcceptanceTests.swift`** *(Create)*, **`Tests/SmithCoreTests/ScopePolicyCompatibilityTests.swift`** *(Create)*, **`Tests/CobbleSchemaContractTests/SchemaContractTests.swift`** *(Modify + golden fixtures)*
    - **Type / Scope:** Privacy, Scope, Ranking & Schema Tests
    - **Proposed Changes:** Index synthetic canary strings (≥ 24 unique ASCII characters) and assert zero raw byte matches in `semantic-index.sqlite`, assert `0600` + `isExcludedFromBackup`, assert SQL query binds `domain IN ('mail')` and returns zero **Messages** rows under a Mail-only **Scope Token**, verify `vector_space_id` guard, verify deleted-item omission + tombstoning during hydration, verify `search_index_not_ready`, and verify `scopes.json` backward compatibility.

#### Slice 6 — GPU `SigLIP 2` Photo Label Scoring

29. **`Sources/CobblePhotos/Export/PhotoKitPreviewExporter.swift`** *(Modify)*, **`Sources/cobble/PhotosExportCommand.swift`** *(Modify)*
    - **Type / Scope:** Bounded Preview Export Seam
    - **Proposed Changes:** Add optional `maxDimension: CGFloat = Self.maxDimension` to `PhotoKitPreviewExporter.render(assetID:allowNetwork:timeoutSeconds:maxDimension:)` and `--max-size <px>` (longest edge) on `cobble photos export --variant preview`, leaving `PhotosFaceCropExporter.swift` untouched.
30. **`Sources/CobbleMLModels/SigLIP2/`** *(Create — adapted from `FluidUse v0.4.0` Apache-2.0)*
    - **Type / Scope:** GPU `SigLIP 2 Base-256` Manager
    - **Proposed Changes:** Adapt `SigLIP2Manager` pinned to `.cpuAndGPU`, embedding the active label set once and unloading the 539 MB text tower immediately before batch image scoring.
31. **`Sources/cobble/PhotosScoreCommand.swift`** *(Create)*, **`Sources/cobble/PhotosCommand.swift`** *(Modify)*, **`Sources/cobble/SchemaDescriptors+PhotosAndTranscription.swift`** *(Modify)*, **`Sources/SmithMLContract/PhotosScoreContract.swift`** *(Create)*, **`Sources/cobble-ml/ScorePhotosMLCommand.swift`** *(Create)*, **`Sources/cobble-ml/CobbleML.swift`** *(Modify)*, **`skills/photos/SKILL.md`** *(Modify)*
    - **Type / Scope:** Read-Only `cobble photos score` Command & Skill Docs
    - **Proposed Changes:** Wire `cobble photos score --labels <csv> [--ids | --since | --album] [--limit] [--threshold] [--max-size 512]` via `CommandRoute.callerHandoff`: export 32-asset `512 px` preview batches into a `0700` temp directory, invoke `cobble-ml score-photos`, delete each batch's temp directory in a `defer` block, and emit read-only ADR 0012 JSON (`{mediaAssetId, label, score, degraded?, modelRevision, labelSetHash}`) with documented pipe recipes into `cobble photos album add`.
32. **`Tests/CobblePhotosTests/PhotosPreviewMaxSizeTests.swift`** *(Create)*, **`Tests/CobblePhotosTests/PhotosScoreAcceptanceTests.swift`** *(Create)*, **`Tests/CobbleMLModelsTests/SigLIP2ScoringUnitTests.swift`** *(Create)*, **`Tests/CobbleSchemaContractTests/SchemaContractTests.swift`** *(Modify + golden fixtures)*
    - **Type / Scope:** Unit & Acceptance Tests
    - **Proposed Changes:** Prove `--max-size` caps preview longest edge without changing face crops, temp directories are removed even on scoring errors, output JSON matches `cobble schema photos score`, and CLI output pipes into `cobble photos album add --dry-run` with zero **Photo Library** mutations.

#### Slice 7 — Dynamic-Bucket `Decision 3.0 mini` & `EmbeddingGemma 2` Vision/Audio Ingestion

33. **`Sources/CobbleMLModels/D3/`** *(Create — adapted from `FluidUse v0.4.0` Apache-2.0)*
    - **Type / Scope:** Dynamic-Bucket `D3Manager`
    - **Proposed Changes:** Adapt `D3Manager` (text + image only; no video) on `.cpuAndGPU` with lazy per-bucket loading (`E256`, `E640`, `E1536` text; `P320`, `P1536`, `P3072` image), `SmithCore`'s `CoalescedLoad`, `input_too_long` error above `E1536`, and `ml.d3BucketIdleTimeout` (`5m`) idle bucket eviction.
34. **`Sources/CobbleMLModels/EmbeddingGemma2/EmbeddingGemma2Media.swift`** *(Create)*, **`Sources/SmithMLContract/ClassifyContract.swift`** *(Create)*, **`Sources/cobble/ClassifyCommand.swift`** *(Create)*, **`Sources/cobble-ml/ClassifyMLCommand.swift`** *(Create)*, **`Sources/cobble-ml/CobbleML.swift`** *(Modify)*, **`Sources/CobbleSemanticIndex/MediaIngestion.swift`** *(Create)*
    - **Type / Scope:** Classification CLI & Optional Audio/Vision Index Ingestion
    - **Proposed Changes:** Expose `cobble classify --schema choice|noul|score --options <json> [--text | --text-file] [--image]` via `CommandRoute.local(...)` -> `cobble-ml classify` and optional GPU Audio/Vision embedding ingestion into `CobbleSemanticIndex`.
35. **`Tests/CobbleMLModelsTests/D3DynamicBucketTests.swift`** *(Create)*, **`Tests/CobbleSchemaContractTests/SchemaContractTests.swift`** *(Modify + golden fixtures)*
    - **Type / Scope:** Unit & Schema Tests
    - **Proposed Changes:** Verify a 200-token text loads only `E256` and a 400-token text loads only `E640` (zero vision or unused text buckets loaded), inputs over `E1536` return typed `input_too_long`, and idle buckets evict after the injected 5-minute clock expires.

--------------------------------------------------------------------------------

## Numbered Acceptance Scenarios

Each scenario maps to a deterministic automated test locked before implementation of its owning PR slice.

1. **S-01 — Zero ML or `SwiftNIO` in `cobble` and `Cobblesmith.app`:** `TargetGraphBoundaryTests` parses `swift package show-dependencies --format json` and proves `cobble`, `CobbleVoiceMemos`, `CobbleSemanticIndex`, and `SmithMLContract` have zero transitive dependency on `FluidAudio`, `CobbleMLModels`, `CobbleAudioRuntime`, `CobbleModelListener`, `Hummingbird`, or `NIO`; `.swiftlint.yml` forbids `#if MLAudioTTS` in `Sources/cobble/`; default `swift build --product cobble` succeeds with zero ML or `SwiftNIO` targets compiled and `nm` reports zero `FluidAudio`/`CoreML`/`NIO` symbols in `cobble`.
2. **S-02a — Typed `capability_not_built` when `cobble-ml` is absent (Slice 1):** Running `cobble transcribe --engine fluid clip.m4a` when `cobble-ml` is absent returns typed `SmithError(code: "capability_not_built", exitCode: .usageError)` naming the build command, while `cobble transcribe --engine apple` and `cobble schema` still work without `cobble-ml`.
3. **S-02b — Typed `capability_not_built` when `MLAudioTTS` is disabled (Slice 3):** Running `cobble speak --out reply.wav "hi"` when `cobble-ml` was compiled without `--traits MLAudioTTS` returns typed `SmithError(code: "capability_not_built", exitCode: .usageError)` naming `--traits MLAudioTTS`, while `cobble schema speak` still emits its Draft 2020-12 schema.
4. **S-03 — Voice Memo staging and `Nemotron-3` diarization run with zero ML in `Cobblesmith.app`:** Running `cobble transcribe --memo <id>` invokes host-only `memos stage <id>` (creating a `0700` temp directory with a `0600` audio file, or throwing `voice_memo_icloud_only` if offloaded), runs `cobble-ml transcribe` (preserving `--diarize` via `FluidAudio`'s `Diarizer` trait), removes `tempDir` in `defer` on both success and failure, and returns ADR 0012 JSON matching `cobble schema transcribe`.
5. **S-04 — Socket-activated Model Listener enforces `Host`/`Origin`, serves CLI via `MLBridge`, and exits on idle:** `CobbleModelListener` accepts a pre-bound socket file descriptor, rejects non-loopback `Host` or any `Origin` header (`403`), rejects any filesystem-path input, and returns exit `0` when the injected idle clock expires with zero in-flight requests; `MLBridge` routes CLI requests to the listener when installed and falls back to one-shot `cobble-ml` when absent.
6. **S-05 — Embeddings endpoint never double-prefixes and uses distinct Core ML model ID:** Sending pre-prefixed strings (`"task: search result | query: ..."`) to `POST /v1/embeddings` with `model: "embeddinggemma-2-coreml-<rev>"` passes the exact string to the tokenizer unmodified, returns 768-d L2-normalized vectors and `usage.prompt_tokens`, and returns `503` + `Retry-After` if a compile is in progress.
7. **S-06 — Concurrent cold loads coalesce to one model instance:** Sending 4 parallel embedding requests (32 texts each) on cold start invokes `SmithCore`'s `CoalescedLoad` once, compiling/loading `EmbeddingGemma 2` Text a single time and returning valid vectors to all 4 callers.
8. **S-07 — Audio endpoints enforce `Host`/`Origin`, native formats, and 100 MB cap:** `POST /v1/audio/speech` and `POST /v1/audio/transcriptions` reject non-loopback `Host` and any `Origin` header (`403`); `speech` returns valid RIFF `wav` and valid `.caf` Opus bytes and returns `400 unsupported_audio_format` for `mp3` and `aac`; `transcriptions` parses `multipart/form-data` (`file`, `model`, `language?`, `response_format?`), rejects payloads exceeding 100 MB (`413`), and `cobble speak --out <path>` writes audio to `--out` and ADR 0012 JSON to `stdout`.
9. **S-08 — Long-chunk sliding-window pooling is deterministic for >512-token text:** Inputs ≤ 512 Gemma tokens run a single ANE pass without `X-Embedding-Windowed`; a 1,200-token input splits into exactly 3 windows (`450`-token window, stride `386`, `64`-token overlap, prefix only on window 0), sets `X-Embedding-Windowed: true`, and matches the L2-normalized arithmetic mean of the 3 mock window vectors within `1e-5`.
10. **S-09 — Semantic Index stores zero plaintext and enforces Scope Tokens in SQL inside `cobble`:** Indexing synthetic canary strings (≥ 24 unique ASCII chars) produces zero raw byte matches in `semantic-index.sqlite`, creates the file `0600` with `isExcludedFromBackup = true`, defaults `cobble search index sync` to `mail,messages,memos` (keeping `photos` opt-in), and under a Mail-only **Scope Token** executes SQL bound to `domain IN ('mail')` returning zero **Messages** rows.
11. **S-10 — Semantic Index guards `vector_space_id` and hydrates live deletions:** Storing vectors under two different `vector_space_id` values prevents cross-space scoring; deleting a source **Email** before `cobble search` causes hydration via the **Permission Host** to omit and tombstone the deleted item without returning stale text; `cobble search index status|sync|rebuild` emit flat singletons matching `cobble schema` and report staleness after `24h`.
12. **S-11 — Domain `search` commands stay live and free of `--semantic`:** `cobble mail search`, `cobble messages search`, and `cobble photos query` reject `--semantic`/`--vector` flags and preserve their existing exact schemas and live Apple-store behavior.
13. **S-12 — Bounded `--max-size` preview export preserves face crops:** `cobble photos export --variant preview --max-size 512` caps preview longest edge at `512 px` while `PhotosFaceCropExporter` output dimensions remain unchanged.
14. **S-13 — GPU `SigLIP 2` photo scoring is read-only and cleans up temp batches:** `cobble photos score --labels "receipt,whiteboard,blurry"` loads `SigLIP 2` on `.cpuAndGPU`, unloads the text tower after embedding labels, removes every 32-asset temp preview directory (including on error), mutates zero **Photo Library** records, and emits `{mediaAssetId, label, score, degraded?, modelRevision, labelSetHash}` JSON that pipes into `cobble photos album add --dry-run`.
15. **S-14 — Dynamic `D3Manager` loads only the needed bucket and evicts on idle:** Classifying a 200-token text loads only `E256` and a 400-token text loads only `E640` (zero vision or unused text buckets loaded), inputs over `E1536` return typed `input_too_long`, and idle buckets evict after the injected 5-minute clock expires.
16. **S-15a — `cobble doctor` ML report and all-traits CI (Slice 1):** `cobble doctor` outputs the `ml` JSON object matching `DoctorJSONCompatibilityTests`; `swift build --product cobble-ml --traits MLAudioTTS` and `swift test --traits MLAudioTTS` pass in CI with zero network access.
17. **S-15b — Passive listener probe in `cobble doctor` (Slice 2):** `cobble doctor` checks `launchctl print` first and never connects to a dormant `launchd` socket or triggers model downloads.
18. **S-16 — Selective `cobble ml warm` and `prune` prevent disk bloat:** Default `cobble ml warm` warms only `embeddings,asr` (+ `tts` if built, skipping `siglip2` and `d3-mini`), compiles `.mlpackage` -> `.mlmodelc`, removes `.mlpackage` only after verification, `prune` deletes unreferenced `<commit-sha>` directories, and `--offline` fails with `model_not_cached`.
19. **S-17 — `scopes.json` backward compatibility (Slice 5):** Older `ScopePolicy` decoders ignore unknown optional capability entries in `~/.config/cobble/scopes.json` without failing closed.

### Scenario-to-Test Mapping

| Scenarios | Owning Slice | Test File | Fixture / Test Double |
| :--- | :---: | :--- | :--- |
| S-01, S-02a, S-03, S-15a | Slice 1 | `Tests/CobbleMLBoundaryTests/TargetGraphBoundaryTests.swift`, `Tests/CobbleVoiceMemosTests/VoiceMemoStagingTests.swift`, `Tests/CobbleAudioRuntimeTests/DiarizationAcceptanceTests.swift`, `Tests/SmithCoreTests/DoctorAuthorizeAcceptanceTests.swift`, `Tests/SmithCoreTests/DoctorJSONCompatibilityTests.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests.swift` | `swift package show-dependencies --format json`; stub `VoiceMemosStore` + stub `cobble-ml` subprocess |
| S-04, S-05, S-06, S-15b, S-16 | Slice 2 | `Tests/CobbleModelListenerTests/EmbeddingsListenerAcceptanceTests.swift`, `Tests/CobbleMLModelsTests/ModelCacheManagerTests.swift`, `Tests/SmithCoreTests/DoctorAuthorizeAcceptanceTests.swift` | In-process `Hummingbird` test client + fake socket FD + stub ANE embedder with compile delay + injected idle clock |
| S-02b, S-07 | Slice 3 | `Tests/CobbleModelListenerTests/AudioRoutesAcceptanceTests.swift`, `Tests/CobbleAudioRuntimeTests/AudioFormatEncoderTests.swift` | Stub `FluidAudio` TTS/ASR engines + real `AudioToolbox` PCM -> `wav` / `.caf` Opus encoding |
| S-08 | Slice 4 | `Tests/CobbleMLModelsTests/WindowedTextEmbedderTests.swift` | Deterministic synthetic 1,200-token text + mock fixed-512-token embedder |
| S-09, S-10, S-11, S-17 | Slice 5 | `Tests/CobbleSemanticIndexTests/SemanticIndexAcceptanceTests.swift`, `Tests/SmithCoreTests/ScopePolicyCompatibilityTests.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests.swift` | Temp `SmithSQLiteWritableDatabase` + canary strings + stub `cobble` hydrator + stub `MLBridge` |
| S-12, S-13 | Slice 6 | `Tests/CobblePhotosTests/PhotosPreviewMaxSizeTests.swift`, `Tests/CobblePhotosTests/PhotosScoreAcceptanceTests.swift`, `Tests/CobbleMLModelsTests/SigLIP2ScoringUnitTests.swift` | Stub `PhotoKit` preview renderer + stub GPU `SigLIP 2` scorer + `TestCLI` |
| S-14 | Slice 7 | `Tests/CobbleMLModelsTests/D3DynamicBucketTests.swift` | Stub bucket loader counting loaded/evicted bucket IDs + injected 5-minute clock |

### Verification Plan

- **Compilation & Lint (Default + All-Traits):**
  - Default zero-ML `cobble` build: `swift build --product cobble && swift test && swiftlint --strict && swift package plugin --allow-writing-to-package-directory swiftlint --strict`.
  - Full ML build: `swift build --product cobble-ml --traits MLAudioTTS && swift test --traits MLAudioTTS && swiftlint --strict && swift package plugin --allow-writing-to-package-directory swiftlint --strict`.
- **Schema & Boundary Gates:** `CobbleMLBoundaryTests`, `CobbleSchemaContractTests`, `otool -L`, and `nm -gU ~/Applications/Cobblesmith.app/Contents/MacOS/cobble | rg "FluidAudio|CoreML|NIOCore|NIOPosix|Hummingbird"` (0 matches) pass in both default and `MLAudioTTS` builds.
- **Live macOS 27 Verification (through installed `Cobblesmith.app` + `cobble-ml` on Apple M5 Pro):**
  - Install via `scripts/install-macos.sh --with-tts --install-listener` and verify `codesign -dv ~/Applications/Cobblesmith.app` matches the existing signing identity and `cobble-ml` sits outside `Cobblesmith.app`.
  - Run `cobble ml warm`, confirm `.mlmodelc` exists and `.mlpackage` was deleted, verify `pgrep -x cobble-ml` returns no PID while dormant, and run `cobble doctor` confirming `ml` status reports without spawning `cobble-ml` (`pgrep -x cobble-ml` still empty).
  - Send live `POST http://127.0.0.1:30000/v1/embeddings` (verify socket wake from 0 MB, exact prefix pass-through, `403` with `Origin: https://example.com`, and idle exit back to 0 MB via `pgrep -x cobble-ml`), live `POST /v1/audio/speech` (`wav` + `.caf` Opus + `400` on `mp3`), live `POST /v1/audio/transcriptions` (`multipart/form-data`), and CLI `cobble transcribe` / `cobble speak` confirming warm listener reuse.
  - Run `cobble search index sync --domain mail` and `cobble search "<query>" --domain mail`, verify `strings ~/.local/state/cobble/semantic-index.sqlite` contains zero **Email** body text, and run `cobble photos score --labels "receipt,whiteboard,blurry" --since 90d --limit 10` piped into `cobble photos album add "<album>" --dry-run`.

--------------------------------------------------------------------------------

*Drafted with EGM*
