# Writing Reminders: schedules, triggers, and content

Open this when a `create` or `update` needs more than a title, list, due date, tags, or flags.

## Repeat rules and alarms

```bash
cobble reminders create --title "Water plants" --list Home --due "2026-12-19 09:00" --repeat "weekly x2 tue,thu" --repeat-until 2027-03-01
cobble reminders create --title "Pay rent" --list Home --due 2026-12-31 --repeat "monthly -1FR"
cobble reminders update 1A2B3C4D --alarm=-15m --alarm "2026-12-18 08:30"
cobble reminders update 1A2B3C4D --early-reminder 1w
```

- `--repeat`, `--repeat-until`, `--repeat-count`, and `--early-reminder` need a due date (exit `2` otherwise).
- Ordinal weekdays use RFC 5545 tokens: `monthly -1FR` is the last Friday and `monthly 2MO` the second Monday; `monthly -1:fri` and `monthly last-fri` also work. `get` shows them the same way in `recurrence.daysOfWeek`, and a last-workday rule as `["MO","TU","WE","TH","FR"]` with `"setPositions":[-1]`.
- `--early-reminder` takes `15m`, `1h`, `1d`, `1w`, or `1mo` before the due date. It is an **Early Reminder**, separate from `--alarm`.
- `--alarm` (repeatable) takes `-Nm`, `-Nh`, or `-Nd` offsets, a timestamp, or a date (alarming at 09:00). On `update` it replaces dated alarms and keeps existing offsets.

## Location, When Messaging, and assignment

```bash
cobble reminders update 1A2B3C4D --location-address "1 Market St, San Francisco" --proximity leaving
cobble reminders update 1A2B3C4D --location-title Depot --latitude 40.75 --longitude=-73.98 --radius 150
cobble reminders update 1A2B3C4D --messaging-contact lead@example.org
cobble reminders update 1A2B3C4D --assign me
```

- Pass a negative number with `=` (`--longitude=-73.98`, `--alarm=-15m`) so it is not read as a flag.
- A location trigger fires on `arriving` (default) or `leaving`. A street address is geocoded before the save; an address that cannot be found exits `2` (`invalid_location`).
- `--messaging-contact` takes a Contacts card name or a Handle and fires when you next message that person.
- `--assign` takes a sharee ID from `sharees --list <list>`, or `me`, and works only on shared **Reminder Lists**.

## Links, images, Subtasks, and placement

```bash
cobble reminders update 1A2B3C4D --url "obsidian://open?vault=Studio&file=Proofs"
cobble reminders create --title "Pack for trip" --list Home --subtask Passport --subtask '{"title":"Chargers","due":"tomorrow"}'
cobble reminders create --title "Call printer" --list Studio --parent 1A2B3C4D
cobble reminders reorder 1A2B3C4D --after 5E6F7A8B
```

- Keep `--notes` short and put links in `--url` so Apple Reminders shows a link card: web URLs (`http://`, `https://`) and app links such as `obsidian://`, `applenotes://`, or `message://`. Other schemes, including `javascript:` and `file:`, exit `2` (`invalid_url`).
- `--image` attaches a local image file in the same save.
- `--subtask` (repeatable) takes a title or a JSON object with `title`, `notes`, `due`, `priority`, `flagged`, and `tags`. **Subtasks** nest one level: `--parent` nests under a top-level **Reminder**, deeper nesting exits `2`, and `--clear parent` makes a **Subtask** top-level.
- `reorder` and `create` take `--first`, `--last`, `--before ID`, or `--after ID`; the anchor must be a sibling under the same parent.
