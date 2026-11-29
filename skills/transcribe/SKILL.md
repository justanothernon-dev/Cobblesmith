---
name: transcribe
description: Transcribes local audio, video, and Apple Voice Memos with granny transcribe. Browses and searches Voice Memos, reads embedded transcripts, and exports audio read-only with granny memos. Not for modifying or deleting Voice Memos or transcoding non-Apple containers such as .mkv or .webm.
---

# Transcribe

Use `granny transcribe --help` and `granny memos --help` for commands and flags.

- **Permissions.** `granny transcribe <file>...` runs in-process with zero macOS permissions. `granny transcribe --memo <id|query>` and every `granny memos` subcommand use the `Granny.app` Permission Host for Full Disk Access. `--direct` uses the calling process and its grants. `--no-direct` selects host routing for commands that need it.
- **Read the JSON envelope.** Commands return plain `{meta, results}` or `{error}` JSON without `--json` or `--human`. An inline transcription has one `text` field and includes `words` only with `--words`. Transcripts over 8,000 characters spill to `~/Library/Caches/GrannySwift/transcripts/*.json` and return a `{file, duration, characters, saved}` receipt. Use `--inline` to keep the transcript on stdout, or `--out` or `--out-dir` to write to a chosen destination and receive a receipt. `saved` lists the written paths.
- **Models and exports.** `--diarize` runs Nemotron 3 alongside Parakeet Ultra to label speakers. `--offline` uses cached models and forbids downloads. `--format json|txt|srt|vtt|all` requires `--out` or `--out-dir`. Use a destination outside the Voice Memos library for every export. Transcription refuses to overwrite input media, and `--memo` transcription and `memos export` reject destinations inside the library.
- **Check batch results.** A multi-file batch loads models once and preserves input order. Per-file failures appear as `{file, error}` in `results`, set `meta.partialFailure: true`, and cause a non-zero exit. Read the successful entries and retry only the failed files.
- **Read Voice Memos without changing the library.** `granny memos transcript <id>` reads Apple's embedded transcript immediately when available and tags it `"source": "apple_tsrp"`. Use `granny transcribe --memo <id>` to run Parakeet Ultra on the recording. Undownloaded or zero-byte recordings return `icloud_only` when the audio is needed. Download the recording in Voice Memos and retry. An ambiguous `--memo <query>` exits `10` with `ambiguous_target` and `{id, title, date, duration, local}` candidates. Pass the intended candidate's `id` to `--memo`.
