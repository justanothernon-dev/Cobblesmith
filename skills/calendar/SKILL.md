---
name: calendar
description: >-
  Reads a Mac agenda, finds or inspects Apple Calendar Events, and creates,
  updates, moves, or deletes them with cobble calendar. Use when the user asks
  if they are free, checks their schedule, or wants to add, reschedule, move, or
  cancel an Event. Not for Apple Reminders or Google Calendar invitations or
  attendee edits.
---

# Calendar

Run `cobble calendar <verb> --help` for all flags. Each command prints one JSON document with a `results` array (plus line-1 `nextCursor`, `warnings`, or `calendarsSkipped` when applicable), or `{"error": {...}}` on failure.

## Read Events

```sh
cobble calendar list
cobble calendar list --from tomorrow --to +7d
cobble calendar list --from now --to +3h
cobble calendar list --query "design review"
cobble calendar get <id>
cobble calendar calendars
```

- `list` reads today. `--from` and `--to` take `YYYY-MM-DD`, an ISO-8601 timestamp with a zone, `today`, `tomorrow`, `now`, or an offset such as `+7d`, `-2h`, or `+30m`. A day includes all of that local day. `--from` alone reads that day.
- `--query` matches title, location, notes, and organizer or attendee names and emails, over six months either side of now unless you bound it. A window covers at most four years.
- Pages hold 25 **Events**. While line 1 has `nextCursor`, repeat the command with `--cursor <nextCursor>`, or pass `--all`.
- Check line 1 for `warnings` before calling a period free: they name **Calendars** that could not be read. `calendarsSkipped` lists those left out and why.
- `list` items are compact. `get` adds notes, URL, attendees, organizer, alarms, and recurrence when present. An absent `availability` means busy.
- Copy each returned `id` verbatim. An **Occurrence** ID targets that one date in a recurring series.

For meaning search across Events and other Apple data, use the search skill (`cobble search "design review"`).

To narrow by **Calendar** or **Calendar Source**, or to change which Calendars a plain `list` reads, see [references/calendar-selection.md](references/calendar-selection.md).

## Write Events

Writes save immediately, so confirm the target, dates, and span first with `get`. Confirm with the user before deleting with `--span future` or deleting Events with attendees (other people rely on them); an exact request already supplies that approval. Check the returned Write Receipt.

```sh
cobble calendar create --calendar Projects --title "Review" --start 2030-01-14T10:00:00-05:00 --end 2030-01-14T11:00:00-05:00 --alarm 15m
cobble calendar create --title "Offsite" --all-day --start 2030-01-14 --end 2030-01-15
cobble calendar update <id> --start 2030-01-14T13:00:00-05:00 --end 2030-01-14T14:00:00-05:00
cobble calendar update <id> --clear alarms --clear location
cobble calendar delete <id> --span future
```

- `create` needs `--calendar` unless `calendar.defaultCalendar` is configured. An all-day `--end` is the last day included; output reports `end` as the midnight after it.
- A series takes `--repeat daily|weekly|monthly|yearly` on `create`, with `--repeat-until <date>` or `--repeat-count <n>`.
- `update` keeps what you omit. Passing `--alarm` replaces all alarms. `--clear` empties `alarms`, `location`, `notes`, or `url`.
- `update` and `delete` change one Occurrence. `--span future` also changes later ones.
- A move with `--calendar` stays within the same Calendar Source.
- Attendees and invitations are changed in Google Calendar.

## Recover

`calendar_write_unverified` (exit `5`) means the write may have persisted: inspect the Calendar before retrying. For `calendars_permission_required`, run `cobble doctor`, then `cobble authorize` in an interactive terminal. Other errors name their fix.
