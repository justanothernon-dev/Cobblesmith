# Warm Batch ML, Built-In Search Reranking, and Better Querying (Pass 2)

## 1. Plain-English Overview

Cobblesmith already runs three on-device models inside `cobble-ml` (keeping zero ML or HTTP server code inside `cobble` or the **Permission Host**, per [ADR 0013](../adr/0013-opt-in-ml-runtime-outside-permission-host.md)):
- `EmbeddingGemma 2` stays warm on the **Model Listener** and powers fast meaning search across the **Semantic Index**.
- `Decision 3.0 mini` powers `cobble classify` (yes/no, multiple-choice, and rubric scoring on text or images).
- `SigLIP 2 Base-256` powers `cobble photos score` (zero-shot **Label Scores** on **Media Assets**).

Today, two bottlenecks make `Decision 3.0 mini` and `SigLIP 2` slow in real work, and one gap makes `cobble search` noisy on intent-heavy questions:
1. **Repeated cold loads:** `cobble classify` starts a brand-new `cobble-ml` process for every item (~8.4s measured cold load for `E256` on Apple Silicon). `cobble photos score` starts a brand-new `cobble-ml` process for every 32 **Media Assets**, discarding `SigLIP 2` after each group of 32.
2. **No warm cross-call reuse for `Decision 3.0 mini`:** `D3DynamicBucketRuntime` already unloads unused buckets after 5 idle minutes (`ml.d3BucketIdleTimeout`), but no background route keeps it alive between separate CLI calls.
3. **Fuzzy top hits on intent-heavy searches:** Pure vector search ranks surface matches (for example, an excited greeting about a ticket) above real answers to intent questions. Agents also need clearer query-writing guidance in `skills/search/SKILL.md`.

This design fixes all three while keeping zero plaintext in the **Semantic Index** and preserving [ADR 0012](../adr/0012-slim-single-json-output-contract.md) output compatibility.

## 2. Scope and Non-Goals

### In Scope
1. **Batch `cobble classify --jsonl` (one `cobble-ml` process per run):** Accept newline-delimited JSON items (file path or `-` for stdin), run all items in one process or warm listener session, and return per-item results in input order (exit `5` on partial failure).
2. **Warm `/v1/classify` on the Model Listener:** Serve single and batch `Decision 3.0 mini` classification over the existing loopback **Model Listener**, with an idle-bucket LRU cap (default: at most 1 vision bucket + 1 text bucket warm at once, never evicting an in-use bucket), 5-minute idle bucket eviction, `/health` `loadedModels` reporting, and automatic fallback to one-shot `cobble-ml classify` when no listener is running. Amend [ADR 0013](../adr/0013-opt-in-ml-runtime-outside-permission-host.md), [ADR 0012](../adr/0012-slim-single-json-output-contract.md), and [GLOSSARY.md](../../GLOSSARY.md) for `/v1/classify`, `rerankScore`, and batch classify results.
3. **Single-load `SigLIP 2` in `cobble photos score`:** Keep one `cobble-ml score-photos --stream` child process alive across every 32-photo preview batch in one `cobble photos score` command. Embed labels once with the 539 MB text tower, unload the text tower, and reuse the 176 MB image tower across all batches until stdin closes.
4. **Opt-in `cobble search --rerank`:** After vector search hydrates up to `min(max(limit * 3, 20), 50)` top candidates, send them in one batch to warm `/v1/classify` (`schema: noul`), keep vector `score` unchanged, attach an optional `rerankScore` field, and sort by `rerankScore`. If `Decision 3.0 mini` is uncached, errors out, or times out, return the un-reranked hits with a top-level `warnings` array entry (exit `0`).
5. **Better querying guidance in `skills/search/SKILL.md`:** Document concrete query patterns, `--since`/`--before` + `--domain` narrowing, and when to use plain `cobble search`, `--rerank`, or `cobble classify --jsonl`.

### Out of Scope (Non-Goals)
- **Hybrid Search** across **Mail** and **Notes** (deferred; only two domains have exact-word search engines today).
- Adding Apple **Notes** or **Phone** to the **Semantic Index** (deferred to a separate design).
- **Photos** `--stdin` / `edit --jsonl` pipes and `cobble classify --photo-id` (covered in [photos-ml-pipes-pass-3.md](./photos-ml-pipes-pass-3.md), which depends on Pass 2).
- Any change to the **Semantic Index** SQLite schema (`schemaVersion = "3"` stays untouched).

## 3. Architecture and Data Flow

