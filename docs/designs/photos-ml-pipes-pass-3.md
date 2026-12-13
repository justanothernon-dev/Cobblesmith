# Photos Batch Pipes, Per-Photo JSONL Edits, and Direct Photo Classification (Pass 3)

- **Status:** Superseded by docs/architecture.md, ADR 0007, and PR #63 / PR #67 (retired Photos SQLite-vs-PhotoKit bridge and updated enrichment queries).

## 1. Plain-English Overview

Today, Cobblesmith can find **Media Assets** by meaning (`cobble search --domain photos`), score them against custom labels (`cobble photos score`), and edit their metadata or **Album** membership (`cobble photos album add`, `cobble photos edit`). However, connecting those read/ML commands to Photos writes still requires manual glue:
1. `cobble photos album add`, `album remove`, and `edit` only accept positional **Media Asset** IDs on the command line, so you cannot pipe results directly from `cobble search` or `cobble photos score`.
2. `cobble photos edit` applies one shared set of flags (`--caption`, `--add-keyword`, `--rating`, `--favorite`, `--hidden`) to every passed ID, so an agent cannot apply different captions or keywords to 20 photos in one call.
3. `cobble classify` accepts a local `--image <path>`, not a **Media Asset** ID from the **Photo Library**, so judging a photo with `Decision 3.0 mini` requires manually exporting a preview first and cleaning up the temp file afterward.

**Dependency:** This design builds on Pass 2 ([semantic-index-pass-2.md](./semantic-index-pass-2.md)) for warm `/v1/classify` and batched `cobble-ml classify --jsonl`, and ships as a follow-up PR after Pass 2 merges.

Every write keeps `--dry-run` previews, nothing ever deletes **Media Assets**, and user **Albums** in Photos.app serve as the visual review step ([ADR 0007](../adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md)).

## 2. Scope and Non-Goals

