# Warm Batch ML, Built-In Search Reranking, and Better Querying (Pass 2)

## 1. Plain-English Overview

Cobblesmith runs EmbeddingGemma 2, Decision 3.0 mini, and SigLIP 2 Base-256 on-device in the separate `cobble-ml` runtime. Pass 2 adds warm batch classification, single-load photo scoring, and an optional second ranking pass. [ADR 0017](../adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md) moves the **Model Listener** to authenticated Mach XPC and adds Schema v4 exact-word matching to the **Semantic Index**.

Batching amortizes the cold load of D3 buckets and SigLIP towers across multiple inputs. Reranking asks whether a candidate directly answers the question, which helps when a surface match ranks above the real answer. These paths preserve zero plaintext in the index and the [ADR 0012 output envelopes](../adr/0012-slim-single-json-output-contract.md).

## 2. Scope and Non-Goals

### In Scope
1. **Batch `cobble classify --jsonl` (one `cobble-ml` process per run):** Accept newline-delimited JSON items (file path or `-` for stdin), run all items in one process or warm listener session, and return per-item results in input order (exit `5` on partial failure).
2. **Warm Decision 3.0 mini:** Serve single and batch classification through the **Model Listener**, with a default limit of one idle vision bucket and one idle text bucket. Report resident buckets in XPC health and fall back to a one-shot process when the warm path is unavailable before admission.
3. **Single-load `SigLIP 2` in `cobble photos score`:** Keep one `cobble-ml score-photos --stream` child process alive across every 32-photo preview batch in one `cobble photos score` command. Embed labels once with the 539 MB text tower, unload the text tower, and reuse the 176 MB image tower across all batches until stdin closes.
4. **Opt-in `cobble search --rerank`:** Hydrate up to `min(max(limit * 3, 20), 50)` top candidates and send them in one `noul` batch to cached Decision 3.0 mini. Keep `score` unchanged, attach optional `rerankScore`, and sort by it. If D3 is uncached, fails, or times out, return the original ranking with top-level `warnings` and exit 0.
5. **Better querying guidance in `skills/search/SKILL.md`:** Document concrete query patterns, `--since`/`--before` + `--domain` narrowing, and when to use plain `cobble search`, `--rerank`, or `cobble classify --jsonl`.

### Out of Scope (Non-Goals)
- Adding Apple **Notes** or **Phone** to the **Semantic Index** (deferred to a separate design).
- **Photos** `--stdin` / `edit --jsonl` pipes and `cobble classify --photo-id` (covered in [photos-ml-pipes-pass-3.md](./photos-ml-pipes-pass-3.md), which depends on Pass 2).
- Changes to the SQLite schema were outside the initial Pass 2 design. Schema v4 is covered below and in the [ML runtime pruning design](../redesign/cobble-ml-pruning.md).

## 3. Architecture and Data Flow

```mermaid
flowchart LR
    CLI["cobble CLI (classify / search --rerank / photos score)"]
    Listener["Model Listener (Mach XPC, 1 idle bucket per kind)"]
    OneShot["cobble-ml one-shot (classify --jsonl / score-photos --stream)"]
    D3["D3DynamicBucketRuntime (.cpuAndGPU)"]
    SigLIP["SigLIP2CoreMLTowerLoader (text once -> image across batches)"]

    CLI -- "authenticated admission, same commit" --> Listener --> D3
    CLI -- "listener absent or photos score" --> OneShot
    OneShot --> D3
    OneShot --> SigLIP
```

### 3.1 One `cobble-ml` Process Per Batch Run (`classify --jsonl` and `photos score`)

