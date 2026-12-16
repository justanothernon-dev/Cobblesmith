---
name: transcribe
description: Transcribes local audio, video, Apple Voice Memos, and Voicemails with `cobble transcribe`, reads and exports Voice Memos with `cobble memos`, and speaks text into a WAV or Opus CAF file with `cobble speak`. Not for modifying or deleting Voice Memos, reading Voicemail metadata, or transcoding non-Apple containers such as `.mkv` or `.webm`.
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

- **Output shape.** Returns plain `text` plus metadata (`file`, `durationSeconds` rounded to 1 decimal, and optional `memoId`, `voicemailId`, `title`). Silent recordings emit `"text": ""`. Pass `--timestamps` for timed `segments`, `--words` for word timestamps, or `--diarize` for anonymous speaker labels (`fluid` only, which also emits `segments`).
- **Engines.** Default `--engine fluid` runs Parakeet Ultra in `cobble-ml` and supports `--diarize`. `--engine apple` runs Apple's on-device SpeechTranscriber without `cobble-ml` and accepts `--language en-US` (or another BCP 47 tag). Pass `--offline` with either engine to require cached assets (`offline_model_unavailable` means run once online to install Apple's speech asset).
- **Spill and exports.** Output over 8,000 characters spills to `~/Library/Caches/Cobblesmith/transcripts/*.json` and returns the written path in `saved`. Pass `--inline` to keep long transcripts on `stdout`, or `--out PATH` / `--out-dir DIR` with `--format json|txt|srt|vtt|all` to export. Keep destinations outside Apple Group Containers and the Voice Memos library.
- **Batches.** Multi-file runs load models once and preserve input order. Per-file failures appear as `{file, error}` in `results` and exit `5`; a fatal error emits a top-level `error` key.
- **Voicemail transcripts.** Use `cobble phone voicemail get` to read Apple's **Embedded Transcript** instantly; use `cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555` when you need local STT on the **Voicemail** audio.

### Browse, read, and export Voice Memos

```bash
cobble memos list --query "standup" --limit 10
cobble memos list --folder "Work" --since 2026-01-01
cobble memos get 42
cobble memos export 42
cobble memos export 42 --out /tmp/memo-42.m4a
```

- **List.** `cobble memos list` returns up to 25 recordings by default (use `--limit N` or `--all`, plus `--query`, `--folder`, `--since`, `--deleted`). Each item reports `id`, `title`, `date`, `durationSeconds`, `local`, and `hasTranscript` (omitted when unknown). For meaning-based search across Voice Memos and other Apple apps, use `skills/search` (`cobble search`).
- **Get (instant, Apple-only).** `cobble memos get 42` returns recording metadata plus an inline `transcript` string from Apple's **Embedded Transcript** when available (omitted when unavailable or empty). It never runs local STT; run `cobble transcribe --memo 42` to transcribe audio locally.
- **Title resolution for `--memo`.** A single exact normalized title match resolves uniquely. Duplicate exact titles or multiple substring matches exit `10` with `ambiguous_target`; retry with the chosen candidate's `id`.
- **Export.** `cobble memos export 42` copies the original audio file read-only. `--out` is optional and defaults to `$TMPDIR/cobble-memos/<id>-<sanitized-title>.m4a`, returning `path` and `bytes`. Undownloaded or zero-byte recordings return `icloud_only`; download them in Voice Memos and retry.

### Speak text into an audio file

```bash
cobble speak "Your order is ready."
cobble speak --out /tmp/reply.caf --voice en_us_Miles --temperature 0.8 "Your order is ready."
cobble speak --text-file /tmp/script.txt --format wav
```

- **Defaults and receipt.** Uses Phonon 31m (`en_us_Miles` default; `--temperature` `> 0`, default `0.8`). `--out` is optional and defaults to `$TMPDIR/cobble-speak/speech-<timestamp>.<wav|caf>` (`.caf` selects Opus CAF; otherwise 16-bit PCM WAV). The receipt reports `path`, `format`, `model`, `voice`, `durationSeconds`, and `bytes`. Choose any explicit `--out` outside Apple Group Containers.
- **Opt-in TTS build.** Neural speech requires `cobble-ml` built with `--traits MLAudioTTS` (`scripts/install-macos.sh --with-tts`). A `capability_not_built` error includes the rebuild command in `remediation`. Ask the person before rebuilding with it because it links GPL-3.0-or-later and CC-BY-SA-4.0 pronunciation data into `cobble-ml`.

## Permissions and Model Listener

- **Permissions.** Local file transcription and `cobble speak` need no macOS privacy grants. `cobble memos`, `cobble transcribe --memo 42`, and `cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555` route through the `Cobblesmith.app` **Permission Host** for Full Disk Access (`--voicemail` refuses `--direct`).
- **Warm models and listener.** `cobble ml warm --models asr,tts` downloads models ahead of time; `--offline` reports missing assets with `model_not_cached` or `offline_model_unavailable`. On certificate-signed GUI installs, `cobble ml listener install` enables the Mach XPC **Model Listener** for neural voices and plain Parakeet transcription (`listener_signing_required` on ad-hoc installs). Requests with `--diarize`, audio over 100 MB, or no loaded listener run `cobble-ml` one-shot.