### In Scope
1. **Batch ID input (`--stdin` / `--ids-from <path>`) on `cobble photos album add`, `cobble photos album remove`, and `cobble photos edit`:**
   - Read and validated strictly in the **caller CLI process** (never inside the **Permission Host**, so restricted **Scope Tokens** cannot read arbitrary files through the host's Full Disk Access).
   - Accept plain newline-separated IDs, a `cobble search` JSON page (auto-filtering to `domain == "photos"`), a `cobble photos query` JSON page (`id`), a `cobble photos score` JSON page (`mediaAssetId`), or `cobble classify --photo-id` JSON (`id`).
   - Canonicalize UUIDs (case-insensitive, stripping `/L0/001` suffix) for deduplication in first-seen order, with a `4 MiB` byte cap and a **500-ID** per-call cap.
2. **Per-photo batch metadata edits (`cobble photos edit --jsonl <path|->`):**
   - Read and validated in the **caller CLI process** (never inside the **Permission Host**).
   - Accept one JSON object per line with `id` and any subset of existing `cobble photos edit` fields (`caption`, `clearCaption`, `rating`, `favorite`, `hidden`, `creationDate`, `location`, `clearLocation`, `addKeywords`, `removeKeywords`, `clearKeywords`).
   - **Omitted key means unchanged.** Never clear a field unless its explicit `clear*` flag (or `rating: 0`) is set.
   - Support `--dry-run` returning before/after diffs for every item with zero writes.
   - **Failure model:** All-or-nothing **PhotoKit** commit (matching existing `PhotoKitMutationWriter` and `PhotosService+Writes.swift` — if any ID is missing or locked, zero writes apply and the command fails cleanly so the caller fixes the ID and re-runs).
3. **Direct photo classification (`cobble classify --photo-id <id>` repeatable or comma-separated):**
   - Enforce `photos:r` in `CommandScope` for both **Permission Host** and `--direct` runs (refusing ungranted **Scope Tokens** with `scope_denied`, exit `4`).
   - Export small JPEG previews (`--max-size`, default `512`, hard cap `1024`) in batches of `<= 32` into per-batch `0700` temp directories registered with `SmithSignalCleanup` (cleaned up on normal exit, error, Ctrl-C, or `SIGTERM`), classify via Pass 2's warm `/v1/classify` (or one-shot `cobble-ml classify --jsonl`), and return JSON items carrying `"id"` alongside `ClassifyResult` fields.
   - Strictly read-only: pipe matching IDs straight into `cobble photos album add "<Review Album>" --stdin --dry-run` (then without `--dry-run`) to visually sanity-check picks in Photos.app before editing.
4. **Schemas & Shipped Skills:** Validate `cobble schema photos.edit` and `cobble schema photos.album`, update `cobble schema classify`, `skills/photos/SKILL.md`, `skills/search/SKILL.md`, and `README.md`.

### Out of Scope (Non-Goals)
- Built-in contact-sheet image rendering inside `cobble` (rejected — user **Albums** in Photos.app are the visual review surface, avoiding extra image copies on disk).
- Deleting **Media Assets** headlessly (remains out of scope per ADR 0007; `hidden` is reversible).
- `--label` / `--min-score` filter flags on `album add` / `edit` (use `jq` when filtering `cobble photos score` output before piping, keeping write commands small).
- Changing `Decision 3.0 mini` or **Model Listener** internals (handled in Pass 2).

## 3. Architecture and Data Flow

```mermaid
flowchart LR
    Read["cobble search / photos score / classify --photo-id"]
    Pipe["Caller-Side Reader (--stdin, --ids-from, --jsonl)"]
    DryRun["--dry-run Before/After Preview"]
    Host["Permission Host (photos:rw Write Lane, PhotoKit)"]
    Album["User Album in Photos.app (visual sanity check)"]

    Read --> Pipe --> DryRun --> Host --> Album
```

### 3.1 Caller-Side Batch ID Input (`--stdin` and `--ids-from`)

- **Supported commands:** `cobble photos album add`, `cobble photos album remove`, and `cobble photos edit` (shared-flag mode).
- **Mutual exclusion & guardrails:**
  - Pass positional IDs OR `--stdin` OR `--ids-from <path>`, not combinations (`usage_error`, exit `2`).
  - Refuse interactive TTY stdin (`isatty(STDIN_FILENO) != 0`), enforce a `4 MiB` input byte cap, and reject piped error envelopes (`{"error":...}`) immediately (`usage_error`, exit `2`).
  - If a piped JSON page has a non-null `nextCursor`, emit a top-level `warnings` note reminding the caller that only one page was piped.
- **Auto-detected formats:**
  1. **Cobblesmith JSON page (`{"results":[...]}`):**
     - `cobble search`: keep only items with `domain == "photos"`, read `"id"`.
     - `cobble photos score`: read `"mediaAssetId"` (matching `PhotosScoreContract.swift`).
     - `cobble photos query` / `cobble classify --photo-id`: read `"id"`.
  2. **JSONL:** Each non-empty line starting with `{` is parsed with the same `"domain"` / `"mediaAssetId"` / `"id"` rules.
  3. **Plain text:** One **Media Asset** UUID or local identifier per line (trimmed, blank lines skipped).
- **Canonical deduplication & bounds:** Canonicalize IDs (uppercase UUID, stripping `/L0/001` suffix) so the same asset written two ways is counted once. Empty resolved list or `> 500` unique IDs exits `2` (`usage_error`) before contacting the **Permission Host**.

### 3.2 Per-Photo Batch Edits (`cobble photos edit --jsonl <path|->`)

- **Caller-side reading:** `--jsonl <path|->` is read and fully validated in the caller CLI process (never by the **Permission Host**), serialized into structured per-asset edit operations, and sent over the existing `photos:rw` **Permission Host** route.
- **Mutual exclusion:** `--jsonl` cannot be combined with positional IDs, `--stdin`, `--ids-from`, or shared edit flags (`--caption`, `--rating`, etc.) (`usage_error`, exit `2`).
- **Line schema (`PhotosBatchEditItem`):**
  ```json
  {"id":"ASSET-UUID-1","caption":"Receipt - Train ticket","addKeywords":["receipt","travel"],"rating":4,"favorite":true}
  ```
  - Allowed keys: `id` (required), `caption`, `clearCaption`, `rating` (`0...5`), `favorite`, `hidden`, `creationDate` (ISO-8601), `location` (`"lat,lon"`), `clearLocation`, `addKeywords`, `removeKeywords`, `clearKeywords`.
  - Unknown keys, invalid values (`rating: 7`), conflicting keys (`caption` + `clearCaption: true`), or duplicate canonical `id` lines fail pre-write (`usage_error`, exit `2`) naming the 1-based line number.
  - Omitted keys leave existing metadata untouched. Hard cap: `4 MiB` input and **500 lines** per call.
- **Execution:**
  - `--dry-run` resolves all targets read-only and returns per-item before/after diffs with zero writes.
  - Live execution runs inside the `photos` **Write Lane** via `PhotoKitMutationWriter` (all-or-nothing commit matching existing `cobble photos edit` — if any target is missing or locked, zero writes apply and the error names the failing ID).

### 3.3 Direct Photo Classification (`cobble classify --photo-id`)

- **Flags on `cobble classify`:**
  - Repeatable `--photo-id <id>` (also accepting comma-separated UUIDs, up to 500 unique canonical IDs), mutually exclusive with `--text`, `--text-file`, `--image`, and `--jsonl`.
  - Optional `--max-size <pixels>` (default `512`, hard cap `1024` so preview batches stay well below `/v1/classify`'s `16 MiB` limit).
- **Scope Enforcement & Privacy Boundary:**
  - Register `classify` with `--photo-id` in `CommandScope.swift` so both **Permission Host** (`CommandRoute.callerHandoff`) and `--direct` enforce `photos:r` (**Scope Token** denied -> `scope_denied`, exit `4`).
  - Export previews in batches of `<= 32` into per-batch `0700` temp directories registered with `SmithSignalCleanup` (removed in `defer` and on `SIGINT`/`SIGTERM`).
  - Send each batch to Pass 2's warm `/v1/classify` (or one-shot `cobble-ml classify --jsonl` fallback). If one photo ID is missing or fails to export, record an inline per-item `error` for that ID, continue the remaining IDs, and exit `5` (read-only batch partial failure per ADR 0012).
  - Each successful result item includes `"id": "<canonical-asset-id>"` alongside `ClassifyResult` fields, ready to pipe into `cobble photos album add "<Review Album>" --stdin --dry-run`.

## 4. Alternatives Considered

1. **Per-item PhotoKit commits with exit `5` on `photos edit --jsonl`:** Allows partial writes when one ID is stale, but requires splitting `PhotoKitMutationWriter` into per-asset transactions (slower and diverges from existing `cobble photos edit` / `album add`). *Rejected by author:* keep all-or-nothing commits matching existing `PhotoKitMutationWriter`.
2. **`--label` / `--min-score` filter flags inside `photos album add` and `edit`:** Duplicates `jq` filtering and widens write-command schemas. *Rejected:* keep write commands focused on IDs/edits and show the 1-line `jq` filter in `skills/photos/SKILL.md`.
3. **Built-in contact-sheet image generator in `cobble`:** Writes extra copies of user photos to disk and adds image-compositing code. *Rejected by author:* stage picks into a user **Album** in Photos.app (ADR 0007).
4. **Separate `--photo-id` and `--photo-ids` flags:** Overlapping surface. *Rejected:* one repeatable/comma-separated `--photo-id` flag handles single and multi-asset runs cleanly.

## 5. Risks & Mitigations

- **Scope Token file-read bypass via Permission Host:** If the host opened `--jsonl` or `--ids-from` paths, a scoped agent could read files outside its grant. *Mitigation:* Always read and parse `--stdin`, `--ids-from`, and `--jsonl` in the unprivileged caller CLI process before IPC.
- **Leftover `0700` preview files after Ctrl-C / crash:** `defer` alone does not run on `SIGINT`/`SIGTERM`. *Mitigation:* Register every batch temp directory with `SmithSignalCleanup` before exporting.
- **Unintended bulk metadata wipes:** A bug treating omitted JSONL keys as `nil`/clear would erase captions or keywords. *Mitigation:* Explicit `clear*` booleans, strict unknown-key rejection, and `--dry-run` before/after verification tests.
- **Oversized preview payloads hitting `/v1/classify` `16 MiB` cap:** Uncapped `--max-size` could blow past the listener body limit. *Mitigation:* Hard `--max-size` cap of `1024` + Pass 2 client-side request chunking.

## 6. Key Files Touched

- `Sources/CobblePhotos/PhotosBatchIDParser.swift` (new), `Sources/CobblePhotos/PhotosBatchEditParser.swift` (new), `Sources/CobblePhotos/PhotosService+Writes.swift`
- `Sources/cobble/PhotosBatchInput.swift` (new), `Sources/cobble/PhotosBatchEditInput.swift` (new), `Sources/cobble/PhotosWriteCommands.swift`, `Sources/cobble/CommandScope.swift`
- `Sources/cobble/ClassifyCommand.swift`, `Sources/cobble/MLBridge.swift`, `Sources/SmithMLContract/ClassifyContract.swift`, `Sources/SmithMLContract/ClassifyBatchContract.swift`
- `Sources/CobbleSchemas/SchemaDescriptors+PhotosAndTranscription.swift`
- `skills/photos/SKILL.md`, `skills/search/SKILL.md`, `README.md`

## 7. Numbered Acceptance Scenarios

1. **S-01 — `--stdin` piping from `cobble search` and `cobble photos score` into `album add`:** Piping a `cobble search` JSON page containing both `messages` and `photos` hits into `cobble photos album add "Review" --stdin --dry-run` filters to `photos` IDs, canonicalizes and deduplicates them in order, and previews additions without writing. Piping `cobble photos score` JSON extracts `mediaAssetId` cleanly, and a non-null `nextCursor` emits a top-level `warnings` note.
2. **S-02 — Caller-side `--stdin` / `--ids-from` validation and guardrails:** Combining positional IDs with `--stdin`, passing TTY stdin, piping an `{"error":...}` envelope, passing an empty list, or exceeding 500 unique canonical IDs or `4 MiB` exits `2` (`usage_error`) before contacting the **Permission Host**.
3. **S-03 — Per-photo `cobble photos edit --jsonl --dry-run` preserves omitted fields:** Feeding two JSONL lines (line 1 setting `caption` and `addKeywords`, line 2 setting `favorite: true` only) with `--dry-run` returns before/after diffs for both **Media Assets**, shows unchanged fields preserved on line 2, and performs zero **PhotoKit** writes.
4. **S-04 — Per-photo `cobble photos edit --jsonl` validation and all-or-nothing failure:** Unknown JSON keys, conflicting flags (`caption` + `clearCaption: true`), or duplicate canonical `id` rows exit `2` (`usage_error`) naming the 1-based line number with zero writes. When a target `id` is missing during live execution, the batch fails cleanly with zero partial writes.
5. **S-05 — `cobble classify --photo-id` enforces `photos:r`, cleans `0700` staging, and returns pipeable IDs:** Classifying two synthetic **Media Assets** enforces `photos:r` in both Permission Host and `--direct` modes (refusing ungranted **Scope Tokens** with `scope_denied`, exit `4`), caps `--max-size` at `1024`, cleans up `0700` preview folders on error and signal, returns `"id"` on each result item (exiting `5` with inline `error` if one ID is missing), and pipes directly into `cobble photos album add --stdin --dry-run`.
6. **S-06 — Schema contracts and Shipped Skills:** `cobble schema photos.edit`, `cobble schema photos.album`, and `cobble schema classify` validate cleanly (`CobbleSchemaContractTests`), and `skills/photos/SKILL.md` + `skills/search/SKILL.md` document the read -> classify/score -> **Album** review -> batch edit pipeline within token budgets.
