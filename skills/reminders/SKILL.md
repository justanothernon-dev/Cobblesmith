---
name: reminders
description: >-
  Reads, searches, and exports Apple Reminders, Reminder Lists, List Groups,
  Sections, Smart Lists, and Templates, and creates, updates,
  completes, reorders, moves, restores, or deletes them with cobble reminders.
  Not for Apple Calendar Events, Apple Notes, Messages, or editing Contacts cards.
---

# Reminders

Use `cobble reminders <verb> --help` for flags; this file holds what the help leaves out. Every JSON command emits one valid JSON document on `stdout` (one minified item per line under `"results":[...]`, with non-default line-1 keys such as `nextCursor`, `warnings`, `fidelity`, `storesSkipped`, or `window` before `"results"`) and `{"error": {...}}` on fatal errors (`export --format csv` writes CSV directly). Missing boolean keys mean `false` and missing array keys mean `[]`.

## Permissions

- Reads need Full Disk Access on the `Cobblesmith.app` **Permission Host** (or the calling app with `--direct`). They query the active SQLite stores read-only and emit canonical 36-character uppercase UUIDs. Without it they exit `4` (`full_disk_access_required`).
- `deleted` is the one read that goes through `ReminderKit` (line-1 `fidelity: "reminderkit_deleted"`); it needs Reminders Full Access instead.
- Writes need Reminders Full Access only. Use `cobble doctor` to check access and runtime selector health passively without prompting, and `cobble authorize` in an interactive terminal to request access.

## Windows, views, inline context, and scoping

- **Date windows:** `today`, `tomorrow`, `week` (seven local days starting today), `upcoming <days>`, and `due --from <bound> --to <bound>` distinguish all-day dates from timed timestamps. `overdue` includes open **Reminders** due before today plus timed **Reminders** earlier today whose due time has passed (`--before-today` restricts to prior days). `now` returns `overdue` plus timed **Reminders** due before the top of the next hour, excluding all-day items due today.
- **Pagination and defaults:** List, window, and `search` views return open items at 25 per page (`--limit`, `--cursor` with line-1 `nextCursor`, `--all`, `--completed`). `export` emits the complete matching set. For cross-domain meaning search spanning Reminders, Events, Conversations, and Voice Memos, use `skills/search` (`cobble search`).
- **Views (`--view summary|full`), `notes`, and `Subtasks`:** List, window, `search`, `smart-lists`, and `templates` default to `--view summary`; `get <id>` and `export` default to `--view full`. In `summary` view, `notes` are truncated at 500 characters (`notesTruncated: true` when clipped; omit with `--no-notes`), `openSubtaskCount` reports open **Subtasks** when `> 0`, and heavy detail fields (`subtasks`, `attachments`, `alarms`, `earlyReminders`, `recurrence`, `richLinks`, `url`, `messagingHandles`, `assignment`, `deepLink`, `startDate`, `completionDate`, smart-list `filterEncoding`, template `sections`/`itemTitles`) are omitted. Pass `--view full` (or call `get <id>`) for untruncated `notes` and full detail (`--no-subtasks` omits inline `subtasks` in `full` view). In window views, an open **Subtask** whose own due date falls in the window also surfaces directly with `parentId` and `parentTitle` when its parent lies outside that window.
- **Optional config (`~/.config/cobble/config.json`):** `"reminders"` accepts `defaultList` (title string or `{"title": "Projects", "account": "iCloud"}`), `lists` allowlist, and `excludeLists` blocklist. Pass `--all-lists` on reads to include lists outside `reminders.lists` (`excludeLists` stays enforced across all reads and writes); malformed configuration exits `2` (`invalid_config`).

## Dates, links, structure, and safe writes