```mermaid
flowchart LR
    CLI["cobble CLI (classify / search --rerank / photos score)"]
    Listener["Model Listener (/v1/classify, 1 vision + 1 text LRU, 5m idle)"]
    OneShot["cobble-ml one-shot (classify --jsonl / score-photos --stream)"]
    D3["D3DynamicBucketRuntime (.cpuAndGPU)"]
    SigLIP["SigLIP2CoreMLTowerLoader (text once -> image across batches)"]

    CLI -- "listener running (same commit)" --> Listener --> D3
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
  - Output schema (`ClassifyBatchResultItem`, published in `cobble schema classify`): Each element in `results` carries optional `id`, plus either the `ClassifyResult` fields or an inline `error: { code, message }`. One bad/unreadable item records its inline `error`, continues the rest, and exits `5` (per ADR 0012).
- **Single-load `SigLIP 2` in `cobble photos score`:**
  - Add a streaming subprocess helper (using `Foundation.Process` + `Pipe`, registered with `SmithSignalCleanup` so Ctrl-C / `SIGTERM` kills the child cleanly) for `cobble-ml score-photos --stream`.
  - Framing: `cobble` exports batch `N` (`<= 32` previews) into a `0700` temp directory, writes one newline-terminated JSON line (`{"inputs":[...]}`) to `cobble-ml`'s stdin, reads one newline-terminated JSON line (`{"results":[...]}` or `{"error":{...}}`) from stdout, removes batch `N`'s `0700` temp directory immediately, and proceeds to batch `N+1`.
  - Shutdown: `cobble` closes stdin (EOF) after the final batch and waits with a 5-second grace period before `SIGTERM`/`SIGKILL`; on any error or task cancellation, `defer` closes stdin and terminates the child so zero orphan `cobble-ml` processes survive.
  - Inside `cobble-ml`: `SigLIP2CoreMLTowerLoader` embeds all label prompts once with the 539 MB text tower, releases the text tower, loads the 176 MB image tower once, and keeps it loaded until stdin closes.

### 3.2 Warm `/v1/classify` on the Model Listener

- **Route & Security:** `POST /v1/classify` in `Sources/CobbleModelListener/ClassifyRoutes.swift`, protected by existing `ListenerSecurityMiddleware` (loopback `Host` validation + rejecting requests with an `Origin` header — matching `/v1/embeddings` and `/v1/audio/*`, with no separate bearer token).
- **Request Framing & Chunking:**
  - JSON body carries optional shared defaults (`schema`, `question`, `options`) and an `items` array (`text` or base64-encoded image bytes — never raw Apple container paths).
  - Dedicated `/v1/classify` body limit: `16 MiB` (returns `413` if exceeded). `CobbleModelListener` decodes image bytes in memory via `CGImageSourceCreateWithData` (`ImageIO`) without writing temp files.
  - Client-side chunking: `MLBridge` automatically splits large image batches into `<= 16` images / `<= 12 MiB` per HTTP request so a 500-photo batch never trips the `16 MiB` body cap.
- **D3 Bucket Memory Policy:**
  - `D3MiniClassifier` runs the vision bucket and text bucket sequentially on image calls (`D3MiniClassifier.swift:61-84`), so keeping **1 vision bucket + 1 text bucket** warm avoids reloading on every photo without holding all 6 buckets (~7.9 GB+ on disk).
  - `D3DynamicBucketRuntime` tracks in-use counts per bucket and enforces a slot/byte policy (default: at most **1 idle vision bucket + 1 idle text bucket**, configurable via `ml.d3MaxIdleBuckets` or `ml.d3MaxResidentBytes`), never evicting a bucket currently in use.
  - **Idle eviction:** A periodic check in `ModelListenerServer` runs `evictExpiredBuckets()` every 30 seconds so idle D3 buckets unload after **5 minutes** (`ml.d3BucketIdleTimeout`, default `300s`) even while `EmbeddingGemma 2` keeps the listener process alive for its 15-minute idle exit.
- **Observability:** `GET /health` reports each loaded D3 bucket in `loadedModels` with `computeUnits: "cpuAndGPU"` and accurate `idleSeconds`.
- **Fallback Rules:** `ModelListenerClient.verified` already enforces commit matching (`ml_version_mismatch` when an older listener is running) and returns `nil` when no listener is installed or running. When `verified` returns `nil`, `MLBridge` falls back transparently to one-shot `cobble-ml classify` (with `--jsonl` for batches); version mismatches surface clearly instead of silently hiding stale binaries.

### 3.3 Opt-In `cobble search --rerank` and Better Querying

- **CLI Flag:** `cobble search "<query>" --rerank` (default `false` so normal search stays ~100ms).
- **Candidate Window:** Fetch and hydrate up to `min(max(limit * 3, 20), 50)` top vector hits under the caller's exact **Scope Token** and `--since`/`--before` filters.
- **Prompt & Token Budget:** Send one batched `noul` (yes/no) request via `/v1/classify` (or one-shot `cobble-ml classify --jsonl` when the listener is not running), asking whether each candidate's concise hydrated summary directly answers `<query>`. Truncate each candidate snippet to `<= 2,400` characters (~600 tokens) so every item stays comfortably inside D3's 1,536-token limit.
- **Output Contract (ADR 0012):**
  - Keep `score` unchanged as the vector cosine similarity (`0.0...1.0`).
  - Add optional `rerankScore: Double?` (the `"yes"` probability) to `SearchResultItem` (`Sources/SmithMLContract/SearchContract.swift`) and `cobble schema search`.
  - When reranking succeeds, sort by `rerankScore` descending (tie-breaking by `score` descending) and truncate to `--limit`.
- **Failure & Timeout Behavior:** Apply a 30-second rerank deadline (`ml.searchRerankTimeoutSeconds`). If `Decision 3.0 mini` is uncached, errors out, or times out, return the hydrated vector-ordered hits (`rerankScore` omitted), exit `0`, and append a plain-English entry to top-level `warnings: [String]` (matching ADR 0012's `warnings` array).
- **Querying Guidance (`skills/search/SKILL.md`):** Add a concise "Writing high-signal queries" section covering concrete phrasing, `--since`/`--before` + `--domain` narrowing, and when to use `--rerank` vs. `cobble classify --jsonl`.

## 4. Alternatives Considered

1. **Process-per-batch only (no `/v1/classify` on Model Listener):** Simpler and avoids an ADR 0013 amendment, but every separate single `cobble classify` or `--rerank` call pays an 8.4s cold load. *Rejected by author:* cross-call warmth on the **Model Listener** is worth the small route addition when bounded by 5-minute idle eviction.
2. **One warm D3 bucket with evict-on-switch:** Forces two cold loads on every image classification (vision bucket then text bucket) and thrashes mixed-length batches. *Rejected:* allow 1 vision bucket + 1 text bucket warm with 5-minute idle eviction.
3. **Drop `--rerank` in favor of two-step `search` + `classify --jsonl`:** Keeps `cobble search` decoupled from D3, but requires two commands every time an owner or agent wants intent-accurate ranking. *Rejected by author:* opt-in `--rerank` gives one-command accuracy while `skills/search/SKILL.md` teaches both better queries and batch `classify`.
4. **Hybrid Search across Mail and Notes:** Only Mail and Notes have exact-word search engines today, and both can be stale. *Deferred by author.*

## 5. Risks & Mitigations

- **Memory pressure on 16 GB Macs:** One D3 text bucket (~3.3 GB) + embeddings (~1.2 GB) + one vision bucket can approach ~7–8 GB while warm. *Mitigation:* 1 vision + 1 text idle cap, 5-minute automatic idle eviction (`evictExpiredBuckets()` every 30s), and opt-in `--rerank` (default off).
- **Email/Message text crossing to the Model Listener:** `--rerank` sends concise hydrated text snippets to localhost `/v1/classify`. *Mitigation:* Loopback-only binding + `ListenerSecurityMiddleware` (no `Origin` header, `Host` check), zero persistence or logging of request bodies, matching `/v1/embeddings`'s ADR 0013 boundary.
- **Orphan `cobble-ml` child processes on `photos score --stream`:** A crash or Ctrl-C mid-batch could leave a child holding GPU memory. *Mitigation:* `SmithSignalCleanup` registration + `defer` EOF/SIGTERM/SIGKILL shutdown + immediate `0700` temp directory removal per batch.
- **Slow rerank stalling search:** A cold D3 load plus 50 candidates could take >15s. *Mitigation:* 30-second deadline with graceful fallback to vector order + top-level `warnings` entry.

## 6. Key Files Touched

- `Sources/SmithMLContract/ClassifyContract.swift`, `Sources/SmithMLContract/SearchContract.swift`, `Sources/SmithMLContract/PhotosScoreContract.swift`, `Sources/SmithMLContract/ModelListenerClient.swift`
- `Sources/CobbleMLModels/D3/D3DynamicBucketClassifier.swift`, `Sources/CobbleMLModels/SigLIP2/SigLIP2CoreMLTowerLoader.swift`
- `Sources/CobbleModelListener/ClassifyRoutes.swift` (new), `Sources/CobbleModelListener/ModelListenerServer.swift`, `Sources/CobbleModelListener/EmbeddingsRoutes.swift`
- `Sources/cobble-ml/ClassifyMLCommand.swift`, `Sources/cobble-ml/ScorePhotosMLCommand.swift`, `Sources/cobble-ml/ServeMLCommand.swift`
- `Sources/cobble/ClassifyCommand.swift`, `Sources/cobble/MLBridge.swift`, `Sources/cobble/PhotosScoreCommand.swift`, `Sources/cobble/SearchCommand.swift`, `Sources/cobble/SchemaDescriptors+PhotosAndTranscription.swift`
- `docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md`, `docs/adr/0012-slim-single-json-output-contract.md`, `GLOSSARY.md`, `skills/search/SKILL.md`, `README.md`

## 7. Numbered Acceptance Scenarios

1. **S-01 — Batch `cobble classify --jsonl` runs in one process and preserves order:** Feeding 10 JSONL items (mixed lengths, with IDs) into `cobble classify --jsonl - --schema noul --question "..."` loads each needed D3 bucket at most once, returns 10 results in original input order with matching `id` fields, and exits `0`.
2. **S-02 — Batch `cobble classify --jsonl` partial failure and input limits:** A batch containing one unreadable `imagePath` alongside valid text items returns valid results for the good items, an inline `error` object for the bad item, and exits `5`; a batch over 500 items, TTY stdin, or malformed JSONL exits `2` (`usage_error`) without loading any model.
3. **S-03 — D3 bucket cap allows vision + text buckets without thrashing and evicts after 5 idle minutes:** Under `D3DynamicBucketRuntime`, an image classification call keeps 1 vision bucket + 1 text bucket warm, loading a second text bucket evicts only an idle bucket (never an in-use bucket), and advancing the clock by 5 minutes unloads idle D3 buckets while keeping the listener healthy.
4. **S-04 — Warm `/v1/classify` on Model Listener, `/health` reporting, chunking, and fallback:** `POST /v1/classify` on `ModelListenerServer` classifies single and batch items (decoding base64 image bytes in memory), reports loaded D3 buckets with `computeUnits: "cpuAndGPU"` and `idleSeconds` in `GET /health`, enforces the `16 MiB` body cap (`413`), and rejects non-loopback or `Origin`-bearing requests via `ListenerSecurityMiddleware`. `MLBridge` chunks >16 image items across requests, falls back to one-shot `cobble-ml classify` when no listener is running, and surfaces `ml_version_mismatch` when a stale-commit listener is running.
5. **S-05 — Single-load `SigLIP 2` across multi-batch `cobble photos score`:** Scoring 70 synthetic **Media Assets** (3 batches of `<= 32`) spawns `cobble-ml score-photos --stream` exactly once, embeds the label set once, reuses the image tower across all 3 batches, removes each batch's `0700` temp directory before starting the next batch, and leaves zero `cobble-ml` child processes running on normal exit, error, or cancellation.
6. **S-06 — Opt-in `cobble search --rerank` preserves `score` and reorders by `rerankScore`:** Given hydrated vector hits where item B has a lower vector `score` (`0.68`) than item A (`0.78`) but a higher `Decision 3.0 mini` `"yes"` probability (`0.91` vs `0.12`), `cobble search "<query>" --rerank` returns item B first, preserves each item's original `score`, populates `rerankScore`, and validates against `cobble schema search`.
7. **S-07 — `cobble search --rerank` degrades cleanly when D3 is uncached or times out:** When the classifier stub reports an uncached model error or exceeds the rerank deadline, `cobble search "<query>" --rerank` exits `0`, returns the hydrated vector-ordered hits with `rerankScore` omitted, and emits a top-level `warnings` array entry.
8. **S-08 — Boundary, ADR 0013, Glossary, and `skills/search/SKILL.md` alignment:** `cobble` links zero ML or HTTP server libraries (`CobbleMLBoundaryTests`), ADR 0013, ADR 0012, and `GLOSSARY.md` reflect `/v1/classify` and `rerankScore`, and `skills/search/SKILL.md` documents `--rerank`, `--jsonl`, and query-writing patterns within token budgets.
