---
name: reminders
description: >-
  Finds, reads, creates, changes, completes, moves, reorders, deletes, and restores Apple Reminders, and
  manages Reminder Lists, Sections, List Groups, Smart Lists, and Templates with cobble reminders.
  Not for Apple Calendar Events, Apple Notes, Messages, or editing Contacts cards.
---

# Reminders

`cobble reminders` reads with `list`, `get`, `tags`, `deleted`, and `sharees`; changes **Reminders** with `create`, `update`, `move`, `reorder`, and `delete`; and reads or changes the containers (**Reminder Lists** with their **Sections**, **List Groups**, **Smart Lists**, and Templates) under `sidebar`. `cobble reminders <command> --help` lists every flag.

Each command prints one JSON document: `{"results":[...]}` with one item per line and line-1 keys such as `nextCursor`, `warnings`, or `window` when they apply, or `{"error":{...}}` on a fatal error. A missing boolean key means `false`; a missing array key means `[]`.

## Permissions

Reads need Full Disk Access on `Cobblesmith.app` (exit `4`, `full_disk_access_required`). `deleted` and every write need Reminders Full Access instead (`reminders_permission_required`). `cobble doctor` checks both without prompting; `cobble authorize` in an interactive terminal asks for them.

## Catch up on the day

```bash
cobble reminders list --overdue
cobble reminders list --window today --created-today
```

- The first call returns open **Reminders** whose due date or due time has passed, including timed ones earlier today.
- The second returns open **Reminders** due today, those whose start date has arrived (and are not overdue), those whose `"before"` **Early Reminder** has fired, and undated ones created today, sorted by the date that brought each in (due, then start, then **Early Reminder**, then creation).
- `--created-today` works only with `--window today` (exit `2` otherwise). `--overdue` and `--window now` match due dates only.

## Find Reminders

```bash
cobble reminders list --window 7d
cobble reminders list --window 3h
cobble reminders list --window now
cobble reminders list --from 2026-12-01 --to 2026-12-15
cobble reminders list --query "invoice" --state all
cobble reminders list --list Errands --section Morning --flagged
cobble reminders list --tag finance --state completed
cobble reminders list --parent 1A2B3C4D
cobble reminders get 1A2B3C4D
```

- `--window` takes `today`, `tomorrow`, `now`, `<N>d` (N local days starting today), or `<N>h` (N hours starting now). `now` returns overdue **Reminders** plus timed ones due before the top of the next hour, leaving out all-day ones due today. Use one of `--window`, `--overdue`, or `--from`/`--to` per call.
- `list` returns open **Reminders** unless `--state completed` or `--state all`, 25 per page (`--limit` up to 500). Pass line-1 `nextCursor` back as `--cursor` until it is gone before claiming a complete answer.
- A `list` item clips `notes` at 500 characters (`notesTruncated: true`), carries its open **Subtasks** under `subtasks`, and shows `startDate` and `earlyReminders` when set; `creationDate` appears only with `--created-today`. An open **Subtask** whose parent also matches stays inside that parent; otherwise it is its own row with `parentId` and `parentTitle`.
- `get ID` returns the whole **Reminder**: full notes, every **Subtask** (completed ones carry `completed: true`), alarms, recurrence, rich links, assignment, `creationDate`, and attachments, whose `path` appears only after the file is verified on disk.
- An ID is a canonical UUID, an `x-apple-reminderkit://` URI, or a unique hex prefix of at least 8 characters. `--list` and `--section` take a title or UUID; add `--account` when two lists share a title.
- `~/.config/cobble/config.json` may hold `"reminders"`: `defaultList`, a `lists` allowlist, and `excludeLists`. `--all-lists` reads beyond the allowlist; `excludeLists` holds on every read and write.
- `tags` counts open and total **Reminders** per tag. `sharees --list Crew` lists the people a shared **Reminder List** can be assigned to. For meaning search across Reminders, Events, Conversations, and Voice Memos, use `skills/search` (`cobble search "<query>"`).

## Create and change Reminders

