---
name: reminders
description: Read, search, and manage Apple Reminders, lists, and sections via cobble reminders.
---

# Reminders

Run `cobble reminders <verb> --help` for all flags. IDs accept full UUIDs, `x-apple-reminderkit://` URIs, or unique 8+ hex prefixes.

## Catch up, find, & sidebar

```bash
cobble reminders list --overdue
cobble reminders list --window today --created-today             # open items (25/page, max 500); follow nextCursor (--cursor)
cobble reminders list --window 7d                                # --window today|tomorrow|--window now|<N>d|<N>h (one window/overdue/from-to per call)
cobble reminders list --from 2030-05-01 --to 2030-05-15
cobble reminders list --query "invoice" --state all
cobble reminders list --list Errands --section Morning --flagged # config.json allowlist applies unless --all-lists
cobble reminders list --tag finance --state completed
cobble reminders list --parent 1A2B3C4D
cobble reminders get 1A2B3C4D
cobble reminders tags
cobble reminders sharees --list Crew
cobble reminders deleted                                         # restore a deleted UUID via move --list
cobble reminders sidebar                                         # lists, sections, groups, smart lists, templates
cobble reminders sidebar --kind lists
```

## Create, update, move, & delete

```bash
cobble reminders create --title "Review proofs" --list Studio --due "2030-05-18 15:00" --early-reminder 1d --url https://example.org/proofs --tag print
cobble reminders update 1A2B3C4D --due tomorrow --add-tag urgent --clear early-reminder
cobble reminders update 1A2B3C4D 5E6F7A8B --flagged --priority high  # multi-ID for shared fields (--title/--notes/--subtask/--image are single-ID)
cobble reminders update 1A2B3C4D 5E6F7A8B --completed true           # runs alone; repeating reminders advance same ID (recurringAdvanced: true)
cobble reminders move 1A2B3C4D --list Studio --section Dispatch      # keeps UUID in place
cobble reminders reorder 1A2B3C4D --first
cobble reminders delete 1A2B3C4D 5E6F7A8B
```

## Notes

- **Uncertain writes:** on `status: "uncertain"`, run its `nextCommand` before retrying.
- **References:** date/clear syntax, repeat rules, alarms, location, When Messaging, Subtasks, and ordering: [references/writing-reminders.md](references/writing-reminders.md) · managing Lists, Sections, Groups, Smart Lists, and Templates: [references/sidebar.md](references/sidebar.md) · cross-app search: the search skill (`cobble search "invoice"`).
