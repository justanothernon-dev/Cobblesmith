---
status: accepted
---

# Slim one-item-per-line single-JSON output contract and unified `--view`

Earlier `cobble` commands emitted a single-line `{"meta":{...},"results":[...]}` document on `stdout` using six domain-specific `*Meta` types, global key-name compaction (`SmithJSONModel.preservedFalseKeys`), and four overlapping verbosity flags (`--full`, `--notes`, `--full-notes`, `--participants`). Single-line responses broke completely under tail truncation, repeated diagnostic `command`/`version`/`commit` keys on every healthy call, leaked keep-false rules across unrelated structs (such as emitting `"dryRun":false` on reads), wrapped true singletons like `doctor`, `authorize`, and `stop-host` inside `results: [{...}]`, and diverged on exit codes (`0`, `1`, `5`) between read coverage warnings and batch partial failures.

Cobblesmith adopts a single rendering boundary (`SmithRenderer`) and unified outcome model (`SmithOutcome` + `SmithPage`) across all one-shot CLI commands:

![Cobblesmith single-JSON output contract and SmithRenderer channel routing](../diagrams/cli-output-contract.svg)

1. **One-item-per-line single JSON on `stdout` (lists, lookups, writes):** Line 1 opens `{`, emits any non-default `SmithOutcome` (`nextCursor`, `warnings`, `total`, `dryRun`) and domain extra keys in alphabetical order, and ends with `"results":[`. Lines 2..N+1 emit one minified sorted-key JSON item per line, followed by `]}\n`. Empty results collapse to `{"results":[]}\n` (or `{<line-1-keys>,"results":[]}\n`). `stderr` stays empty.
2. **Flat singletons and fatal error identity:** True singletons (`doctor`, `authorize`, and `stop-host`) render as flat minified sorted-key JSON objects without a `results` wrapper and never declare a top-level `"error"` key. Fatal errors render as `{"error":{...}}\n` with build `version` and `commit` populated on the top-level fatal payload (omitted from inline per-item errors and successful list/lookup/write responses).
3. **Foundation-native compaction:** Direct `JSONEncoder` encoding (`.iso8601`, `[.sortedKeys, .withoutEscapingSlashes]`) replaces global `JSONSerialization` tree compaction. Omit-when-false flags are modeled as `Bool?` (`nil` when false), while meaningful falses stay non-optional `Bool` so `false` is emitted natively without global key-name leakage.
4. **Unified detail axis (`--view summary|full`):** Global `--full` is removed and per-domain detail flags fold into `--view full`. Each command defines its own `defaultView` (`.summary` for lists and `doctor`, `.full` for lookups). `cobble schema <target> [--view summary|full]` emits matching Draft 2020-12 schemas.
5. **Single exit-code owner (`SmithPage.resolvedExitCode`):** Clean reads and read coverage gaps exit `0` (with `warnings` and domain coverage keys on line 1); batch partial failures and **Uncertain Writes** exit `5` with per-item **Write Receipts** or inline errors inside `results`.

## Considered Options

- **One-item-per-line single JSON + flat singletons + Foundation-native `JSONEncoder` + `--view summary|full` (chosen):** Keeps every response a single valid JSON document for `jq` and `json.loads` while preserving line-1 signals and complete leading items under tail truncation, eliminates global compaction leaks, unifies exit-code semantics, and shrinks default payloads by 30–65% across domains.
- **Minimal `{meta, results}` cleanup (strip build fields, add newlines):** Rejected because it leaves six divergent `*Meta` structs, global `preservedFalseKeys` leakage, conflicting exit codes, and the largest per-item token drivers intact.
- **JSONL default with `[cobble]` `stderr` trailers:** Rejected because one-shot commands are already buffered in the Permission Host (yielding no streaming benefit), runners that drop `stderr` on exit `0` silently lose pagination and coverage warnings, `2>&1` breaks `jq`, and Draft 2020-12 JSON Schema cannot describe out-of-band `stderr` lines.
- **`--compact` TSV mode, `--pretty` human view, or `isatty(stdout)` auto-switching:** Rejected because TSV fits nested structures poorly and TTY auto-switching breaks agents running inside PTYs.
- **Free-form `--fields` projection and retaining `--full`:** Rejected because nested models turn `--fields` into a custom path language duplicating `jq`, and native `Bool?` omission with explicit `cobble schema` defaults makes `--full` redundant.

## Consequences

