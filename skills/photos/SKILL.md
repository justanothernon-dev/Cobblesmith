---
name: photos
description: Browse, search, export, import, score, and curate Apple Photos via cobble photos.
---

# Photos

Run `cobble photos <verb> --help` for all flags.

## Browse, inspect, & people

```bash
cobble photos list --text "harbor" --favorite --limit 10                  # follow nextCursor (--cursor) with same --sort until absent
cobble photos list --scope personal --min-bytes 1000000 --sort size --limit 10
cobble photos list --include-search-labels --limit 25                     # adds scene labels, Live Text, keywords, albums, persons, place
cobble photos get 01234567-89AB-4CDE-8FAB-0123456789AB                    # adds dimensions, originalAvailability, EXIF, personId/clusterId, faceBox/bodyBox, place, comments
cobble photos people --kind unnamed --min-faces 3 --samples 2             # default --kind named (or unnamed|all); --samples gives local IDs
cobble photos list --person 01234567-89AB-4CDE-8FAB-0123456789AB --limit 10 # accepts Person name or Face Cluster UUID
```

## Export & import

```bash
cobble photos export 01234567-89AB-4CDE-8FAB-0123456789AB --out ./previews --variant preview --max-size 512 # preview|current|original; --download for iCloud
cobble photos import ./exports/IMG_0001.HEIC --album "Import Review"      # auto-pairs Live Photo/RAW+JPEG (--no-pair); SHA-256 skips already-imported (--allow-duplicate)
```

## Update metadata, curate albums, & score

```bash
cobble photos update 01234567-89AB-4CDE-8FAB-0123456789AB --favorite --rating 4 --add-keyword receipt
cobble photos update 01234567-89AB-4CDE-8FAB-0123456789AB --clear location --clear rating
cobble photos update --jsonl edits.jsonl                                  # per-asset edits (get targets first; pass --jsonl alone)
cobble photos album list
cobble photos album create "Receipts Review"
cobble photos album add "Receipts Review" --ids-from receipt-ids.txt      # positional IDs, --stdin, or --ids-from (IDs/JSONL/piped pages)
cobble photos album remove "Receipts Review" 01234567-89AB-4CDE-8FAB-0123456789AB # unlinks from album only
cobble photos score --labels "a photo of a receipt,a photo of a whiteboard" --since 30d --threshold 0.2
cobble classify --photo-id 01234567-89AB-4CDE-8FAB-0123456789AB --schema noul --question "Is this a receipt?"
```

## Notes

- **Curate instead of deleting:** `cobble photos` has no headless `delete` (PhotoKit forces a macOS dialog per deletion) — add candidates to a user Album for review in Apple Photos.
- **Access & cross-app search:** `export`, `score`, `import`, `update`, and `album` writes need Photos Read/Write from `cobble authorize` (`import` duplicate checks also need Full Disk Access). For cross-app meaning search, use the search skill (`cobble search "receipt"`).
