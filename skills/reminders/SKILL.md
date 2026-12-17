---
name: reminders
description: Read, search, and manage Apple Reminders, lists, and sections via cobble reminders.
---

# Reminders

Run `cobble reminders <verb> --help` for all flags.

## Catch up & find

```bash
cobble reminders list --overdue
cobble reminders list --window today --created-today
cobble reminders list --window 7d
cobble reminders list --from 2030-05-01 --to 2030-05-15
cobble reminders list --query "invoice" --state all
cobble reminders list --list Errands --section Morning --flagged
cobble reminders list --tag finance --state completed
cobble reminders list --parent 1A2B3C4D
cobble reminders get 1A2B3C4D
cobble reminders tags
cobble reminders sharees --list Crew
cobble reminders deleted
```

## Create, update, move, & delete

```bash
cobble reminders create --title "Review proofs" --list Studio --due "2030-05-18 15:00" --early-reminder 1d --url https://example.org/proofs --tag print
cobble reminders update 1A2B3C4D --due tomorrow --add-tag urgent --clear early-reminder
cobble reminders update 1A2B3C4D 5E6F7A8B --flagged --priority high
cobble reminders update 1A2B3C4D 5E6F7A8B --completed true
cobble reminders move 1A2B3C4D --list Studio --section Dispatch
cobble reminders reorder 1A2B3C4D --first
cobble reminders delete 1A2B3C4D 5E6F7A8B
```

## Sidebar

```bash
cobble reminders sidebar
cobble reminders sidebar --kind lists
```

## Notes

- **Windows & paging:** `--window` takes `today`, `tomorrow`, `now`, `<N>d`, or `<N>h`; use one of `--window`, `--overdue`, or `--from`/`--to` per call (`--created-today` pairs with `--window today` only; `--window now` returns overdue plus timed due before the next hour). `list` returns open items by default (25/page, up to 500) — follow `nextCursor` via `--cursor` until absent.
- **IDs & config:** IDs accept full UUIDs, `x-apple-reminderkit://` URIs, or unique 8+ hex prefixes. `~/.config/cobble/config.json` `reminders` settings (`defaultList`, `lists`, `excludeLists`) apply unless `--all-lists` overrides the allowlist.
- **Batching & repeating reminders:** `update` accepts multiple IDs for shared changes (`--title`, `--notes`, `--subtask`, `--image` are single-ID; `--completed true|false` runs alone). Completing a repeating Reminder advances the same ID to its next occurrence (`recurringAdvanced: true`) — it succeeded, so leave it open.
- **Restoring & moves:** `move` keeps UUIDs in place; passing a UUID from `cobble reminders deleted` to `move --list` restores it.
- **Uncertain writes:** on `status: "uncertain"`, run its `nextCommand` before retrying.

## References

- Date/clear syntax, repeat rules, alarms, location triggers, When Messaging, assignment, links, images, Subtasks, and ordering: [references/writing-reminders.md](references/writing-reminders.md)
- Managing Reminder Lists, Sections, List Groups, Smart Lists, and Templates: [references/sidebar.md](references/sidebar.md)
- Semantic search across Reminders and other Apple apps: the search skill (`cobble search "invoice"`).
