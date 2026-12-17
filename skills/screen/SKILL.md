---
name: screen
description: Capture Mac window screenshots with OCR, short recordings, or replay clips via cobble screen.
---

# Screen

Run `cobble screen <verb> --help` for all flags. Captures work in the background (on-screen and offscreen windows) without stealing focus; target either a positional `windowId` or `--app <name|bundleId>` (optional `--title`).

## Screenshots, windows, recording, & replay buffer

```sh
cobble screen capture --app Safari                        # Vision OCR on by default; saves all matching windows (up to 20)
cobble screen capture --app Safari --title Docs           # returns dimensions + Vision document (text, tables, lists, barcodes)
cobble screen capture 17 --out shot.jpg --no-ocr          # image-only; omitting --out saves under $TMPDIR/cobble-screen/ (returns path)
cobble screen windows                                     # list on-screen and offscreen windows
cobble screen windows --app Safari --on-screen --limit 20
cobble screen record --app Safari --duration 5            # 1–30s; exits with candidates if --app matches multiple windows
cobble screen record 17 --duration 10 --out clip.mp4 --format mp4
cobble screen buffer start --app Safari                   # one buffer at a time; keeps host alive until stopped (default --lifetime-seconds 300)
cobble screen buffer                                      # check active buffer status
cobble screen buffer export --seconds 10 --stop           # export last 1–15s
cobble screen buffer stop
```

After granting Screen Recording to `Cobblesmith.app`, run `cobble stop-host` so the host picks up the grant. Hide sensitive apps via `screen.excludeApps` (bundle IDs) in `~/.config/cobble/config.json`.
