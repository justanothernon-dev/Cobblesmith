---
name: transcribe
description: Transcribe audio, video, Voice Memos, and Voicemails locally, browse Voice Memos, and speak text to audio via cobble transcribe, memos, and speak.
---

# Transcribe, memos, & speak

Run `cobble transcribe --help`, `cobble memos --help`, or `cobble speak --help` for all flags. Non-Apple containers (`.mkv`, `.webm`) are unsupported.

## Transcribe local files, Voice Memos, or Voicemails

```bash
cobble transcribe recording.m4a                                     # default --engine fluid; >8k chars spills to Caches/transcripts/
cobble transcribe --inline recording.m4a                            # keep long transcripts on stdout
cobble transcribe --timestamps --diarize meeting.m4a                # speaker labels + segments
cobble transcribe --format srt --out-dir ./captions interview.mov   # --format json|txt|srt|vtt|all
cobble transcribe --engine apple --language en-US interview.mov     # Apple SpeechTranscriber (no cobble-ml needed)
cobble transcribe --memo 42                                         # local STT for a Voice Memo (ID or title)
cobble transcribe --voicemail 11111111-2222-4333-8444-555555555555  # local STT for a Voicemail (see phone skill for metadata/Apple transcripts)
```

## Browse, read, & export Voice Memos

```bash
cobble memos list --query "standup" --limit 10
cobble memos list --folder "Work" --since 2030-01-01
cobble memos get 42                                                 # returns Apple's instant Embedded Transcript (never runs local STT)
cobble memos export 42                                              # exports audio to default path
cobble memos export 42 --out /tmp/memo-42.m4a
```

## Speak text to audio

```bash
cobble speak "Your order is ready."                                 # auto-saves under $TMPDIR/cobble-speak/ (requires --with-tts build)
cobble speak --out /tmp/reply.caf --voice en_us_Miles --temperature 0.8 "Your order is ready."  # .caf = Opus CAF; else 16-bit PCM WAV
cobble speak --text-file /tmp/script.txt --format wav
```

Pre-download models with `cobble ml warm --models asr,tts` (`--offline` forbids downloads), and keep neural ASR/TTS warm on signed installs with `cobble ml listener install` (`--diarize` and >100 MB audio run one-shot). Cross-app search belongs in the search skill.
