---
name: search
description: Semantic search across Apple apps with cobble search, plus local text/image classification via cobble classify.
---

# Search & classify

Pass `--help` to any subcommand for all flags. Both use the local `cobble-ml` runtime (`classify --engine apple` works without it).

## Semantic search

```bash
cobble search "dentist receipt" --since 1y --limit 10
cobble search "airport pickup" --domain messages,calendar --since 2030-01-01 --before 2030-04-01
cobble search "confirmed Thursday" --rerank --limit 15
cobble search index status
cobble search index sync
cobble search index sync --domain memos --include-media
cobble search index rebuild
```

## On-device classify

```bash
cobble classify --engine apple --schema noul --question "Does this message ask for a reply?" --text "Checking if Thursday at 3pm still works."
cobble classify --schema choice --options '{"dining":"Restaurant or cafe meal","travel":"Flight, train, or hotel"}' --image ./receipt-preview.jpg
cobble classify --schema score --options '["low","medium","high"]' --question "How urgent is this request?" --text-file ./draft.txt
```

## Notes

- **Coverage:** indexes `messages`, `memos`, `photos`, `calendar`, and `reminders` (`--domain` narrows). Contact Cards stay in the contacts skill; Self-Conversations are never indexed (exclude other threads via `ml.searchExcludeConversations` in `~/.config/cobble/config.json`).
- **Query craft:** phrase queries like the text you want back (leave out the Mac owner's name — their lines are indexed as `Me`). Ranking combines semantic similarity with exact-word boost; compare hits by rank order, or add `--rerank` for intent questions. For broad triage, merge hits from 2–3 phrasings and batch-judge with `cobble classify --jsonl hits.jsonl --schema noul --question "Did they confirm?"`.
- **Index sync:** searches auto-sync stale domains (skip with `--no-sync`). Run `index sync` once if `search_index_not_ready`, `--include-media` to index raw audio/images without transcripts, or `index rebuild` with Keychain unlocked on key mismatch.
- **Classify schemas:** `noul` (`no`/`yes`, optional criteria object), `choice` (1–255 options array or key→description object), `score` (2–10 ordered levels, lowest first). Default `--engine d3` returns calibrated `probabilities`; `--engine apple` returns `winner` only. Inputs: `--text`, `--text-file`, `--image`, `--photo-id`, or `--jsonl`.
