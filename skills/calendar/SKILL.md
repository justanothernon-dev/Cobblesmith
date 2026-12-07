---
name: calendar
description: >-
  Read a Mac agenda, find or inspect Apple Calendar Events, and preview, create,
  update, move, or delete them with cobble calendar.
  Not for Apple Reminders, Google Calendar invitations or attendee edits,
  Apple Notes, Messages, or editing Contacts cards.
---

# Calendar

Use `cobble calendar <verb> --help` for flags. Calendar reads and writes require Calendars Full Access for the `Cobblesmith.app` **Permission Host**. With `--direct`, the calling app needs the grant. Use `cobble doctor` to check access without prompting and `cobble authorize` in an interactive terminal to request it.

## Read Events

- `calendars` lists each **Calendar**, its **Calendar Source**, and whether it is writable. `events --from <date-or-time> --to <date-or-time>` takes inclusive local dates (`YYYY-MM-DD`) or ISO-8601 timestamps with offsets or `Z`.
- `today`, `tomorrow`, `week`, `next <N>`, and `past <N>` use local day boundaries. `week` covers seven days starting today, `next` includes today, and `past` ends before today. `search <query>` matches title, location, notes, and organizer or attendee names and email addresses. Its default window is six months either side of now. Override with `--from` or `--to` up to a four-year window. Line 1 carries `window` with the resolved bounds.
- List and search output defaults to `--view summary` (`id`, `title`, `start`, `end`, `calendar`, `source`, plus `location`, `allDay`, `isRecurring`, and `attendeeCount` when set). Pass `--view full` to add `calendarId`, `availability`, `url`, and `notes`. `get <id>` defaults to `--view full` and returns full **Event** details, including attendees, organizer, alarms, recurrence, and notes. Attendee **Contact Resolution** adds card names when Contacts access is granted. Attendee details remain readable without that grant.
- Copy the returned `id` verbatim for `get`, `update`, or `delete`. A recurring or detached **Occurrence** has an opaque composite ID that identifies its original scheduled start and can carry its moved start. Use that ID to target the intended date.
- Lists default to 25 Events per page. Continue with `--cursor` using the line-1 `nextCursor` and the same filters and window, or use `--all` for all remaining Events. `--all-calendars` controls Calendar selection. For cross-domain meaning search spanning Events, Emails, Conversations, and Reminders, use `skills/search` (`cobble search`).

## Check Calendar coverage

Optional `~/.config/cobble/config.json` settings:

```json
{
  "calendar": {
    "calendars": [{"title": "Projects", "source": "iCloud", "days": ["mon", "wed"]}],
    "defaultCalendar": {"title": "Projects", "source": "iCloud"}
  }
}
```

Each read rule has a `title`, optional `source`, and optional `days` using `mon` through `sun`. A weekday rule selects the entire Calendar if any allowed weekday intersects the window. Repeat `--calendar <title>` to override these rules, using `--source <name>` to qualify the titles, or use `--all-calendars` on its own for the entire inventory. Without explicit filters or configured read rules, all Calendars are queried. `defaultCalendar` can also be a title string.

Clean reads emit no coverage keys. `calendarsSkipped` lists Calendars a weekday rule left out. When some selected Calendars fail to resolve or read, the usable results still exit `0`, and line 1 carries `warnings`, `calendarsSkipped` (with the failure reason), and `calendarsRead`. `--view full` always adds `calendarsRead`. If none were read and a failure occurred, the command returns a fatal `{error}` instead. Check line 1 for `warnings` before treating an empty period as free, and qualify or fix the affected selections.

## Preview and write

- `create` requires `--title`, `--start`, `--end`, and a writable destination selected by `--calendar` (with optional `--source`) or `calendar.defaultCalendar`. For timed Events, use ISO-8601 timestamps with a zone and an end after the start. With `--all-day`, use local dates and an inclusive end date.
- On `create`, `--repeat daily|weekly|monthly|yearly` accepts either an inclusive local `--repeat-until` date or a positive `--repeat-count`. Repeat `--alarm` for relative offsets before the start, such as `15m`. On `update`, passing alarms replaces the set. Use `--clear-alarms` by itself to remove them.
- `update <id>` keeps the existing Calendar unless a destination is requested. Moves must stay within the same Calendar Source and both Calendars must be writable. To change between all-day and timed, pass `--all-day` or `--no-all-day` with bounds in the corresponding format. `update` and `delete <id>` default to `--span this`. Use `--span future` only when the change should affect the selected Occurrence and future Occurrences.
- Run `create`, `update`, or `delete` with `--dry-run` and review the resolved Calendar and Calendar Source, local start and end times and weekdays, any field `changes`, and any `existingAttendees`. Confirm the target, dates, and span before saving. The preview makes zero Calendar writes. Committed commands read back the Event or verify removal (`deleted: true`).

| Error | Exit | Recovery |
| --- | --- | --- |
| `calendar_required` | `2` | Give `--calendar` or set `calendar.defaultCalendar`. |
| `calendar_not_found`, `event_not_found` | `3` | Refresh the inventory or re-read the Event ID. |
| `ambiguous_target` | `10` | Use `--source` to select the intended Calendar from the candidates, or re-read the Occurrence ID. |
| `cross_source_move_unsupported` | `2` | Select a Calendar in the same source. Recreating an Event changes its ID and cannot preserve attendees. |
| `unsupported_public_eventkit` | `2` | Use Google Calendar for attendee changes or invitations. `--attendee` is rejected even in a preview. |
| `calendar_read_only`, `calendars_permission_required` | `4` | Check Calendar writability or grant Calendars Full Access. |
| `calendar_write_unverified` | `5` | Inspect the Calendar before retrying. The write may have persisted. |
