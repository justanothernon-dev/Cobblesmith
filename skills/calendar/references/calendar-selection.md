# Calendar selection

Without flags or configured rules, `list` reads every **Calendar**.

```sh
cobble calendar list --calendar Projects --source iCloud
cobble calendar list --all-calendars
```

`--calendar` repeats. `--source` qualifies the titles, to tell identically named Calendars apart. `--all-calendars` overrides configured rules.

Optional settings in `~/.config/cobble/config.json`:

```json
{
  "calendar": {
    "calendars": [{"title": "Projects", "source": "iCloud", "days": ["mon", "wed"]}],
    "defaultCalendar": {"title": "Projects", "source": "iCloud"}
  }
}
```

`calendars` rules set what a plain `list` reads. `source` and `days` (`mon` through `sun`) are optional; a weekday rule includes the Calendar when the window touches an allowed day. `defaultCalendar` is where `create` writes, and can also be a title string.