- **Structured dates only:** `--due` and `--start` accept `YYYY-MM-DD`, `today`, `tomorrow`, and `+Nd`/`+Nw` (all-day Gregorian dates with zero midnight alarm), plus ISO-8601 with offset, `YYYY-MM-DD HH:mm` / `YYYY-MM-DDTHH:mm`, `today HH:mm`, `tomorrow HH:mm`, and `+Nm`/`+Nh` (timed); `--alarm` accepts `-Nm|-Nh|-Nd` offsets, timed timestamps, or date-only values (at `09:00` local). Vague prose (`"next Friday"`) exits `2`. `--repeat` (including rules like `weekly x2 tue,thu`) and `--early-reminder` (`15m`, `1h`, `1d`, `1w`, `1mo`) require a due date.
- **Ordinal weekdays.** Use `--repeat "monthly -1FR"` for the last Friday or `--repeat "monthly 2MO"` for the second Monday. Existing spellings such as `monthly -1:fri` and `monthly last-fri` still work. Full JSON uses RFC 5545 weekday tokens in `recurrence.daysOfWeek`, such as `"-1FR"` and `"2MO"`. A rule for the last workday uses `["MO","TU","WE","TH","FR"]` with `"setPositions":[-1]`.
- **Short notes and native link cards:** Keep `--notes` concise and actionable. Pass web URLs (`http://` or `https://`, including localhost and intranet hosts) and app links such as `obsidian://`, `applenotes://`, or `message://` via `--url` (`--set-url`, `--clear-urls`) so Apple Reminders renders native rich link cards without cluttering `notes`. Other schemes, including `javascript:` and `file:`, exit `2` (`invalid_url`).
- **Targets and structure:** Pass a canonical UUID, `x-apple-reminderkit://` URI, or unambiguous `>=8`-character hex prefix, or `--title "<exact title>"` on single-item writes (`complete`, `uncomplete`, and `delete` also accept multiple `<id>...` targets). Manage **Sections** with `--section`, `--no-section`, and `section-*` verbs; nest one level of **Subtasks** with `--parent-id` or `--subtask` (plain title or JSON object; `--top-level` promotes; deeper nesting exits `2`); reorder manually with `reorder` (`--first`, `--last`, `--before`, `--after`).
- **Recurring completion:** A verified `complete` can leave the same UUID open at its next due or start date. The receipt shows the new schedule. Completing it again acts on the next occurrence.
- **Moves:** `move` changes the list in place in one save: the **Reminder** and its open and completed **Subtasks** keep their UUIDs, and moving a **Subtask** on its own promotes it to top level. Cross-account moves exit `2` (`cross_account_move_unsupported`), and accounts that cannot move across shared lists exit `2` (`shared_list_move_unsupported`).
- **Writes apply immediately:** There is no preview, so resolve targets with a read first. Task `delete` and `section-delete` need no `--force`; `list-delete` requires `--force` when the list is not empty, and `group-delete --delete-lists` always requires it. Custom `smart-list` writes accept single-list, tag, date/today/range, time, priority, flag, location, and vehicle rules (`all`/`any`), preserving existing `filterData` untouched on non-filter updates and pins.
- **Batch partial failures and Uncertain Writes (`exit 5`):** Multi-ID `complete`, `uncomplete`, and `delete` commands exit `5` with per-item **Write Receipts** in `results` whenever at least one item fails or ends as an **Uncertain Write** (distinguished from fatal exit-`5` errors by root `"results"` vs. `"error"`). Each write is one `ReminderKit` save followed by a fresh readback. If the save is accepted but the readback fails, the receipt reports `status: "uncertain"`, `retrySafe: false`, `failedFields`, usually a `nextCommand`, and the `id` when known. Inspect with `get <id>` before changing anything else. If a create returns no ID, follow `cobble reminders lists` and inspect the destination before another write. Repeating `create` can duplicate the **Reminder**.

| Error | Exit | Recovery |
| --- | --- | --- |
| `invalid_date`, `invalid_url`, `invalid_location`, `invalid_config` | `2` | Fix the date/URL/street-address syntax or `~/.config/cobble/config.json`. |
| `cross_account_move_unsupported`, `shared_list_move_unsupported` | `2` | Choose a destination **Reminder List** in the same account that accepts the move. |
| `reminder_not_found`, `list_not_found`, `section_not_found`, `group_not_found`, `account_not_found`, `not_found` | `3` | Refresh names and UUIDs from `list`, `lists`, `sections`, `groups`, `smart-lists`, or `templates`. |
| `reminders_permission_required`, `full_disk_access_required` | `4` | Run `cobble authorize` in an interactive terminal (writes, `deleted`) or grant Full Disk Access to `Cobblesmith.app` (other reads). |
| `list_not_empty`, `force_required` | `4` | Confirm the deletion is intended, then pass `--force`. |
| `capability_unavailable` | `5` | Check `cobble doctor` runtime probes; omit unsupported OS-specific flags such as `--urgent` on older macOS builds. |
| `Uncertain Write` (`status: "uncertain"`, `retrySafe: false`) | `5` | Inspect with `get <id>`, or the lists when there is no ID, before another write. |
| `ambiguous_target` | `10` | Pass the exact UUID or `--list` / `--account` to disambiguate `candidates`. |
