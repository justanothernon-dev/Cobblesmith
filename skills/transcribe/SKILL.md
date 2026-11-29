---
name: transcribe
description: Transcribes local audio, video, and Apple Voice Memos with GrannySwift's `granny transcribe`, and browses, searches, reads embedded transcripts, and exports recordings read-only with `granny memos`. Not for modifying or deleting Voice Memos or transcoding non-Apple containers such as `.mkv` or `.webm`.
---

# Transcribe

Use `granny transcribe --help` and `granny memos --help` for commands and flags.

- **Permissions.** `granny transcribe <file>...` runs in-process with zero macOS permissions. `granny transcribe --memo <id|query>` and every `granny memos` subcommand use the `Granny.app` Permission Host for Full Disk Access. `--direct` uses the calling process and its grants. `--no-direct` selects host routing for commands that need it.
- **Read the JSON envelope.** Commands return plain `{meta, results}` or `{error}` JSON without `--json` or `--human`. An inline `granny transcribe` result has one `text` field and includes `words` only with `--words`. `granny transcribe` outputs over 8,000 characters spill to `~/Library/Caches/GrannySwift/transcripts/*.json` and return a `{file, duration, characters, saved}` receipt. Use `--inline` to keep long `granny transcribe` output on stdout, or `--out` or `--out-dir` to write to a chosen destination and receive a receipt. `saved` lists the written paths.
- **Models and exports.** `--diarize` runs Nemotron 3 alongside Parakeet Ultra to label speakers. `--offline` uses cached models and forbids downloads. `--format json|txt|srt|vtt|all` requires `--out` or `--out-dir`. Use a destination outside Apple Group Containers and the Voice Memos library for every export and spill; transcription refuses overwriting input media or writing into protected containers.
- **Check batch results.** A multi-file batch loads models once and preserves input order. Per-file failures appear as `{file, error}` in `results`, set `meta.partialFailure: true`, and cause a non-zero exit. Read the successful entries and retry only the failed files.
- **Read Voice Memos without changing the library.** `granny memos transcript <id>` reads Apple's embedded transcript directly with `"source": "apple_tsrp"` (no auto-spill). Use `granny transcribe --memo <id|query>` to run Parakeet Ultra on the recording. Undownloaded or zero-byte recordings return `icloud_only` when the audio is needed; download the recording in Voice Memos and retry. For `--memo <query>`, a single exact normalized title match resolves uniquely; duplicate exact titles or multiple substring matches exit `10` with `ambiguous_target` and candidates carrying `id`, `title`, `local`, plus `date` and `duration` when present, so you can pass the intended `id`.
