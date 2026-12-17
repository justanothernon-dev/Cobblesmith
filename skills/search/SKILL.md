---
name: search
description: >-
  Searches Apple Messages, Voice Memos, Photos, Calendar Events, and Reminders
  by meaning and exact words with cobble search, manages its Semantic Index, and
  classifies text or images on-device with cobble classify. Use when a lookup
  spans Apple apps or depends on meaning, or to classify, score, or label text
  or images on-device. Not for exact single-app lookups or writes.
---

# Search and classify

Each command's `--help` lists its flags. Each command prints one JSON document with a `results` array — or one status object for `search index` commands — and `{"error": {...}}` on failure. Search and default classification need the `cobble-ml` runtime.

## Search

```bash
cobble search index sync
cobble search "dentist receipt" --since 1y --limit 10
cobble search "airport pickup" --domain messages,calendar --since 2030-01-01 --before 2030-04-01
```

- Search covers `messages`, `memos`, `photos`, `calendar`, and `reminders`; narrow with `--domain`. Contact Cards are not indexed, so use the contacts skill to look up a person.
- Run the sync once when a search returns `search_index_not_ready`; the first backfill takes several minutes. Later searches catch up stale domains by themselves (`ml.searchAutoSyncAfterMinutes`, default 15); pass `--no-sync` to skip that.
- Results are read live through the Permission Host. A `messages` match carries `spanStart` and `spanEnd`, the time window of the matching Turns.
- To change what the index holds or act on a hit, use that app's skill. For example, review Media Asset hits, then add the chosen ones to an Album with the photos skill.

## Writing high-signal queries

- **Phrase the query like the text you want back.** `"thinking of you, when can I see you"` finds more than a label such as `"flirting"`. Leave the Mac owner's name out: their own lines are stored as `Me`, so a name pulls in Conversations where other people greet them.
- **Include exact words.** Ranking is by meaning, with an exact-word boost for slices containing every query word. `score` is cosine similarity, so compare results by order rather than a cutoff.
- **Narrow with `--since` and `--before`** (`30d`, `12h`, `2w`, `YYYY-MM-DD`, or ISO-8601).
- **Add `--rerank` for intent questions** ("did they confirm the time?"). The local reranker reorders the top hits by `rerankScore`; if it cannot run, the default order returns with a `warnings` entry.
- **Judge many hits yourself** when your question differs from the query: run two or three phrasings with a generous `--limit`, merge hits on `id` plus `spanStart`, write one `{"id":…,"text":…}` line per hit, and keep the `yes` answers from `cobble classify --jsonl hits.jsonl --schema noul --question "Did they confirm the time?"`.

## Semantic Index

The Semantic Index stores vectors and keyed word hashes, never readable text. `cobble search index status` reports it without changing it.

- `cobble search index sync --domain memos` retries Voice Memo transcripts that were incomplete.
- `cobble search index sync --include-media` also indexes audio and image content, for items with no transcript or labels.
- For `search_index_key_locked`, unlock the login Keychain and sync again. For `search_index_key_mismatch` or an old index version, run `cobble search index rebuild` with the Keychain unlocked.
- A default sync skips domains without macOS permission and says so in `warning`; a named `--domain` fails with the permission error.
- Self-Conversations are never indexed. To leave out other Conversations (agent Conversations, second numbers), list their Conversation IDs or one-to-one Handles in `ml.searchExcludeConversations` in `~/.config/cobble/config.json`, then sync.

## Classify

| `--schema` | Answer | `--options` |
| --- | --- | --- |
| `noul` | `no` or `yes` | optional `{"no":"…","yes":"…"}` criteria |
| `choice` | one of 1 to 255 options | JSON array of keys, or object of key to description |
| `score` | one of 2 to 10 levels | ordered array, lowest first |

The default `--engine d3` returns calibrated `probabilities` with the `winner` on bounded text inputs. `--engine apple` uses the system model, needs no download, and returns the `winner` only. Input is `--text`, `--text-file`, `--image`, `--photo-id`, or a `--jsonl` batch.

```bash
cobble classify --engine apple --schema noul --question "Does this message ask for a reply?" --text "Checking if Thursday at 3pm still works."
cobble classify --schema choice --options '{"dining":"Restaurant or cafe meal","travel":"Flight, train, or hotel"}' --image ./receipt-preview.jpg
cobble classify --schema score --options '["low","medium","high"]' --question "How urgent is this request?" --text-file ./draft.txt
```