```bash
cobble reminders create --title "Review proofs" --list Studio --due "2026-12-18 15:00" --early-reminder 1d --url https://example.org/proofs --tag print
cobble reminders update 1A2B3C4D --due tomorrow --add-tag urgent --clear early-reminder
cobble reminders update 1A2B3C4D 5E6F7A8B --flagged --priority high
cobble reminders update 1A2B3C4D 5E6F7A8B --completed true
cobble reminders move 1A2B3C4D --list Studio --section Dispatch
cobble reminders reorder 1A2B3C4D --first
cobble reminders delete 1A2B3C4D 5E6F7A8B
```

- Writes apply at once with no preview, so find the IDs with a read first.
- `update` takes several IDs for changes that suit a batch. `--title`, `--notes`, `--subtask`, and `--image` take one ID (exit `2` otherwise). `--completed true` completes and `--completed false` reopens; it runs on its own, without other flags.
- `--clear FIELD` (repeatable) removes `notes`, `due`, `start`, `alarms`, `early-reminder`, `repeat`, `location`, `section`, `parent`, `urls`, `tags`, `assignee`, or `messaging-contact`. `--clear alarms` removes time alarms and keeps a location trigger, which only `--clear location` removes. `--clear tags` with `--add-tag`, or `--clear urls` with `--url`, replaces the whole set.
- Completing a repeating **Reminder** moves the same ID to its next occurrence and leaves it open. Its receipt says `recurringAdvanced: true` with `previousDueDate` and `nextDueDate`; that is a successful check-off, so do not complete it again.
- `move` changes the **Reminder List** in place: the **Reminder** and its **Subtasks** keep their UUIDs, and a **Subtask** moved alone becomes top-level. A full UUID from `cobble reminders deleted` restores that **Reminder** into `--list` instead.
- `--due` and `--start` take `YYYY-MM-DD`, `today`, `tomorrow`, `+Nd`, or `+Nw` for all-day dates, and ISO 8601 with an offset, `YYYY-MM-DD HH:mm`, `today HH:mm`, `+Nm`, or `+Nh` for timed ones; prose such as "next Friday" exits `2`. Repeat rules, alarms, location triggers, When Messaging, assignment, links, images, **Subtasks**, and placement are in [references/writing-reminders.md](references/writing-reminders.md).

## Sidebar

```bash
cobble reminders sidebar
cobble reminders sidebar --kind lists
```

Each row is one key naming its kind: `{"list":{...}}` (with its ordered `sections`), `{"group":{...}}`, `{"smartList":{...}}`, or `{"template":{...}}`. To create, change, or delete any of them, open [references/sidebar.md](references/sidebar.md).

## Receipts and failures

- Every write returns one Write Receipt per target with `status` (`verified`, `failed`, or `uncertain`), the `changes` made, and the saved `reminder`.
- Exit `5` with a root `"results"` key means at least one target failed or is uncertain and the others may have succeeded; a root `"error"` key means the command stopped before any per-target result.
- An **Uncertain Write** (`status: "uncertain"`, `retrySafe: false`) saved but could not be read back. Follow its `nextCommand` (`get <id>`, or `sidebar --kind lists` when no ID came back) before any other write: repeating `create` can duplicate the **Reminder**.

| Error | Exit | Recovery |
| --- | --- | --- |
| `invalid_window`, `invalid_created_today`, `conflicting_window`, `single_target_field`, `conflicting_flags` | `2` | Fix the flags as the message says. |
| `invalid_date`, `invalid_url`, `invalid_location`, `invalid_config` | `2` | Fix the date, URL, address, or `~/.config/cobble/config.json`. |
| `cross_account_move_unsupported`, `shared_list_move_unsupported` | `2` | Choose a **Reminder List** in the same account that accepts the move. |
| `reminder_not_found`, `list_not_found`, `section_not_found`, `group_not_found`, `account_not_found`, `not_found` | `3` | Refresh IDs with `list` or `sidebar`. |
| `full_disk_access_required`, `reminders_permission_required` | `4` | Grant Full Disk Access to `Cobblesmith.app` (reads) or run `cobble authorize` (writes, `deleted`). |
| `list_not_empty`, `section_not_empty`, `force_required` | `4` | Confirm the deletion is intended, then pass `--force`. |
| `capability_unavailable` | `5` | Check `cobble doctor`; drop flags this macOS build lacks, such as `--urgent`. |
| `ambiguous_target` | `10` | Pass the exact UUID, or `--account`, from the returned `candidates`. |
