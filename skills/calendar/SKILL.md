---
name: calendar
description: Read, search, and manage Apple Calendar events via cobble calendar.
---

# Calendar

Run `cobble calendar <verb> --help` for all flags. Dates accept `YYYY-MM-DD`, ISO-8601, `today`, `tomorrow`, `now`, or offsets (`+7d`, `-2h`, `+30m`).

## Read events

```sh
cobble calendar list                                       # today; pass --all or follow nextCursor (--cursor)
cobble calendar list --from tomorrow --to +7d              # explicit date range
cobble calendar list --from now --to +3h                   # exact time offsets
cobble calendar list --query "design review"               # ±6 months default when unbounded
cobble calendar get <id>                                   # full event (notes, URL, attendees, alarms, recurrence); omitted availability = busy
cobble calendar calendars                                  # list Calendars and Calendar Sources
```

## Create, update, & delete

```sh
cobble calendar create --calendar Projects --title "Review" --start 2030-01-14T10:00:00-05:00 --end 2030-01-14T11:00:00-05:00 --alarm 15m  # omits --calendar -> defaultCalendar; --repeat daily|weekly|monthly|yearly
cobble calendar create --title "Offsite" --all-day --start 2030-01-14 --end 2030-01-15                                                    # all-day --end is inclusive
cobble calendar update <id> --start 2030-01-14T13:00:00-05:00 --end 2030-01-14T14:00:00-05:00                                             # keeps omitted fields; --alarm replaces all; --calendar moves within same source
cobble calendar update <id> --clear alarms --clear location                                                                               # clear specific fields
cobble calendar delete <id> --span future                                                                                                 # Occurrence ID targets one date; --span future edits/deletes later ones
```

## Notes

- Check `warnings` / `calendarsSkipped` before calling a window free; on `calendar_write_unverified`, inspect the Calendar before retrying. Invitations and attendee edits belong in Google Calendar.
- Narrowing by Calendar or Calendar Source, or configuring defaults: [references/calendar-selection.md](references/calendar-selection.md)
- Cross-app semantic search: the search skill (`cobble search "design review"`).
