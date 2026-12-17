# Sidebar: Reminder Lists, Sections, List Groups, Smart Lists, and Templates

Open this to create, change, or delete a container. Read the sidebar first (`cobble reminders sidebar`) and target containers by UUID where titles repeat. Confirm with the user before running `list delete --force`, `section delete --force`, or `group delete --delete-lists --force` because non-empty deletions can remove Reminders too; an exact request already supplies that approval.

## Reminder Lists

```bash
cobble reminders sidebar list create --title Studio --color blue
cobble reminders sidebar list update Studio --title "Studio Ops" --group Work
cobble reminders sidebar list update Studio --pinned true
cobble reminders sidebar list delete Studio --force
```

- `--no-group` takes a **Reminder List** out of its **List Group**. `--pinned true|false` runs on its own.
- Deleting a **Reminder List** that still holds **Reminders** needs `--force` (exit `4`, `list_not_empty`).

## Sections

```bash
cobble reminders sidebar section create --list Studio --title Dispatch
cobble reminders sidebar section update Dispatch --list Studio --title Shipping
cobble reminders sidebar section update Shipping --list Studio --first
cobble reminders sidebar section delete Shipping --list Studio --force
```

- `update` either renames (`--title`) or reorders (`--first`, `--last`, `--before`, `--after`), one per call.
- Deleting a **Section** that still holds **Reminders** needs `--force` (exit `4`, `section_not_empty`), because those **Reminders** can go with it. Move them out first with `cobble reminders update <id> --clear section` when they should stay.

## List Groups

```bash
cobble reminders sidebar group create --title Work --list Studio --list Errands
cobble reminders sidebar group update Work --title Projects --list Errands --list Studio
cobble reminders sidebar group update Projects --last
cobble reminders sidebar group delete Projects
```

- `update --list` (repeatable) names every child **Reminder List** in the new order; it reorders and does not add or remove members. Membership changes go through `sidebar list update <list> --group` or `--no-group`.
- Deleting a **List Group** keeps its **Reminder Lists**; `--delete-lists --force` deletes them too.

## Smart Lists

```bash
cobble reminders sidebar smart-list create --title "Launch Radar" --tag launch --flagged true --match all
cobble reminders sidebar smart-list create --title "Not Errands" --exclude-list Errands --date today
cobble reminders sidebar smart-list update "Launch Radar" --replace-rules --tag launch --include-list Studio --include-list Errands
cobble reminders sidebar smart-list update "Launch Radar" --title "Launch Watch" --color orange
cobble reminders sidebar smart-list delete "Launch Watch"
```

- Rules: `--tag` (repeatable), `--date today` or `--from`/`--to` dates, `--time morning|afternoon|evening|night|no-time`, `--priority`, `--flagged true|false`, `--include-list` or `--exclude-list` (repeatable; one or the other, exit `2` for both), a location (`--location-title` with coordinates or `--location-address`), or `--vehicle connected|disconnected`. `--match all|any` combines them.
- Rule flags on `update` replace every existing rule, so they need `--replace-rules` with the complete rule set (exit `2`, `replace_rules_required`). Title, appearance, and `--pinned true|false` edits keep the saved rules untouched. Only custom **Smart Lists** change.

## Templates

```bash
cobble reminders sidebar template create --title "Release Checklist" --list Studio
cobble reminders sidebar template apply "Release Checklist" --title "Release 2.4"
cobble reminders sidebar template delete "Release Checklist"
```

- A Template is a saved copy of a **Reminder List**. `apply` creates a new **Reminder List** from it; `sidebar --kind templates` shows its Sections and item titles first.
