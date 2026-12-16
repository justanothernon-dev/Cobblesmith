---
name: photos
description: Lists, inspects, exports, imports, scores, and updates Media Assets, Albums, Persons, and Face Clusters in the Apple System Photo Library through `cobble photos` on macOS. Use to browse or filter Media Assets, audit large originals, find recurring Face Clusters, export previews or originals, import paired media, edit metadata, or curate user Albums. Not for deleting Media Assets headlessly, editing Contact Cards, or systems other than macOS.
---

# Photos

Run `cobble photos --help` or `cobble photos <subcommand> --help` for flags; this guide covers contracts and gotchas `--help` omits. Every command operates on the **System Photo Library** through the `Cobblesmith.app` **Permission Host** and prints one JSON document on stdout (`total`, `nextCursor`, and `warnings` on line 1 before `"results":[`, one item per line; fatal errors print `{"error":{...}}`).

## Commands and permissions

- **Read-only (Full Disk Access):** `list`, `get`, `people`, `album list`.
- **Exports and writes (Photos Read/Write via `cobble authorize`; `import` duplicate checks also need Full Disk Access):** `export`, `score`, `import`, `update`, `album create`, `album add`, `album remove`.
- Keep reads read-only unless the user asks to modify the **System Photo Library**.

## Browse and inspect Media Assets

- **`list`** returns compact pages (default 25; pass `--limit` and follow `nextCursor` with `--cursor`). Each result uses `originalFilename`, `sizeBytes`, and `durationSeconds` (videos only, 1 decimal), omitting `width`/`height` and false-by-default flags (`isFavorite`, `isHidden`, `isEdited`, `isBurst`, and `scope` when `personal`). Pass `--include-search-labels` to attach `keywords`, `albums`, named `persons`, `place`, and `searchLabels` (scene labels and Live Text `detectedText`).
- **Scope and size filtering:** `--scope` selects `personal`, `shared_album`, or `syndicated`; `--min-bytes` and `--max-bytes` are inclusive and skip unknown sizes; `--sort size` orders largest originals first (keep the same `--sort` when passing `--cursor`, or it exits with `invalid_cursor`).
- **`get`** always returns the full **Media Asset** without a line-1 `total`: `dimensions` (`"1206x2622"`), `sizeBytes`, `durationSeconds` (videos only), `timezoneName`, non-upright `orientation`, non-zero `rating`, `originalAvailability` (plus `editedAvailability` and `pairedVideoAvailability` when present), deduplicated `exif` (omitted when empty), `persons` (named `personId`, `clusterId`, and top-left display-oriented `faceBox`/`bodyBox`), `place`, `sharedComments`, and `searchLabels`. Check `warnings` when search-index enrichment is unavailable.
- For cross-domain meaning search across **Media Assets**, Conversations, and Events, use `skills/search` (`cobble search "receipt"`). For duplicate **Media Asset** cleanup, use **Utilities → Duplicates** in Apple Photos.

```bash
cobble photos list --text "harbor" --favorite --limit 10
cobble photos list --scope personal --min-bytes 1000000 --sort size --limit 10
cobble photos list --include-search-labels --limit 25
cobble photos get 01234567-89AB-4CDE-8FAB-0123456789AB
```

## Persons and Face Clusters

- `people` defaults to `--kind named` (named **Persons**). Pass `--kind unnamed` for **Face Clusters** only or `--kind all` for both (sorted by asset count). Narrow with `--min-faces`, `--detection-kind`, `--limit`, and `--samples` (representative local, non-screenshot **Media Asset** IDs). Pass a **Person** display name or **Face Cluster** UUID to `list --person` (any non-UUID matches named **Persons** only).
- To crop a detected face manually, read `faceBox` from `get`, export with `--variant preview`, and multiply normalized top-left `originX`/`width` by image width and `originY`/`height` by image height.

```bash
cobble photos people --kind unnamed --min-faces 3 --samples 2
cobble photos list --person 01234567-89AB-4CDE-8FAB-0123456789AB --limit 10
```

## Export

Pick `--variant` by purpose:

- `preview`: bounded JPEG (2048 px long edge, or lower via `--max-size <px>`, preview only) for visual inspection or model inputs; `degraded: true` marks a low-resolution local thumbnail.
- `current` (default): rendered edit when edited (including adjusted Live Photo video), otherwise the untouched original, for sharing or publishing.
- `original`: untouched archival set, including both still and `.mov` of a Live Photo or both files of a RAW+JPEG pair.

Exports stay local and fail with `icloud_download_required` for offloaded media unless `--download` opts into bounded iCloud downloads (`--timeout`). Protected containers and the **System Photo Library** are refused; replacing existing files requires `--overwrite`.

```bash
cobble photos export 01234567-89AB-4CDE-8FAB-0123456789AB --out ./previews --variant preview --max-size 512
```

## Import

`import` reads headers once and merges passed Live Photo pairs (matching `ContentIdentifier`) and RAW+JPEG pairs (matching stem and capture metadata) into single **Media Assets** (`--no-pair` imports each file separately; unpassed sibling files are untouched). Pre-flight deduplication checks exact byte size, then local SHA-256 (`matchKind: "sha256"`) or header metadata for offloaded media (`matchKind: "metadata"`), recording `duplicateOf` on skipped **Write Receipts** (`--allow-duplicate` overrides). Use `--album` to file new **Media Assets** in one commit. Before a bulk import, create a review **Album** and test one or two representative files first.

```bash
cobble photos import ./exports/IMG_0001.HEIC --album "Import Review"
```

## Update metadata and curate Albums

- **Update fields:** `update` sets `--favorite`/`--no-favorite`, `--hidden`/`--no-hidden`, `--date`, `--location`, `--caption`, `--rating` (`0..5`), `--add-keyword`, `--remove-keyword`, and repeatable `--clear` (`location`, `caption`, `keywords`, or `rating`). Verify `before` and `after` in the **Write Receipt**.
- **Never retry an Uncertain Write** (`retrySafe: false`) before checking the result with `list` or `get`.
- **Curate Albums instead of deleting:** `cobble photos` has no `delete` because PhotoKit shows a blocking macOS dialog for every deletion. List **Albums** with `album list`, gather deletion candidates with `album create`, `album add`, and `album remove` (`remove` only unlinks from the user **Album** and never trashes the **Media Asset**), and let the user review and delete them in Apple Photos.
- **Batch IDs:** shared-flag `update`, `album add`, and `album remove` accept positional IDs, `--stdin`, or `--ids-from` (one source per call; parses newline IDs, JSONL, or pages from `search`, `list`, `score`, and `classify`, warning when a piped page carried `nextCursor`).
- **Per-asset `--jsonl` (`--jsonl -` reads stdin):** run `get` on each target first to confirm IDs and values; each line holds `id` and fields to change (omitted keys stay unchanged); pass `--jsonl` alone without other ID or edit flags.

```bash
cobble photos update 01234567-89AB-4CDE-8FAB-0123456789AB --favorite --rating 4 --add-keyword receipt
cobble photos update 01234567-89AB-4CDE-8FAB-0123456789AB --clear location --clear rating
cobble photos update --jsonl edits.jsonl
cobble photos album list
cobble photos album create "Receipts Review"
cobble photos album add "Receipts Review" --ids-from receipt-ids.txt
cobble photos album remove "Receipts Review" 01234567-89AB-4CDE-8FAB-0123456789AB
```

## Review model results in an Album

Judge **Media Assets** read-only with `cobble-ml` previews, inspect selected IDs with `get`, then add reviewed IDs to an existing user **Album** when asked:

- **Classify (`cobble classify --photo-id 01234567-89AB-4CDE-8FAB-0123456789AB --schema noul --question "Is this a receipt?"`):** up to 500 IDs, `--max-size` default 512 / max 1024; partial failures carry inline `error` and exit `5`.
- **Score (`cobble photos score --labels "receipt,whiteboard" --since 30d`):** returns one SigLIP 2 **Label Score** per **Media Asset** and label, paging automatically with cursors under `--since`, `--ids`, or `--album` (`--threshold`, `--max-size` default 512, `--offline`; `degraded: true` flags a low-resolution thumbnail).

```bash
cobble photos score --labels "a photo of a receipt,a photo of a whiteboard" --since 30d --threshold 0.2
cobble classify --photo-id 01234567-89AB-4CDE-8FAB-0123456789AB --schema noul --question "Is this a receipt?"
```
