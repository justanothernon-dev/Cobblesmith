---
name: notes
description: >-
  Reads, searches, exports, and edits Apple Notes with cobble notes. Use when
  the user wants to find, jot down, update, append to, tag, pin, checklist,
  attach files to, or export an Apple Note. Not for Apple Reminders tasks or
  transcribing audio files.
---

# Notes

`cobble notes <command> --help` lists every flag; this file holds what the help leaves out. Commands run through the signed `Cobblesmith.app` **Permission Host** (`--direct` is refused with `direct_not_allowed`). Output is one JSON document with a `results` array (`shortcuts status|install|uninstall` return one flat object), and fatal failures return `{"error": {...}}`. A missing boolean key means `false` and a missing array key means `[]`.

Actionable tasks and due dates belong to the reminders skill (`cobble reminders`); a fresh transcription of an audio file belongs to the transcribe skill (`cobble transcribe`, after exporting the attachment).

## Find and read a Note

1. `cobble notes list --query "venue"` finds **Notes** by title, snippet, and unlocked body text, newest first. Add `--folder <name>`, `--account <name>`, `--tag launch`, `--pinned`, `--has checklists`, or `--updated-after 2030-05-01` to narrow it; `cobble notes list` alone lists the newest.
2. `cobble notes get <id>` reads one **Note**: its `markdown` body, `revision`, and any **Checklist Items**, tables, **Note Tags**, **Note Links** (`found`, `missing`, or `unknown`), **Note Attachments**, and **Embedded Transcripts** (Apple Notes' own transcript of a recording).

- **Paging:** pass the top-level `nextCursor` to `--cursor` with the same filters (`--limit` defaults to 25, maximum 200). A `--query`, `--tag`, or `--has` page that hits a scan cap exits `0` with `warnings` and `stoppedEarly`; page on before treating an empty result as proof of absence.
- **Accounts:** `account` is the configured alias, else the account name (such as `iCloud`). `--account` takes an alias, account name, or account identifier; `cobble notes accounts` lists them. Aliases live in `notes.accounts` of `~/.config/cobble/config.json` as `{"alias": ..., "accountId": ...}`.
- **Folders and tags:** `cobble notes folders` also lists **Smart Folders** (`kind: "smart"`), which show matching **Notes** without owning them. `cobble notes tags` counts live **Note Tags**. `--include-trashed` on `folders` and `list` adds Recently Deleted.
- **Locked Notes:** `list` shows their metadata with `locked: true`; reading the body or attachments, and every change, fails with `note_locked` (exit `4`).

Reads take one passive SQLite snapshot and never launch Notes. They need Full Disk Access on `Cobblesmith.app` (`full_disk_access_required`, exit `4`). `notes_store_not_ready` (exit `5`, `retrySafe: true`) means Notes left the store mid-write: open Notes once, then retry.

## Write a Note

`create`, `update`, `move`, `trash`, and `folder create|update|trash` need Automation access to Notes from `Cobblesmith.app` (`notes_automation_denied`; run `cobble authorize` in an interactive terminal). Each returns a **Write Receipt** (`id`, `account`, `revision`, `action`, `engine`) read back from the store. Apple Events and Shortcuts launch Notes when it is closed.

- `cobble notes create --title "Load-in plan" --body "Doors at 7" --folder Events` makes a plain **Note**; `--body-file plan.txt` reads the body from a file.
- `cobble notes update <id> --if-revision <revision> --body "Doors at 8"` replaces the whole body. Confirm before overwriting a **Note** unless the user gave an exact request. Pass the `revision` from `get`; a changed **Note** fails with `revision_conflict`, so read it again and redo the change.
- `cobble notes trash <id> --if-revision <revision>` moves it to Recently Deleted and never purges.
- `cobble notes move <id> --folder Archive` moves it within its **Notes Account**.
- `cobble notes folder create --name Archive --parent Events`, `cobble notes folder update <folder> --name Past` (rename), and `cobble notes folder trash <folder>` change one **Notes Folder**; folders never move under another parent.

`create` and `folder create` without `--account` or a folder use `notes.defaultAccount`. With no default and several accounts, or a folder name that matches twice, they fail with `ambiguous_target` (exit `10`).

To run rich changes (`create --markdown`, `append`, `pin`, `tag`, `checklist`, `attachment add`, `export-pdf`) or manage the opt-in helper Shortcut, read [references/rich-writes.md](references/rich-writes.md).

Guards, all exit `4` before anything changes:

| Code | Meaning |
| --- | --- |
| `rich_content_protected` | `update` would destroy checklists, tables, tags, links, drawings, or attachments. Use `append` instead. |
| `note_shared` | The **Note** is shared with other people; every write is refused. |
| `folder_shared` | `folder update` and `folder trash` refuse a shared **Notes Folder**. |
| `note_already_trashed` | The **Note** is in Recently Deleted. |
| `unsupported_legacy_note` | The **Note** uses legacy HTML storage. |
| `cross_account_move` | The destination folder is in another **Notes Account**. |
| `smart_folder`, `system_folder`, `duplicate_folder` | Choose a regular folder with a name unique among its siblings. |

## Note Attachments

- `cobble notes attachment inspect <id>` returns Apple Notes' stored `ocrSummary` and `handwritingText` without running recognition. Check these first.
- `cobble notes attachment inspect <id> --attachment <attachment-id> --extract-document` adds structured text, tables, lists, and barcodes from the local file through Apple Vision. Inputs over 32 MiB, 64 megapixels, or 16 PDF pages fail with `vision_input_too_large` (exit `2`).
- `cobble notes attachment export <id> --out-dir exports` copies every downloaded file (or `--out <path>` with `--attachment` for one; `--overwrite` replaces files). Preview derivatives carry `preview: true`. Cloud-only files appear in `warnings`, and `attachment_not_downloaded` means every requested file is offline: open the **Note** in Notes to download them, then retry.

## Uncertain Writes

`uncertain_write` (exit `5`, `retrySafe: false`) means the change reached Notes or Shortcuts and could not be proven, so it may have happened. **Always inspect before reporting or retrying:** run `cobble notes get <id>` for an existing **Note**, `cobble notes list --include-trashed` for a create, move, or trash, or `cobble notes folders` for a folder change. When several `--add` or `--remove` steps ran, the message names the confirmed ones. Retry only the part that is missing; a blind retry can make a second **Note** or duplicate text.
