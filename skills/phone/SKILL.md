---
name: phone
description: Reads Mac Call History and Voicemails (including Apple's Embedded Transcripts) passively via cobble phone. Use when the user asks who called, about missed calls, what a voicemail said, or to export voicemail audio. Not for Apple Messages, editing Contact Cards, or transcribing Voicemails locally (the transcribe skill).
---

# Phone

All `cobble phone` commands are read-only, run through the signed `Cobblesmith.app` Permission Host, and never launch Phone.app or FaceTime.app or trigger privacy prompts. Parse stdout as one JSON document: a `results` array with one Call or Voicemail per line, or `{"error": {...}}` on failure.

## Calls

- `cobble phone calls list` - Calls newest first (default limit `25`, max `200`). Run `cobble phone calls list --help` for filters (`--direction`, `--service`, `--media`, `--contact`, `--unread`, `--since`, `--before`, `--limit`, `--cursor`).
- `cobble phone calls get <id>` - one Call by the `id` from `list` (a UUID, opaque string, or local-only `pk-<n>` valid only on this Mac).

Example:

```sh
cobble phone calls list --direction missed --since 7d --limit 25
cobble phone calls get <id>
```

Blocked or filtered Calls still report `direction: "missed"`; inspect `blockedByExtension` and `junkConfidence` on `calls get` to distinguish them. Pass line-1 `nextCursor` to `--cursor` for the next page.

## Voicemails

- `cobble phone voicemail list` - Voicemails newest first without transcript text. Default mailbox is `inbox` (`--mailbox inbox|blocked|deleted|all`); filter by type with `--type carrier|facetime-audio|facetime-video` (run `cobble phone voicemail list --help` for all filters).
- `cobble phone voicemail list --query <query>` - bounded, resumable case-insensitive search across sender Contact Card name, sender Handle, and Apple Embedded Transcript, adding `transcriptSnippet` (up to 300 characters) on transcript hits.
- `cobble phone voicemail get <uuid>` - one Voicemail by UUID with its plain-string `transcript` inline when available, plus `callId` and `recipient` when present.
- `cobble phone voicemail export <uuid> --out <path>` - copies downloaded audio bytes to a new owner-only file (an existing directory receives `<UUID>.<ext>`).

Example:

```sh
cobble phone voicemail list --unread --limit 20
cobble phone voicemail list --query "appointment"
cobble phone voicemail get <uuid>
cobble phone voicemail export <uuid> --out ./voicemail.amr
cobble transcribe --voicemail <uuid>
```

`mailbox` is omitted for `inbox` and emitted for `blocked` or `deleted`; `unread` appears only when true.

- **Resumable search:** Each `--query` call checks a bounded number of Voicemails. When line 1 carries `stoppedEarly: true`, pass `nextCursor` to `--cursor` and repeat the same query until `nextCursor` is absent. A page can return `results: []` and still carry a `nextCursor`.
- **Missing or unreadable transcripts:** `hasTranscript: false` omits `transcript`; run `cobble transcribe --voicemail <uuid>` (default `fluid` local ML engine, or `--engine apple` for Apple Speech) when local audio exists. On a corrupt archive, `voicemail get` still returns metadata with a line-1 warning.
- **Export and transcription limits:** Accepts local AMR, M4A, and audio MOV assets up to 100 MiB. `icloud_only` (exit `3`) means local audio is missing or empty; `unsupported_media` (exit `2`) covers FaceTime video and unsupported formats; `voicemail_asset_too_large` (exit `4`) exceeds 100 MiB; `unsafe_voicemail_asset` (exit `5`) flags symlinks or unsafe asset paths; `overwrite_refused` (exit `2`) and `protected_output_path` (exit `4`) protect the destination path. Do not combine file paths, `--memo`, and `--voicemail` in one transcription call.

## Permissions, Contacts, and Error Recovery

- `--direct` is always refused with `direct_not_allowed` (exit `4`), even when config sets `direct: true`.
- Without Full Disk Access for `Cobblesmith.app`, reads exit `4` with `full_disk_access_required`; ask the user to grant it in System Settings (see the cobblesmith-setup skill).
- `calls_store_not_ready` or `voicemail_store_not_ready` (exit `5`, `retrySafe: true`) means the store's `-shm` file is missing; ask the user to open Phone.app or FaceTime.app once, then retry. `calls_schema_unsupported` or `voicemail_schema_unsupported` means a macOS update changed the store; update `cobble`.
- `unsupported_filter` (exit `2`) means this Mac's store lacks a column required by the requested filter. Report that the filter is unavailable; do not broaden to `--mailbox all` or drop `--type` unless the user asks for unfiltered results.
- A store untouched for more than 24 hours still exits `0` with `storeModifiedAt` and a line-1 warning. `cobble doctor` reports passive `calls` and `voicemail` diagnostics.
- `--contact` (Calls) and `--from` (Voicemails) accept a Handle or Contact Card name. A name matching several Contact Cards exits `10` with `ambiguous_contact` and no candidates; retry with an exact Handle.
- `displayName` resolves from Contacts when granted and falls back to carrier caller ID on single-participant Calls.