- Supersedes the `{meta, results}` envelope and `--full` flag clauses of [ADR 0004](0004-on-demand-permission-host-and-cli-contract.md) while keeping the Permission Host, **Write Lanes**, **Scope Tokens**, and Draft 2020-12 `cobble schema` architecture intact.
- `cobble doctor` defaults to `summary` (keeping `version`, `commit`, `healthy`, permissions, remediations, and diagnostics) and reveals `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, and `bundledSkills` under `--view full`.
- `cobble authorize` emits flat `{manualSteps?, newlyGranted?, ok, permissions, prompted?}` while preserving all nine distinct macOS TCC states (`granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, `unknown`).
- Scripts branching on exit `5` inspect the root JSON key: `"error"` indicates a fatal abort, while `"results"` indicates a batch partial failure with per-item **Write Receipts**.
- Legacy `SmithMeta`, `SmithEnvelope`, `SmithResponseEnvelope`, and `SmithJSONModel` global tree compaction have been deleted across all modules and tests.

## Changelog

- 2026-12-07: [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md) extends "True singletons (`doctor`, `authorize`, `stop-host`, and `mail index status|sync|rebuild`) render as flat minified sorted-key JSON objects without a `results` wrapper" to `cobble-ml status`, `cobble ml status|warm|prune`, `cobble ml listener install|uninstall|status`, and `cobble search index status|sync|rebuild`. `cobble doctor` gains a top-level `ml` object in both views.
- 2026-12-07: `cobble search` ships as a one-item-per-line list of `{domain, account?, id, score, item}`, and `cobble search index status|sync|rebuild` ship as flat singletons carrying `present`, `path`, `vectorSpaceId`, `syncedAt`, `domainCounts`, `totalVectors`, `stale`, and `warning`.
- 2026-12-07: [ADR 0014](0014-split-notes-between-sqlite-reads-and-public-notes-writes.md) adds the Apple Notes domain (`SmithVision`, `CNotesScriptingBridge`, and `CobbleNotes`, with `allowDirect: false`, the `notes` **Write Lane**, and the `notesAutomation` probe), replacing standalone `apple-notes-mcp`, and adds `cobble notes shortcuts status|install|uninstall` to the flat singletons.
- 2026-12-07: Recorded the `cobble calls list|get` schemas (`calls.list`, `calls.get`; summary items reject full-only fields) and `PhoneOutcomeExtras`, whose line-1 `syncedAt` plus warning appear only when the local Call History store is stale (`>24h`).
- 2026-12-07: Recorded the `cobble voicemail list|search|get|transcript` schemas (`voicemail.list`, `voicemail.search`, `voicemail.get`, `voicemail.transcript`; summary items reject full-only fields) and the `voicemail` property of the `doctor` schema. `PhoneOutcomeExtras` gains line-1 `stoppedEarly`, present only when a `voicemail search` scan budget stops early alongside a resumable `nextCursor`, and transcripts carry `source: "apple_voicemail"`.
- 2026-12-07: Recorded the `voicemail.export` (`{id, saved, bytes, mimeType?, fileType}`) and `voicemail.stage` schemas and added optional `voicemailId` to `transcribe` items emitted by `cobble transcribe --voicemail <id>`.
- 2026-12-08: `cobble search --rerank` adds optional `rerankScore` (the classifier's "yes" probability) to search items and orders them by it, leaving `score` as the vector similarity. A classifier that is uncached, fails, or passes `ml.searchRerankTimeoutSeconds` is a read coverage gap: exit `0`, vector order, no `rerankScore`, and a line-1 `warnings` entry. `cobble classify --jsonl` emits per-item batch results (`id` plus either answer fields or inline `error`, exit `5` on partial failure). `cobble schema search` and `cobble schema classify` document both.
- 2026-12-08: Messages `summary` attachments now carry `path` when the file is on disk, so agents can open a photo or voice note without `--view full`; `mime` and `fileSize` stay full-only. On `owe`, `unread` and `recent`, `latestMessageId` is now present even when the context window holds no Turns. Neither change alters any other summary field.
- 2026-12-09: [ADR 0018](0018-core-pruning-schema-scope-retirement-and-hardened-host.md) removes `cobble schema` (including `--list` and `--view`), so Swift `Codable` types are the only description of each output shape. Calendar **Write Receipts** add flat `id`, `title`, and optional `occurrenceDate` and use the exclusive next-midnight all-day `end`; `PhoneOutcomeExtras.syncedAt` becomes `storeModifiedAt`.
- 2026-12-09. Retired the `mail index` commands and removed them from the flat singleton list.
