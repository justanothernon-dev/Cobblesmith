---
name: calendar
description: Read, search, and manage Apple Calendar events via cobble calendar.
---

# Calendar

Run `cobble calendar <verb> --help` for all flags.

## Read events

```sh
cobble calendar list
cobble calendar list --from tomorrow --to +7d
cobble calendar list --from now --to +3h
cobble calendar list --query "design review"
cobble calendar get <id>
cobble calendar calendars
```

## Create, update, & delete

```sh
cobble calendar create --calendar Projects --title "Review" --start 2030-01-14T10:00:00-05:00 --end 2030-01-14T11:00:00-05:00 --alarm 15m
cobble calendar create --title "Offsite" --all-day --start 2030-01-14 --end 2030-01-15
cobble calendar update <id> --start 2030-01-14T13:00:00-05:00 --end 2030-01-14T14:00:00-05:00
cobble calendar update <id> --clear alarms --clear location
cobble calendar delete <id> --span future
```

## Notes

- **Dates & paging:** `list` defaults to today (`YYYY-MM-DD`, ISO-8601, `today`, `tomorrow`, `now`, or `+7d`/`-2h`/`+30m`; `--query` defaults to ±6 months). Pass `--all` or follow `nextCursor` via `--cursor`. Check `warnings` / `calendarsSkipped` before calling a window free.
- **Fields & IDs:** `get` adds notes, URL, attendees, organizer, alarms, and recurrence; an absent `availability` means busy. Copy each `id` verbatim (an Occurrence ID targets that single date in a series; add `--span future` to edit/delete later ones too).
- **Creates & updates:** `create` uses `calendar.defaultCalendar` when `--calendar` is omitted; an all-day `--end` is inclusive (output reports the following midnight); recurring events take `--repeat daily|weekly|monthly|yearly` plus `--repeat-until` or `--repeat-count`. `update` keeps omitted fields (passing `--alarm` replaces all alarms), and moves with `--calendar` stay within the same Calendar Source. Invitations and attendee edits belong in Google Calendar.
- **Uncertain writes:** on `calendar_write_unverified`, inspect the Calendar before retrying.

## References

- Narrowing by Calendar or Calendar Source, or configuring default calendars: [references/calendar-selection.md](references/calendar-selection.md)
- Semantic search across Calendar and other Apple apps: the search skill (`cobble search "design review"`).
