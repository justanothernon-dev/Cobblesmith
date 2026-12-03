---
name: reminders
description: >-
  Reads, searches, and exports Apple Reminders, Reminder Lists, List Groups,
  Sections, Smart Lists, and Templates, and previews, creates, updates,
  completes, reorders, moves, restores, or deletes them with cobble reminders.
  Not for Apple Calendar Events, Apple Notes, Messages, or editing Contacts cards.
---

# Reminders

Use `cobble reminders <verb> --help` for flags; this file holds what the help leaves out. Every JSON command emits `{meta, results}` on success and `{"error": {...}}` on fatal errors (`export --format csv` writes CSV directly).

## Permissions and read fidelity

- Full Disk Access on the `Cobblesmith.app` **Permission Host** (or the calling app with `--direct`) powers `<5 ms` read-only SQLite queries across active stores (`meta.fidelity: "sqlite_full"`), emitting canonical 36-character uppercase UUIDs.
- Without Full Disk Access, when Reminders Full Access is granted, compatible reads (`today`, `tomorrow`, `week`, `upcoming`, `overdue`, `now`, `due`, `list`, `get`, `search`, `lists`, `export`) fall back explicitly to `EventKit` (`meta.partial: true`, `meta.fidelity: "eventkit_limited"`, `meta.warnings`), `deleted` reads via `ReminderKit`, and SQLite-only container reads (`groups`, `sections`, `tags`, `smart-lists`, `templates`, `sharees`) exit `4`.
- All write commands and `deleted` require Reminders Full Access. Use `cobble doctor` to check access and runtime selector health passively without prompting, and `cobble authorize` in an interactive terminal to request access.

## Windows, inline context, and scoping

- **Date windows:** `today`, `tomorrow`, `week` (seven local days starting today), `upcoming <days>`, and `due --from <bound> --to <bound>` distinguish all-day dates from timed timestamps. `overdue` includes open **Reminders** due before today plus timed **Reminders** earlier today whose due time has passed (`--before-today` restricts to prior days). `now` returns `overdue` plus timed **Reminders** due before the top of the next hour, excluding all-day items due today.
- **Pagination and defaults:** List, window, and `search` views return open items at 25 per page (`--limit`, `--cursor` with `meta.nextCursor`, `--all`, `--completed`). `export` emits the complete matching set.
- **Inline `notes` and `Subtasks`:** List and window views include `notes` inline up to 500 characters (`notesTruncated: true` when longer; full text on `get <id>` and `--full-notes`, or omit with `--no-notes`) and include open `subtasks` inline on returned parents (`--no-subtasks` collapses to `openSubtaskCount`). In window views, an open **Subtask** whose own due date falls in the window also surfaces directly with `parentId` and `parentTitle` when its parent lies outside that window.
- **Optional config (`~/.config/cobble/config.json`):** `"reminders"` accepts `defaultList` (title string or `{"title": "Projects", "account": "iCloud"}`), `lists` allowlist, and `excludeLists` blocklist. Pass `--all-lists` on reads to include lists outside `reminders.lists` (`excludeLists` stays enforced across all reads and writes); malformed configuration exits `2` (`invalid_config`).

## Dates, links, structure, and safe writes

