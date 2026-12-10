---
status: accepted
---

# Use authenticated Mach XPC for warm models and Apple system engines in cobble

Cobblesmith keeps downloaded models and their dependencies in the separate, entitlement-free `cobble-ml` executable. The **Model Listener** now uses mutually authenticated Mach XPC. Apple Speech, system voices, and Foundation Models run in `cobble` without third-party model downloads. This preserves warm reuse and the **Permission Host** boundary while removing the HTTP server, its public transport contract, and three internal library targets. [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md) records the original split.

## Decisions

- **Model Listener transport.** A per-user LaunchAgent registers `dev.cobblesmith.model-listener` under `MachServices`. Both peers apply `PeerCodeVerifier`'s signing policy. The listener receives bounded chunks of media bytes and compute requests. `cobble-ml serve [--idle-timeout <duration>]` replaces the HTTP serving modes. The loopback port, HTTP endpoints, `COBBLE_ML_LISTENER_URL`, `serve --port`, and `serve --socket-activated` are retired.
- **Install and fallback.** Certificate-signed GUI installs can register the listener. Ad-hoc installs return `listener_signing_required` from `cobble ml listener install`. Ad-hoc and `--no-ml` upgrades retire the previous job and plist. Signed upgrades refresh the plist and preserve the job's load state. Without a usable listener, eligible work starts a one-shot `cobble-ml`. Peer authentication failure, commit mismatch, and admitted compute timeouts surface as errors.
- **Passive diagnostics.** `cobble ml listener status` and `cobble doctor` inspect `launchctl print`. A registered job with no PID stays dormant. Diagnostics ask for XPC health only when a PID is present. A process that exits between the check and the health call can wake again. The plist sets `ThrottleInterval = 0` for prompt on-demand restart.
- **Apple speech synthesis.** `cobble speak --model apple` uses the system default voice or an installed voice selected by `--voice`. The shared encoder writes compact PCM WAV or Opus CAF and resamples sample rates unsupported by Opus to 24 kHz. Phonon 31m remains the default. Phonon 31m and Kokoro v3 require `MLAudioTTS` in `cobble-ml`.
- **Kokoro options.** The unused `--kokoro-folded` flag is retired. Existing config files containing `ml.kokoroFoldedGenerator` still load and the key is ignored.
- **Apple transcription.** `cobble transcribe --engine apple --language <bcp47>` uses the selected SpeechTranscriber locale and reads the original media asset. Offline runs use installed Apple speech assets. Supplying `--language` with `--engine fluid` is a usage error.
- **Apple classification.** `cobble classify --engine <d3|apple>` defaults to `d3`. The Apple engine uses the on-device Foundation Models system model and returns `engine: "apple"` and `winner` for each successful item. It omits `probability`, `probabilities`, `bucket`, and `modelRevision`. The engine flag belongs to `cobble`; `cobble search --rerank` still uses Decision 3.0 mini.
- **Semantic Index Schema v4.** The contentless FTS5 table stores Keychain-keyed tokens for exact-word matches. Edits replace postings in the same transaction as vectors, and deletions clear their postings. Queries fuse all-word matches with streamed vector ranking using Reciprocal Rank Fusion (`k = 60`). JSON `score` remains cosine similarity. Sentence chunking preserves the existing limits and the oversized, header-only, and timed fallbacks. Sync checks the Keychain before opening a writer or recreating a v3 index. A locked Keychain leaves the existing database intact.
- **SwiftPM boundary.** The four ML targets are `SmithMLContract`, `CobbleSemanticIndex`, internal-only `CobbleMLRuntime`, and `cobble-ml`. `CobbleMLRuntime` absorbs `CobbleMLModels`, `CobbleAudioRuntime`, and `CobbleModelListener`. `SmithMLContract` owns `AppleSpeechTranscriptionEngine`, `AudioFormatEncoder`, and the shared audio DTOs. Hummingbird, MultipartKit, and the SwiftNIO server dependency tree are removed. `cobble` and the **Permission Host** allow Apple OS frameworks such as Speech, Vision, AVSpeechSynthesizer, FoundationModels, and NaturalLanguage. Third-party model weights, Core ML, Metal, FluidAudio, SwiftNIO, and copyleft `MLAudioTTS` resources stay outside them.

## Consequences

The listener checks build commits and accepts compute only. A local client uses the `cobble` CLI for warm work. The classification wire limit is 16 images, 12 MiB of payload, and at most 500 text items. Warm transcription accepts up to 100 MB of audio and supports offline runs. Diarization and larger files use one-shot execution. The **Permission Host** still owns Apple app readback and staging.

Continuing with loopback HTTP or HTTP over a Unix socket would keep a separate server and protocol parser. One-shot execution alone would reload heavy models on each call. Mach XPC keeps warm reuse with operating system peer checks and a bytes-only boundary. System engines cover basic speech and classification on Macs with the relevant Apple assets. Decision 3.0 mini remains available for callers that need probabilities, and the downloaded runtime still provides embeddings, neural voices, diarization, and photo scoring.

## Changelog

- 2026-12-09. Accepted. Replaces ADR 0013's HTTP, binary boundary, target layout, and Semantic Index v1 privacy clauses. The same-commit sibling executable and opt-in `MLAudioTTS` split still apply. See the [pruning design and acceptance scenarios](../redesign/cobble-ml-pruning.md).