- **`cobble classify --jsonl <path|->`:**
  - Relaxes `ClassifyContractOptions`'s single-item requirements (`--schema` and `--text`/`--text-file`/`--image` become optional when `--jsonl` is passed, because each line can supply them or inherit shared CLI defaults). Mutually exclusive with `--text`, `--text-file`, and `--image` (`usage_error`, exit `2`).
  - Input guardrails: Refuse interactive TTY stdin (`isatty(STDIN_FILENO) != 0`), enforce a `4 MiB` JSONL text cap and a **500-item** per-call cap (`usage_error`, exit `2` if empty, malformed, or over cap).
  - Each line is a JSON object with optional `id` (string, echoed back), `text` or `imagePath` (resolved in the caller's working directory as a regular file), and optional `question`, `schema`, and `options` overrides.
  - Bucket grouping: Internally sort items by required bucket (text buckets before vision buckets, shortest text bucket first) while writing results back in original input order.
  - Each `ClassifyBatchResultItem` carries optional `id` plus either the classification fields or an inline `error`. Failed items keep their input positions and cause exit 5. `--engine apple` handles the batch in `cobble` and returns `engine: "apple"` and the winner on success. The Apple engine omits probability, bucket, and revision fields.
- **Single-load `SigLIP 2` in `cobble photos score`:**
  - Add a streaming subprocess helper (using `Foundation.Process` + `Pipe`, registered with `SmithSignalCleanup` so Ctrl-C / `SIGTERM` kills the child cleanly) for `cobble-ml score-photos --stream`.
  - Framing: `cobble` exports batch `N` (`<= 32` previews) into a `0700` temp directory, writes one newline-terminated JSON line (`{"inputs":[...]}`) to `cobble-ml`'s stdin, reads one newline-terminated JSON line (`{"results":[...]}` or `{"error":{...}}`) from stdout, removes batch `N`'s `0700` temp directory immediately, and proceeds to batch `N+1`.
  - `PhotosScoreStreamChild` enforces a 120-second deadline per batch and reports unexpected nonzero child exits. `cobble` closes stdin after the final batch and terminates the child if it fails to exit within the grace period or the task is cancelled.
  - Inside `cobble-ml`: `SigLIP2CoreMLTowerLoader` embeds all label prompts once with the 539 MB text tower, releases the text tower, loads the 176 MB image tower once, and keeps it loaded until stdin closes.

### 3.2 Warm classification on the Model Listener

- **Authenticated transport.** The `MachServices` LaunchAgent starts `dev.cobblesmith.model-listener` on demand. Clients and server verify each other's code signatures. The `classify` operation takes bounded requests with question and option defaults plus text or raw image bytes. `MLBridge` splits requests at 16 images, 12 MiB, or 500 text items. The server decodes image bytes in memory.
- **D3 Bucket Memory Policy:**
  - `D3MiniClassifier` runs the vision bucket and text bucket sequentially on image calls (`D3MiniClassifier.swift:61-84`), so keeping **1 vision bucket + 1 text bucket** warm avoids reloading on every photo without holding all 6 buckets (~7.9 GB+ on disk).
  - `D3DynamicBucketRuntime` keeps leases on active buckets and limits idle buckets by kind. `ml.d3MaxIdleBuckets` defaults to one idle vision bucket and one idle text bucket.
  - **Idle eviction.** `ModelListenerXPCServer` checks every 30 seconds and unloads buckets after 5 idle minutes by default (`ml.d3BucketIdleTimeout`). Embedding work can keep the process alive while unused D3 buckets unload.
- **Observability.** XPC health reports each loaded D3 bucket in `loadedModels` with `computeUnits: "cpuAndGPU"` and `idleSeconds`. Passive listener status requests health only when `launchctl print` reports a PID.
- **Fallback.** `MLBridge` uses one-shot `cobble-ml classify` when no listener is available before admission or when it reports `capability_not_built`. A commit mismatch or an untrusted peer surfaces an error. An admitted connection interruption gets one retry within the request deadline. An admitted compute timeout surfaces an error.

### 3.3 Opt-In `cobble search --rerank` and Better Querying

- **CLI Flag:** `cobble search "<query>" --rerank` (default `false` so normal search stays ~100ms).
- **Candidate window.** Fetch and hydrate up to `min(max(limit * 3, 20), 50)` top hits under the same domain, account, and `--since`/`--before` filters as the initial search.
- **Prompt and token budget.** Send a batched `noul` request to Decision 3.0 mini through the **Model Listener** or one-shot `cobble-ml classify --jsonl`. Ask whether each hydrated snippet directly answers the query. Snippets use up to 2,400 UTF-8 bytes.
- **Output Contract (ADR 0012):**
  - Keep `score` unchanged as cosine similarity.
  - Put the `"yes"` probability in optional `rerankScore` on `SearchResultItem` (`Sources/SmithMLContract/SearchContract.swift`).
  - When reranking succeeds, sort by `rerankScore` descending (tie-breaking by `score` descending) and truncate to `--limit`.
- **Failure and timeout.** Apply a 30-second deadline by default (`ml.searchRerankTimeoutSeconds`). Model unavailability, failure, or timeout preserves the default search order and returns exit 0 with a top-level warning. `rerankScore` is omitted.
- **Querying Guidance (`skills/search/SKILL.md`):** Add a concise "Writing high-signal queries" section covering concrete phrasing, `--since`/`--before` + `--domain` narrowing, and when to use `--rerank` vs. `cobble classify --jsonl`.

### 3.4 Schema v4 exact-word and meaning ranking

- The contentless FTS5 table `index_lexical_fts` stores HMAC-keyed normalized words joined to stable integer item IDs. Text edits replace postings transactionally with the text vectors. Empty text clears postings. The delete trigger and the text-modality delete path remove postings as well.
- Query words match jointly after case, diacritic, and width folding. A snapshot streams modality vectors without a temporary sort, applies the same domain, account, date, and vector-space eligibility, and fuses the exact-word and cosine rankings using Reciprocal Rank Fusion (`k = 60`). `score` remains cosine similarity. Queries with no tokens or no exact-word hits keep their meaning rank.
- Sync verifies the Keychain key before writing or recreating an existing index. A locked Keychain leaves v3 or v4 data intact. Queries against v4 with a locked, unavailable, or mismatched word key warn and use meaning-only ranking.
- Transcripts with timed segments keep their timing. Other text uses NaturalLanguage sentence chunking within existing budgets, with the old splitter for oversized or tokenizer-empty input. A partial Reminders page with warnings updates the records it received and preserves records absent from that page.

## 4. Alternatives Considered

1. **Process per batch only.** Each separate classify or rerank call pays a cold load. The **Model Listener** avoids that cost and evicts idle buckets after five minutes by default.
2. **One warm D3 bucket with evict-on-switch:** Forces two cold loads on every image classification (vision bucket then text bucket) and thrashes mixed-length batches. *Rejected:* allow 1 vision bucket + 1 text bucket warm with 5-minute idle eviction.
3. **Drop `--rerank` in favor of two-step `search` + `classify --jsonl`:** Keeps `cobble search` decoupled from D3, but requires two commands every time an owner or agent wants intent-accurate ranking. *Rejected by author:* opt-in `--rerank` gives one-command accuracy while `skills/search/SKILL.md` teaches both better queries and batch `classify`.
4. **Hybrid Search across Mail and Notes:** Only Mail and Notes have exact-word search engines today, and both can be stale. *Deferred by author.*

## 5. Risks & Mitigations

- **Memory pressure on 16 GB Macs:** One D3 text bucket (~3.3 GB) + embeddings (~1.2 GB) + one vision bucket can approach ~7–8 GB while warm. *Mitigation:* 1 vision + 1 text idle cap, 5-minute automatic idle eviction (`evictExpiredBuckets()` every 30s), and opt-in `--rerank` (default off).
- **Email and Message text crossing to the Model Listener.** `--rerank` sends bounded hydrated snippets over authenticated Mach XPC. The compute service handles them in memory and holds no Apple app access.
- **Orphan `cobble-ml` child processes on `photos score --stream`:** A crash or Ctrl-C mid-batch could leave a child holding GPU memory. *Mitigation:* `SmithSignalCleanup` registration + `defer` EOF/SIGTERM/SIGKILL shutdown + immediate `0700` temp directory removal per batch.
- **Slow rerank stalling search.** A cold D3 load plus 50 candidates can add latency. The 30-second deadline preserves the default search order and appends a warning on timeout.

## 6. Key Files Touched

- `Sources/SmithMLContract/ClassifyContract.swift`, `Sources/SmithMLContract/SearchContract.swift`, `Sources/SmithMLContract/PhotosScoreContract.swift`, `Sources/SmithMLContract/ModelListenerXPCClient.swift`
- `Sources/CobbleMLRuntime/Models/D3/D3DynamicBucketClassifier.swift`, `Sources/CobbleMLRuntime/Listener/ModelListenerXPCServer.swift`
- `Sources/CobbleSemanticIndex/SemanticIndexQueryService.swift`, `Sources/CobbleSemanticIndex/SemanticLexicalKey.swift`
- `Sources/cobble-ml/ClassifyMLCommand.swift`, `Sources/cobble-ml/ScorePhotosMLCommand.swift`, `Sources/cobble-ml/ServeMLCommand.swift`
- `Sources/cobble/ClassifyCommand.swift`, `Sources/cobble/MLBridge.swift`, `Sources/cobble/PhotosScoreCommand.swift`, `Sources/cobble/SearchCommand.swift`
- `docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md`, `docs/adr/0012-slim-single-json-output-contract.md`, `GLOSSARY.md`, `skills/search/SKILL.md`, `README.md`

## 7. Numbered Acceptance Scenarios

1. **S-01 — Batch `cobble classify --jsonl` runs in one process and preserves order:** Feeding 10 JSONL items (mixed lengths, with IDs) into `cobble classify --jsonl - --schema noul --question "..."` loads each needed D3 bucket at most once, returns 10 results in original input order with matching `id` fields, and exits `0`.
2. **S-02 — Batch `cobble classify --jsonl` partial failure and input limits:** A batch containing one unreadable `imagePath` alongside valid text items returns valid results for the good items, an inline `error` object for the bad item, and exits `5`; a batch over 500 items, TTY stdin, or malformed JSONL exits `2` (`usage_error`) without loading any model.
3. **S-03 — D3 bucket cap allows vision + text buckets without thrashing and evicts after 5 idle minutes:** Under `D3DynamicBucketRuntime`, an image classification call keeps 1 vision bucket + 1 text bucket warm, loading a second text bucket evicts only an idle bucket (never an in-use bucket), and advancing the clock by 5 minutes unloads idle D3 buckets while keeping the listener healthy.
4. **S-04. Warm classification and fallback.** Mach XPC classifies single and batch items, reports loaded buckets through health, and enforces the image, byte, and text item limits. `MLBridge` chunks larger requests, uses one-shot `cobble-ml classify` without a listener, and surfaces `ml_version_mismatch` for a stale-commit listener.
5. **S-05 — Single-load `SigLIP 2` across multi-batch `cobble photos score`:** Scoring 70 synthetic **Media Assets** (3 batches of `<= 32`) spawns `cobble-ml score-photos --stream` exactly once, embeds the label set once, reuses the image tower across all 3 batches, removes each batch's `0700` temp directory before starting the next batch, and leaves zero `cobble-ml` child processes running on normal exit, error, or cancellation.
6. **S-06. Rerank preserves `score`.** If item B has a lower cosine `score` than item A but a higher Decision 3.0 mini `"yes"` probability, `cobble search "<query>" --rerank` emits item B first and preserves both `score` values.
7. **S-07. Rerank preserves the default order when the classifier is unavailable.** When D3 is uncached or exceeds the rerank deadline, the command exits 0, preserves order, omits `rerankScore`, and returns a top-level `warnings` entry.
8. **S-08. Documentation matches the runtime boundary.** ADR 0017 and the glossary describe the **Model Listener** and **Semantic Index**. The [search Shipped Skill](../../skills/search/SKILL.md) covers exact-word ranking, `--rerank`, `--jsonl`, and Apple winner-only classification.
