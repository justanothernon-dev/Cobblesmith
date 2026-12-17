---
name: phone
description: Read Mac Call History and Voicemails (including Apple Embedded Transcripts) via cobble phone.
---

# Phone

Passive and read-only (never opens Phone.app or FaceTime.app). Run `cobble phone calls list --help` or `cobble phone voicemail list --help` for all flags.

## Calls & Voicemails

```sh
cobble phone calls list --direction missed --since 7d --limit 25    # --contact accepts Handle or Contact Card name
cobble phone calls get <id>                                         # check blockedByExtension/junkConfidence for filtered calls
cobble phone voicemail list --unread --limit 20                     # default --mailbox inbox (blocked|deleted|all); --from <name|handle>
cobble phone voicemail list --query "appointment"                   # resumable search: keep passing nextCursor (--cursor) while stoppedEarly: true
cobble phone voicemail list --mailbox all --type carrier            # --type carrier|facetime-audio|facetime-video
cobble phone voicemail get <uuid>                                   # returns Apple Embedded Transcript inline when hasTranscript: true
cobble phone voicemail export <uuid> --out ./voicemail.amr
cobble transcribe --voicemail <uuid>                                # local STT when Apple transcript is missing (see transcribe skill)
```

If the store isn't ready (`*_store_not_ready`), open Phone.app or FaceTime.app once and retry; for Full Disk Access setup, see the cobblesmith-setup skill.