- **Structured dates only:** `--due` and `--start` accept `YYYY-MM-DD`, `today`, `tomorrow`, and `+Nd`/`+Nw` (all-day Gregorian dates with zero midnight alarm), plus ISO-8601 with offset, `YYYY-MM-DD HH:mm` / `YYYY-MM-DDTHH:mm`, `today HH:mm`, `tomorrow HH:mm`, and `+Nm`/`+Nh` (timed); `--alarm` accepts `-Nm|-Nh|-Nd` offsets, timed timestamps, or date-only values (at `09:00` local). Vague prose (`"next Friday"`) exits `2`. `--repeat` (including ordinal rules like `monthly last-fri` and `weekly x2 tue,thu`) and `--early-reminder` (`15m`, `1h`, `1d`, `1w`, `1mo`) require a due date.
- **Short notes and native link cards:** Keep `--notes` concise and actionable. Pass web URLs (`https://...`) and safe app links (`obsidian://`, `applenotes://`, `message://`) via `--url` (`--set-url`, `--clear-urls`) so Apple Reminders renders native rich link cards without cluttering `notes`.
- **Targets and structure:** Pass a canonical UUID, `x-apple-reminderkit://` URI, or unambiguous `>=8`-character hex prefix, or `--title "<exact title>"` on single-item writes (`complete`, `uncomplete`, and `delete` also accept multiple `<id>...` targets). Manage **Sections** with `--section`, `--no-section`, and `section-*` verbs; nest one level of **Subtasks** with `--parent-id` or `--subtask` (plain title or JSON object; `--top-level` promotes; deeper nesting exits `2`); reorder manually with `reorder` (`--first`, `--last`, `--before`, `--after`).
- **Recurring completion:** A verified `complete` can leave the same UUID open at its next due or start date. The receipt shows the new schedule. Completing it again acts on the next occurrence.
- **Moves and copy boundaries:** Cross-account moves exit `2` (`cross_account_move_unsupported`). Unshared top-level moves preserve UUID in place; moving a **Reminder** with **Subtasks** between unshared lists in the same account runs verified clone-and-delete (`moveMethod: "clone_delete"`, returning `previousId`, new `id`, and `subtaskIdMap`). Shared lists or active assignees require `--allow-copy`.
- **Previews, delete guards, and Uncertain Writes:** Use `--dry-run` to verify resolved containers, local weekdays, and `changes` with zero writes. Task `delete` and `section-delete` need no `--force`; non-empty `list-delete` and `group-delete --delete-lists` require `--force`. Custom `smart-list` writes accept single-list, tag, date/today/range, time, priority, flag, location, and vehicle rules (`all`/`any`), preserving existing `filterData` untouched on non-filter updates and pins.
- **Recovering an Uncertain Write (`exit 5`, `retrySafe: false`):** `create` and `update` commit public `EventKit` fields in Phase 1 and private `ReminderKit` fields in Phase 2 with immediate in-process readback. If Phase 2 fails after Phase 1 commits (or source cleanup fails after verified `clone_delete`), the receipt reports `status: "uncertain"`, `retrySafe: false`, `committedFields`, `failedFields`, `nextCommand`, and the live `id` when proven. For an uncertain create or update with a proven ID, inspect via `get <id>` and apply missing fields with `cobble reminders update <id>`. If only clone source cleanup is uncertain, read the destination (`id`) and source (`previousId`) again. Delete the source only if it still exists and the destination preserves its complete current contents, including every open and completed Subtask. Matching titles, an open-subtask list, or a partial read cannot establish this. If either read is inconclusive or the complete trees cannot be compared, leave the source in place and report the uncertainty. A confirmed absent source needs no cleanup. If a create returns no ID, follow `cobble reminders lists` and inspect the destination before another write. Repeating `create` can duplicate the **Reminder**.

| Error | Exit | Recovery |
| --- | --- | --- |
| `invalid_date`, `invalid_url`, `invalid_location`, `invalid_config` | `2` | Fix the date/URL/street-address syntax or `~/.config/cobble/config.json`. |
| `cross_account_move_unsupported` | `2` | Choose a destination **Reminder List** in the same account. |
| `reminder_not_found`, `list_not_found`, `section_not_found` | `3` | Refresh container or **Reminder** UUIDs from `lists`, `sections`, or `list`. |
| `reminders_permission_required`, `full_disk_access_required` | `4` | Run `cobble authorize` in an interactive terminal or grant Full Disk Access to `Cobblesmith.app`. |
| `capability_unavailable` | `5` | Check `cobble doctor` runtime probes; omit unsupported OS-specific flags such as `--urgent` on older macOS builds. |
| `Uncertain Write` (`status: "uncertain"`, `retrySafe: false`) | `5` | Use the recovery instructions above for the receipt’s action. Clone cleanup requires confirming both the current destination copy and the source before deletion. Without a proven ID, inspect the lists. |
| `ambiguous_target` | `10` | Pass the exact UUID or `--list` / `--account` to disambiguate `candidates`. |
