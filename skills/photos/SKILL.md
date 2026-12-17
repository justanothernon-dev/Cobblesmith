---
name: photos
description: Browse, search, export, import, score, and curate Apple Photos via cobble photos.
---

# Photos

Run `cobble photos <verb> --help` for all flags.

## Browse, inspect, & people

```bash
cobble photos list --text "harbor" --favorite --limit 10
cobble photos list --scope personal --min-bytes 1000000 --sort size --limit 10
cobble photos list --include-search-labels --limit 25
cobble photos get 01234567-89AB-4CDE-8FAB-0123456789AB
cobble photos people --kind unnamed --min-faces 3 --samples 2
cobble photos list --person 01234567-89AB-4CDE-8FAB-0123456789AB --limit 10
```

## Export & import

```bash
cobble photos export 01234567-89AB-4CDE-8FAB-0123456789AB --out ./previews --variant preview --max-size 512
cobble photos import ./exports/IMG_0001.HEIC --album "Import Review"
```

## Update metadata, curate albums, & score

```bash
cobble photos update 01234567-89AB-4CDE-8FAB-0123456789AB --favorite --rating 4 --add-keyword receipt
cobble photos update 01234567-89AB-4CDE-8FAB-0123456789AB --clear location --clear rating
cobble photos update --jsonl edits.jsonl
cobble photos album list
cobble photos album create "Receipts Review"
cobble photos album add "Receipts Review" --ids-from receipt-ids.txt
cobble photos album remove "Receipts Review" 01234567-89AB-4CDE-8FAB-0123456789AB
cobble photos score --labels "a photo of a receipt,a photo of a whiteboard" --since 30d --threshold 0.2
cobble classify --photo-id 01234567-89AB-4CDE-8FAB-0123456789AB --schema noul --question "Is this a receipt?"
```

## Notes

- **Paging & sorting:** follow `nextCursor` via `--cursor` until absent (keep the same `--sort` when paging). Pass `--include-search-labels` on `list` for scene labels, Live Text `detectedText`, keywords, albums, named persons, and place. `get` adds `dimensions`, `originalAvailability`, EXIF, `persons` (`personId`, `clusterId`, normalized top-left `faceBox`/`bodyBox`), `place`, and `sharedComments`.
- **People & Face Clusters:** `people` defaults to `--kind named` (use `--kind unnamed` or `all`; `--samples` returns representative local non-screenshot IDs). `list --person` accepts a Person name or Face Cluster UUID.
- **Export variants:** `preview` (bounded JPEG up to 2048 px or `--max-size`), `current` (default, rendered edit or original), `original` (archival set including Live Photo `.mov` or RAW+JPEG pair). Pass `--download` to fetch offloaded iCloud media.
- **Import & pairing:** auto-merges Live Photo and RAW+JPEG pairs (`--no-pair` disables) and checks exact size/SHA-256/metadata to skip already-imported items (`--allow-duplicate` overrides).
- **Access:** `export`, `score`, `import`, `update`, and `album` writes need Photos Read/Write from `cobble authorize`; `import` duplicate checks also need Full Disk Access.
- **Curate instead of deleting:** `cobble photos` has no headless `delete` (PhotoKit forces a macOS dialog per deletion) — gather deletion candidates into a user Album with `album create`/`album add` for review in Apple Photos (`album remove` only unlinks from the album).
- **Batch IDs & JSONL:** `update`, `album add`, and `album remove` accept positional IDs, `--stdin`, or `--ids-from` (IDs, JSONL, or piped `list`/`search`/`score`/`classify` pages). `--jsonl` edits per-asset fields (`get` targets first; pass `--jsonl` alone).
- **Semantic search:** for cross-app meaning search across Photos, Messages, and Calendar, use the search skill (`cobble search "receipt"`).
