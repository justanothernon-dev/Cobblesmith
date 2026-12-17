---
name: transcribe
description: Transcribes audio, video, Voice Memos, and Voicemails locally with cobble transcribe, browses and exports Apple Voice Memos with cobble memos, and speaks text to WAV or CAF with cobble speak. Use when the user wants a transcript, speaker labels, Voice Memo lookup or export, or local text-to-speech. Not for reading Call History or Apple's built-in voicemail metadata (the phone skill).
---

# Transcribe

Use `cobble transcribe --help`, `cobble memos --help`, and `cobble speak --help` for flags. Every command writes one single-document JSON object to `stdout` with one item per line in `results`.

## Core workflows

### Transcribe audio, video, Voice Memos, or Voicemails

```bash
cobble transcribe recording.m4a
cobble transcribe --timestamps --diarize meeting.m4a
cobble transcribe --engine apple --language en-US interview.mov
cobble transcribe --memo 42
cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555
```

- **Output shape.** Silent recordings emit `"text": ""`. Pass `--timestamps` for timed `segments`, `--words` for word timestamps, or `--diarize` for anonymous speaker labels (`fluid` only, which also emits `segments`). Non-Apple containers such as `.mkv` or `.webm` are unsupported.
- **Engines.** Default `--engine fluid` runs local ASR in `cobble-ml` and supports `--diarize`. `--engine apple` runs Apple's on-device SpeechTranscriber without `cobble-ml` and accepts `--language en-US` (or another BCP 47 tag). Pass `--offline` with either engine to require cached assets (`offline_model_unavailable` means run once online to install Apple's speech asset).
- **Spill and exports.** Output over 8,000 characters spills to `~/Library/Caches/Cobblesmith/transcripts/*.json` and returns the written path in `saved`. Pass `--inline` to keep long transcripts on `stdout`, or `--out PATH` / `--out-dir DIR` with `--format json|txt|srt|vtt|all` to export. Keep destinations outside Apple Group Containers and the Voice Memos library.
- **Batches.** Multi-file runs load models once and preserve input order. Per-file failures appear as `{file, error}` in `results` and exit `5`; a fatal error emits a top-level `error` key.
- **Voicemail transcripts.** Use `cobble phone voicemail get` to read Apple's **Embedded Transcript** instantly; use `cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555` when you need local STT on the **Voicemail** audio.

### Browse, read, and export Voice Memos

```bash
cobble memos list --query "standup" --limit 10
cobble memos list --folder "Work" --since 2030-01-01
cobble memos get 42
cobble memos export 42
cobble memos export 42 --out /tmp/memo-42.m4a
```

- **List.** `cobble memos list` returns up to 25 recordings by default (use `--limit N` or `--all`, plus `--query`, `--folder`, `--since`, `--deleted`). For meaning-based search across Voice Memos and other Apple apps, use the search skill (`cobble search`).
- **Get (instant, Apple-only).** `cobble memos get 42` returns recording metadata plus an inline `transcript` string from Apple's **Embedded Transcript** when available (omitted when unavailable or empty). It never runs local STT; run `cobble transcribe --memo 42` to transcribe audio locally.
- **Title resolution for `--memo`.** A single exact normalized title match resolves uniquely. Duplicate exact titles or multiple substring matches exit `10` with `ambiguous_target`; retry with the chosen candidate's `id`.
- **Export.** `cobble memos export 42` copies the original audio file read-only. `--out` is optional and defaults to `$TMPDIR/cobble-memos/<id>-<sanitized-title>.m4a`, returning `path` and `bytes`. Undownloaded or zero-byte recordings return `icloud_only`; download them in Voice Memos and retry.

### Speak text into an audio file

```bash
cobble speak "Your order is ready."
cobble speak --out /tmp/reply.caf --voice en_us_Miles --temperature 0.8 "Your order is ready."
cobble speak --text-file /tmp/script.txt --format wav
```

- **Defaults and output.** Defaults to `--voice en_us_Miles` and `--temperature 0.8` (`> 0`). `--out` is optional and defaults to `$TMPDIR/cobble-speak/speech-<timestamp>.<wav|caf>` (`.caf` selects Opus CAF; otherwise 16-bit PCM WAV). Choose any explicit `--out` outside Apple Group Containers.
- **Opt-in TTS build.** Neural speech requires `cobble-ml` built with `--traits MLAudioTTS` (`scripts/install-macos.sh --with-tts`). A `capability_not_built` error includes the rebuild command in `remediation`. Ask the person before rebuilding with it because it links GPL-3.0-or-later and CC-BY-SA-4.0 pronunciation data into `cobble-ml`.

## Permissions and Model Listener

- **Permissions.** Local file transcription and `cobble speak` need no macOS privacy grants. `cobble memos`, `cobble transcribe --memo 42`, and `cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555` route through the `Cobblesmith.app` **Permission Host** for Full Disk Access (`--voicemail` refuses `--direct`).
- **Warm models and listener.** `cobble ml warm --models asr,tts` downloads models ahead of time; `--offline` reports missing assets with `model_not_cached` or `offline_model_unavailable`. On certificate-signed GUI installs, `cobble ml listener install` enables the Mach XPC **Model Listener** for neural voices and plain local ASR (`listener_signing_required` on ad-hoc installs). Requests with `--diarize`, audio over 100 MB, or no loaded listener run `cobble-ml` one-shot.
