---
name: screen
description: Capture Mac window screenshots with OCR, short recordings, or replay clips via cobble screen.
---

# Screen

Run `cobble screen <verb> --help` for all flags. Captures work in the background (on-screen and offscreen windows) without stealing focus.

## Screenshots (Vision OCR on by default)

```sh
cobble screen capture --app Safari
cobble screen capture --app Safari --title Docs
cobble screen capture 17 --out shot.jpg --no-ocr
```

## List windows, record (1–30s), & replay buffer (last 1–15s)

```sh
cobble screen windows
cobble screen windows --app Safari --on-screen --limit 20
cobble screen record --app Safari --duration 5
cobble screen record 17 --duration 10 --out clip.mp4 --format mp4
cobble screen buffer start --app Safari
cobble screen buffer
cobble screen buffer export --seconds 10 --stop
cobble screen buffer stop
```

## Notes

- **Targeting:** pass either a positional `windowId` or `--app <name|bundleId>` (optional `--title` filter). When `--app` matches several windows, `capture` saves all matching normal windows (up to 20), whereas `record` and `buffer start` exit with `candidates` so you pick one.
- **Output paths:** omitting `--out` saves under `$TMPDIR/cobble-screen/` and returns `"path"` in each receipt.
- **OCR:** `capture` returns `"dimensions"` plus extracted Vision `document` (`text`, `paragraphs`, `tables`, `lists`, `barcodes`); pass `--no-ocr` for image-only.
- **Replay buffer:** one buffer runs at a time and keeps the Permission Host alive until stopped (`export --stop`, `buffer stop`, or `--lifetime-seconds`, default 300s). Bare `cobble screen buffer` checks status.
- **Privacy & permissions:** after granting Screen Recording to `Cobblesmith.app`, run `cobble stop-host` so the host picks up the grant. Sensitive apps can be hidden via `screen.excludeApps` (bundle IDs) in `~/.config/cobble/config.json`.
