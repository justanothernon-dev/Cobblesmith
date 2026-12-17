---
name: notes
description: Read, search, edit, and export Apple Notes via cobble notes.
---

# Notes

Run `cobble notes <verb> --help` for all flags. Reads take a passive SQLite snapshot without launching Notes; writes launch Notes when closed.

## Find, read, & attachments

```bash
cobble notes list --query "venue" --folder Events                                      # follow nextCursor (--cursor) when stoppedEarly; --include-trashed for Recently Deleted
cobble notes get <id>                                                                  # full note + revision token for update/trash
cobble notes accounts                                                                  # list accounts (--account accepts alias, name, or ID)
cobble notes folders                                                                   # --include-trashed includes Recently Deleted
cobble notes tags
cobble notes attachment inspect <id>                                                   # check stored ocrSummary/handwritingText first
cobble notes attachment inspect <id> --attachment <attachment-id> --extract-document   # Apple Vision OCR (max 32 MiB, 64 MP, 16 PDF pages)
cobble notes attachment export <id> --out-dir exports
```

## Write & organize

```bash
cobble notes create --title "Load-in plan" --body "Doors at 7" --folder Events
cobble notes update <id> --if-revision <revision> --body "Doors at 8"                  # replaces whole body; refuses rich notes (rich_content_protected -> use append)
cobble notes move <id> --folder Archive                                                # stays within one Notes Account
cobble notes trash <id> --if-revision <revision>                                       # moves to Recently Deleted without purging
cobble notes folder create --name Archive --parent Events
cobble notes folder update <folder> --name Past
cobble notes folder trash <folder>
```

## Details

- **Guards & uncertain writes:** shared/locked notes are read-only/blocked. On `uncertain_write`, inspect with `cobble notes get <id>` (or `list --include-trashed` / `folders`) before retrying.
- **References:** rich changes (`create --markdown`, `append`, `pin`, `tag`, `checklist`, `attachment add`, `export-pdf`) and opt-in helper Shortcut: [references/rich-writes.md](references/rich-writes.md) · tasks belong in the reminders skill; audio transcription belongs in the transcribe skill (export first).
