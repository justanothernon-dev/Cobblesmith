# Rich Note changes through the helper Shortcut

Open this when you need `create --markdown`, `append`, `pin`, `tag`, `checklist`, `attachment add`, or `export-pdf`, which run through the opt-in helper Shortcut.

## Install and check the helper Shortcut

- `cobble notes shortcuts status` reports whether the helper Shortcut is installed and which Notes actions this Mac offers. Without it, these commands fail with `notes_shortcut_not_installed` or `notes_shortcut_invalid` (exit `4`); reinstall when status reports an older workflow version.
- `cobble notes shortcuts install` runs in an interactive terminal and asks the user to confirm the import in Shortcuts. Ask the user before running it. `cobble notes shortcuts uninstall` forgets the helper; the user deletes it in Shortcuts.
- On first use, Shortcuts may ask on screen to let the helper use Notes or a file. Someone has to allow it; an unanswered prompt ends as an **Uncertain Write**.

## Per command

- `cobble notes append <id> --body "Doors at 8" --section Schedule` adds text under a **Note Section** heading (`--prepend` inserts at the start) and keeps existing native content. `--body-file` reads the text from a file.
- `cobble notes append <id> --markdown --body-file table.md` adds a native table when the file holds a Markdown table: a header row, a divider row, then one row per line.

  ```markdown
  | Task | Owner |
  | --- | --- |
  | Doors | Sam |
  ```

- `cobble notes append <id> --markdown --body "[Run sheet](applenotes://showNote?identifier=<note-id>)"` adds a **Note Link** to another **Note** by its identifier.
- `cobble notes create --markdown --title "Run sheet" --body "## Doors"` works only in an iCloud account (`markdown_account_unsupported`).
- `cobble notes pin <id> --pinned true` pins; `--pinned false` unpins.
- `cobble notes tag <id> --add launch --remove draft` adds, then removes, each **Note Tag** (repeat either flag); removing an absent tag skips its step.
- `cobble notes checklist <id> --add "Book venue" --add "Send invites"` adds **Checklist Items**. Ask the user to check or uncheck existing items in Notes.
- `cobble notes attachment add <id> --file flyer.pdf` attaches a regular file of up to 25 MiB.
- `cobble notes export-pdf <id> --out run-sheet.pdf` works on shared **Notes**, though it drives Notes and waits on the **Write Lane**.
- `notes_shortcut_refused` (exit `4`) means the helper could not single out the **Note** by its title and text. Give it a unique title or line.
