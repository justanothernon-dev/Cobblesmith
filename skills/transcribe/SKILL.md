---
name: transcribe
description: Transcribe audio, video, Voice Memos, and Voicemails locally, browse Voice Memos, and speak text to audio via cobble transcribe, memos, and speak.
---

# Transcribe, memos, & speak

Run `cobble transcribe --help`, `cobble memos --help`, or `cobble speak --help` for all flags.

## Transcribe local files, Voice Memos, or Voicemails

```bash
cobble transcribe recording.m4a
cobble transcribe --timestamps --diarize meeting.m4a
cobble transcribe --engine apple --language en-US interview.mov
cobble transcribe --memo 42
cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555
```

## Browse, read, & export Voice Memos

```bash
cobble memos list --query "standup" --limit 10
cobble memos list --folder "Work" --since 2030-01-01
cobble memos get 42
cobble memos export 42
cobble memos export 42 --out /tmp/memo-42.m4a
```

## Speak text to audio

```bash
cobble speak "Your order is ready."
cobble speak --out /tmp/reply.caf --voice en_us_Miles --temperature 0.8 "Your order is ready."
cobble speak --text-file /tmp/script.txt --format wav
```

## Notes

- **Engines & flags:** default `--engine fluid` runs local ASR in `cobble-ml` and supports `--diarize` (anonymous speaker labels + `segments`); `--engine apple` uses Apple SpeechTranscriber without `cobble-ml` (`--language en-US`, etc.). Non-Apple containers (`.mkv`, `.webm`) are unsupported.
- **Long transcripts & exports:** outputs over 8,000 chars spill to `~/Library/Caches/Cobblesmith/transcripts/*.json` (`saved` path); pass `--inline` to keep on stdout, or `--out`/`--out-dir` with `--format json|txt|srt|vtt|all`. Multi-file batches load models once.
- **Voice Memos vs Voicemails:** `cobble memos get 42` returns Apple's instant Embedded Transcript (never runs local STT); use `cobble transcribe --memo 42` (ID or title) or `--voicemail <uuid>` for local STT (see the phone skill for Voicemail metadata/Apple transcripts, and the search skill for cross-app semantic search).
- **Speak:** defaults to `--voice en_us_Miles`, `--temperature 0.8`, auto-saving under `$TMPDIR/cobble-speak/` (`.caf` = Opus CAF, otherwise 16-bit PCM WAV). Requires `cobble-ml` built with `--with-tts`.
- **Warm models & listener:** `cobble ml warm --models asr,tts` pre-downloads models (`--offline` forbids downloads); `cobble ml listener install` keeps neural ASR/TTS warm on signed installs (`--diarize` and >100 MB audio run one-shot).
