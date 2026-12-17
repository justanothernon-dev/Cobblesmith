---
name: notes
description: Read, search, edit, and export Apple Notes via cobble notes.
---

# Notes

Run `cobble notes <verb> --help` for all flags. Reads take a passive SQLite snapshot without launching Notes; writes launch Notes when closed.

## Find & read

```bash
cobble notes list --query "venue" --folder Events
cobble notes get <id>
cobble notes accounts
cobble notes folders
cobble notes tags
```

## Write & organize

```bash
cobble notes create --title "Load-in plan" --body "Doors at 7" --folder Events
cobble notes update <id> --if-revision <revision> --body "Doors at 8"
cobble notes move <id> --folder Archive
cobble notes trash <id> --if-revision <revision>
cobble notes folder create --name Archive --parent Events
cobble notes folder update <folder> --name Past
cobble notes folder trash <folder>
```

## Attachments

```bash
cobble notes attachment inspect <id>
cobble notes attachment inspect <id> --attachment <attachment-id> --extract-document
cobble notes attachment export <id> --out-dir exports
```

## Details

- **Revisions & guards:** pass the `revision` from `get` to `update`/`trash`. `update` replaces the whole body and refuses notes with native checklists, tables, tags, links, or attachments (`rich_content_protected` — use `append` instead). Shared notes and locked notes are read-only/blocked; `trash` moves to Recently Deleted without purging; `move` stays within one Notes Account.
- **Paging & accounts:** follow `nextCursor` with `--cursor` when `stoppedEarly` appears. `--account` accepts an alias (from `notes.accounts` in `~/.config/cobble/config.json`), account name, or ID; add `--include-trashed` to `list`/`folders` for Recently Deleted.
- **Attachments:** check stored `ocrSummary`/`handwritingText` via plain `attachment inspect` before running Apple Vision (`--extract-document`, max 32 MiB / 64 MP / 16 PDF pages).
- **Uncertain writes:** on `uncertain_write`, inspect with `cobble notes get <id>` (or `list --include-trashed` / `folders`) before retrying.

## References

- Rich changes (`create --markdown`, `append`, `pin`, `tag`, `checklist`, `attachment add`, `export-pdf`) and the opt-in helper Shortcut: [references/rich-writes.md](references/rich-writes.md)
- Actionable tasks belong in the reminders skill; fresh audio transcription belongs in the transcribe skill (export the attachment first).
