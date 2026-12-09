---
name: search
description: >-
  Searches across Apple Mail Emails, Messages Conversations, Voice Memos, Photos
  Media Assets, Calendar Events, Reminders, and Contacts Contact Cards by
  meaning with cobble search, manages the zero-plaintext Semantic Index (cobble
  search index), and classifies text or images on-device with cobble classify.
  Use when a lookup spans multiple Apple apps, searches by meaning rather than
  exact words, or runs structured yes/no, choice, or rubric classification
  on-device. Not for exact single-domain operator searches or writing to Apple
  apps, which belong to each domain's skill.
---

# Search and Classify

Use `cobble search --help`, `cobble search index --help`, and `cobble classify --help` for flags. Both commands need the sibling `cobble-ml` runtime (`cobble doctor` reports its `ml` status passively without waking the **Model Listener**).

## Cross-domain meaning search (`cobble search`)

- **Initialize once, then search directly.** An uninitialized **Semantic Index** returns `search_index_not_ready` (`retrySafe: true`) rather than starting a multi-minute initial backfill unasked: run `cobble search index sync` once first. After initialization, `cobble search` automatically runs a fast incremental delta sync across already-synced domains whenever a searched domain is older than `ml.searchAutoSyncAfterMinutes` (default `15` minutes in `~/.config/cobble/config.json`). Pass `--no-sync` to query the existing index without syncing.
- **Retry incomplete text on demand.** Run `cobble search index sync --domain mail,memos` to retry incomplete bodies or transcripts for unchanged records. Automatic catch-up uses the existing index entries for those records.
- **All seven domains by default.** `cobble search` and `cobble search index sync` cover `mail`, `messages`, `memos`, `photos`, `calendar`, `reminders`, and `contacts` (narrow with `--domain <csv>` and `--account <alias>`). During a default sync with no `--domain`, domains lacking macOS privacy permission or configuration are skipped with a warning in `warning`; an explicit `--domain` fails closed with the permission error.
- **Excluded Conversations.** Self-chats are never indexed. Agent threads and other numbers the owner uses go in `ml.searchExcludeConversations` in `~/.config/cobble/config.json` (a Conversation ID, or the Handle of a one-to-one Conversation); the next sync removes them from the index.
- **How records are sliced and read back live.** The **Semantic Index** (`~/.local/state/cobble/semantic-index.sqlite`, `0600`, excluded from backups) holds zero **Email**, **Message**, transcript, or caption text. Every result is hydrated live through the `Cobblesmith.app` **Permission Host** under the caller's **Scope Token**, and deleted items are removed automatically when readback reports them gone:
  - `messages`: backfills full **Conversation** history in 3-hour / ~900-character **Turn** slices (`cursor:messages` keeps later syncs incremental). A match carries `spanStart` and `spanEnd` and hydrates the matching **Turns** from that time window rather than only the newest lines.
  - `mail`: slices downloaded local `.emlx` **Email** bodies and deduplicates multiple slices per **Email** at the strongest slice score.
  - `memos`: indexes Apple's embedded transcript when available, otherwise transcribes unindexed local recordings in memory with Parakeet Ultra (`--inline`, leaving no transcript cache file on disk).
  - `photos`: indexes title, caption, keywords, named **Persons**, **Albums**, places, and Apple Photos' scene, document-type, and Live Text OCR categories (`--include-media` on `index sync` or `rebuild` adds GPU pixel and raw-audio vectors for uncaptioned media).
  - `calendar`, `reminders`, `contacts`: index **Events** (5 years back to 2 years ahead), **Reminders** (open and completed, with notes, tags, and **Subtasks**), and **Contact Cards** (display names, nicknames, organizations, and **Handles**).

```bash
cobble search index sync
cobble search "dentist receipt" --since 1y --limit 10
cobble search "airport pickup" --domain messages,calendar --since 2026-01-01 --before 2026-04-01
```

Inspect hits from `cobble search "train receipt" --domain photos` before selecting Media Asset IDs. When asked to add the reviewed set to the existing Album, run `cobble photos album add "Receipts Review" --ids-from receipt-ids.txt` with the selected IDs saved in that file.
See the [photos skill](../photos/SKILL.md) for Album review and batch edits.

## Writing high-signal queries

- **Phrase queries like the text you want back.** Meaning search returns text that reads like the query, so write concrete words the record would contain rather than a label for them: `"thinking of you, when can I see you"` finds more than `"<name> flirting"`. Leave the Mac owner's name out, because their own lines are stored as `Me` and a name pulls in chats where other people greet them.
- **Narrow before ranking.** Pass `--domain` with `--since` and `--before` (`30d`, `12h`, `2w`, `YYYY-MM-DD`, or ISO-8601) so SQLite filters slice timestamps before scoring vectors.
- **Use `--rerank` for intent questions** ("did they confirm the time?"), where a surface match can outrank the real answer. Decision 3.0 mini judges the top `3 × --limit` hits (20 to 50) and orders them by `rerankScore`, leaving any tail past 50 in vector order. It is slower than plain search and never downloads the model: a `warnings` entry means the results are still in vector order.
- **Use `cobble classify --jsonl` for your own judgement.** Similarity scores sit close together, so rank by order rather than a cutoff. When the question differs from the query, run two or three phrasings with a generous `--limit`, merge hits on `id` plus `spanStart`, write one `{"id":…,"text":…}` line per hit, and keep the `yes` answers from `cobble classify --jsonl hits.jsonl --schema noul --question "<the judgement>"`.

## On-device classification (`cobble classify`)

`cobble classify` runs Decision 3.0 mini in `cobble-ml` (loading only the smallest text `E256`–`E1536` or vision `P320`–`P3072` bucket needed, failing with `input_too_long` rather than truncating prompts over 1,536 tokens) and prints calibrated `probabilities` summing to `1` alongside `winner`:

- `--schema choice`: 1 to 255 options as a JSON array of keys or an object mapping keys to descriptions.
- `--schema noul`: binary `no` / `yes` gate (optional `{"no":"...","yes":"..."}` criteria).
- `--schema score`: 2 to 10 ordered rubric levels, lowest first.

```bash
cobble classify --schema noul --question "Does this message ask for a reply?" --text "Checking if Thursday at 3pm still works."
cobble classify --schema choice --options '{"dining":"Restaurant or cafe meal","travel":"Flight, train, or hotel"}' --image ./receipt-preview.jpg
cobble classify --schema score --options '["low","medium","high"]' --question "How urgent is this request?" --text-file ./draft.txt
```
