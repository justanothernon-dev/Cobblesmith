---
name: search
description: Semantic search across Apple apps with cobble search, plus local text/image classification via cobble classify.
---

# Search & classify

Pass `--help` to any subcommand for all flags. Indexes `messages`, `memos`, `photos`, `calendar`, and `reminders` (Contact Cards stay in the contacts skill; Self-Conversations are never indexed).

## Semantic search & index

```bash
cobble search "dentist receipt" --since 1y --limit 10                                                    # auto-syncs stale domains (--no-sync skips)
cobble search "airport pickup" --domain messages,calendar --since 2030-01-01 --before 2030-04-01         # phrase like the text you want back (owner is "Me")
cobble search "confirmed Thursday" --rerank --limit 15                                                   # semantic + exact-word ranking; --rerank for intent questions
cobble search index status
cobble search index sync                                                                                 # run once if search_index_not_ready
cobble search index sync --domain memos --include-media                                                  # index raw audio/images without transcripts
cobble search index rebuild                                                                              # run with Keychain unlocked on key mismatch
```

## On-device classify

```bash
cobble classify --engine apple --schema noul --question "Does this message ask for a reply?" --text "Checking if Thursday at 3pm still works."  # --engine apple needs no cobble-ml (winner only)
cobble classify --schema choice --options '{"dining":"Restaurant or cafe meal","travel":"Flight, train, or hotel"}' --image ./receipt-preview.jpg # default --engine d3 returns probabilities; 1–255 options
cobble classify --schema score --options '["low","medium","high"]' --question "How urgent is this request?" --text-file ./draft.txt              # 2–10 ordered levels, lowest first; also --photo-id or --jsonl
```

For broad triage, merge hits from 2–3 phrasings and batch-judge with `cobble classify --jsonl hits.jsonl --schema noul --question "Did they confirm?"`. Exclude extra threads via `ml.searchExcludeConversations` in `~/.config/cobble/config.json`.
