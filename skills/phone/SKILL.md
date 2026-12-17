---
name: phone
description: Read Mac Call History and Voicemails (including Apple Embedded Transcripts) via cobble phone.
---

# Phone

All `cobble phone` commands are passive and read-only (never open Phone.app or FaceTime.app). Run `cobble phone calls list --help` or `cobble phone voicemail list --help` for all flags.

## Calls

```sh
cobble phone calls list --direction missed --since 7d --limit 25
cobble phone calls get <id>
```

## Voicemails

```sh
cobble phone voicemail list --unread --limit 20
cobble phone voicemail list --query "appointment"
cobble phone voicemail list --mailbox all --type carrier
cobble phone voicemail get <uuid>
cobble phone voicemail export <uuid> --out ./voicemail.amr
cobble transcribe --voicemail <uuid>
```

## Notes

- **Blocked/filtered calls:** still report `direction: "missed"`; inspect `blockedByExtension` and `junkConfidence` on `calls get` to tell them apart.
- **Resumable search:** `voicemail list --query` checks a bounded batch per call; when `stoppedEarly: true` appears, keep passing `nextCursor` via `--cursor` until absent (even across an empty page).
- **Transcripts:** `voicemail get` returns Apple's **Embedded Transcript** inline when `hasTranscript: true`. When missing, run `cobble transcribe --voicemail <uuid>` (see the transcribe skill for local ASR options).
- **Filters & handles:** default mailbox is `inbox` (`--mailbox inbox|blocked|deleted|all`, `--type carrier|facetime-audio|facetime-video`). `--contact` (calls) and `--from` (voicemails) take a Handle or Contact Card name.
- **Store readiness:** if the store isn't ready (`*_store_not_ready`), open Phone.app or FaceTime.app once and retry; for Full Disk Access setup, see the cobblesmith-setup skill.
