---
status: accepted
---

# Use `FluidAudio` with `Diarizer` trait and read-only `TSRP` for transcription and Voice Memos

Cobblesmith needs fast on-device speech-to-text, optional anonymous speaker diarization, and clean Voice Memos lookup without pulling in a Python runtime, `ffmpeg`, or copyleft text-to-speech assets. We link `FluidInference/FluidAudio` (Apache-2.0) via Swift 6.2 `traits: ["Diarizer"]` and `mattt/TSRP` (MIT, macOS 15.1+) read-only inside `CobbleTranscription`, decoding Apple audio/video containers natively with `AVAssetReader`.

## Considered Options

- **Direct `FluidAudio` (`traits: ["Diarizer"]`) + read-only `TSRP` + native `AVAssetReader` (chosen):** Keeps zero external SwiftPM or CLI dependencies, runs Parakeet Ultra and Nemotron 3 diarization natively on Core ML / Apple Neural Engine, excludes copyleft `LuxTtsG2pResources` and prebuilt Rust text-processing binaries, and exposes instant Apple-embedded Voice Memos transcripts alongside full `FluidAudio` transcription.
- **Keep an external Python transcription CLI or add an `ffmpeg` fallback:** Rejected because maintaining a separate Python environment and external media binary duplicates packaging and adds failure modes when `AVAssetReader` covers `.wav`, `.m4a`, `.qta`, `.caf`, `.mp4`, and `.mov` natively.
- **Link `FluidAudio` with default traits:** Rejected because default traits pull in text-to-speech resources under GPL-3.0 / CC-BY-SA-4.0 licenses that conflict with Cobblesmith's MIT distribution.

## Consequences

- `cobble transcribe <file>` runs with zero macOS TCC permissions and delegates model downloading and caching directly to `FluidAudio` (`--offline` disables network access); long inline outputs (> 8,000 characters) spill automatically to `~/Library/Caches/Cobblesmith/transcripts/` and return compact receipts inside the shared `{meta, results}` envelope.
- `cobble memos` and `cobble transcribe --memo` share `Cobblesmith.app`'s Full Disk Access grant, never mutate Voice Memos's library or audio files, label embedded Apple transcripts as `"source": "apple_tsrp"`, and fail explicitly with `icloud_only` when a recording is not downloaded locally.
- Non-Apple media containers (such as `.mkv` or `.webm`) fail explicitly with `unsupported_media` unless a future requirement justifies adding another decoder.

## Changelog

- 2026-12-07: [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md) supersedes "We link `FluidInference/FluidAudio` (Apache-2.0) via Swift 6.2 `traits: ["Diarizer"]` and `mattt/TSRP` (MIT, macOS 15.1+) read-only inside `CobbleTranscription`": `FluidAudio` now links only into `CobbleAudioRuntime` for the separate `cobble-ml` executable and `TSRP` only into `CobbleVoiceMemos`. It also narrows "**Link `FluidAudio` with default traits:** Rejected": default builds still exclude text-to-speech, and the opt-in `MLAudioTTS` trait enables it for `cobble-ml` alone.
