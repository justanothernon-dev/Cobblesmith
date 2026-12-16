# Cobblesmith CLI Output Contract Redesign

- **Author:** justanothernon-dev
- **Status:** Superseded by docs/architecture.md, ADR 0012, and ADR 0018 (PRs #59-#67 retired CobbleSchemas, Scope Tokens, and --dry-run).
- **Date:** 2026-12-05

--------------------------------------------------------------------------------

## Current ML commands and output

The list, singleton, and error envelopes below also apply to ML commands. [ADR 0017](../adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md) records the Mach XPC cutover and Apple system engines. [ADR 0018](../adr/0018-core-pruning-schema-scope-retirement-and-hardened-host.md) retires `cobble schema` and Scope Tokens. Swift `Codable` types and acceptance tests of real JSON output now define the result shape.

- `cobble-ml status`, `cobble ml status`, `cobble ml warm|prune`, `cobble ml listener install|uninstall|status`, and `cobble search index status|sync|rebuild` return flat objects. `cobble doctor` includes `ml.listener` when a job file is present. It uses `launchctl print` and only requests Mach XPC health for a job reporting a PID. An ad-hoc listener install returns `listener_signing_required`.
- `cobble transcribe --engine apple --language <bcp47>` uses the Apple OS Speech engine and retains the standard `results` envelope. `--language` with `--engine fluid` is a usage error. `cobble speak` uses `phonon31m` (`en_us_Miles` default, optional `--voice` and `--temperature`) via `cobble-ml` with `MLAudioTTS`. Both `--model` and `--kokoro-folded` are retired as usage errors and legacy config files containing the folded-generator key still load.
- `cobble classify --engine apple` returns `winner` and `engine: "apple"` in each successful item, omitting `probability`, `probabilities`, `bucket`, and `modelRevision`. The default Decision 3.0 mini still returns its probabilities and metadata. Single and batch commands use `results`. Batch failures retain input order, add an inline `error` to failed items, and exit 5 on partial failure.
- `cobble search` uses the Schema v4 **Semantic Index** to combine exact-word and meaning ranks. `score` remains cosine similarity. `--rerank` adds optional `rerankScore` using Decision 3.0 mini. If reranking fails, results keep their original order and include `warnings`.

The original rollout design follows.

## Overview

Cobblesmith (`cobble`) is an agent-first, Swift-first macOS CLI that reads and mutates Apple apps (**Messages**, **Mail**, **Calendar**, **Contacts**, **Reminders**, **Photos**, and **Voice Memos** / local transcription) through an on-demand signed **Permission Host** (`Cobblesmith.app`). Today, every `cobble` command writes a single-line minified `{"meta":{...},"results":[...]}` document on `stdout` (or `{"error":{...}}` on failure), as defined in [ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md).

This design replaces that output contract across `SmithCore`, all seven Apple app domains (including `cobble messages watch`), `doctor`, `authorize`, `stop-host`, `cobble schema`, and all eight **Shipped Skills**. The redesign reduces output byte counts and removes redundant structure through four changes:

1. Switching default list, lookup, and write output to a **single JSON document laid out one item per line**, with actionable run-level fields (`nextCursor`, `warnings`, `total`, `dryRun`, and domain-specific non-default extras) on line 1 before `"results":[` and omitted when default—and unwrapping only the six true singletons (`doctor`, `authorize`, `stop-host`, `mail index status`, `mail index sync`, `mail index rebuild`).
2. Replacing six inconsistent domain `*Meta` structs and global key-name compaction with one shared outcome type (`SmithOutcome`), one renderer (`SmithRenderer`), Apple Foundation's native `JSONEncoder` optional-omission behavior, one missing-key rule ("missing boolean means `false`; missing array means `[]`; missing optional field means `nil`"), and one exit-code split between batch partial failures (`5`) and read coverage gaps (`0` with `warnings` on line 1).
3. Reducing default list payloads across all seven domains through one unified detail axis (`--view summary|full`, removing `--full` and folding per-domain detail flags into `--view full`) so agents can read and act in one turn without extra lookup calls.
4. Adding default `--limit 25` bounds (with `--all` override) to currently unbounded `mail search`, `mail threads`, and `memos list`/`search` reads.

## The Problem

Inspecting live `cobble` outputs and the six domain metadata types in `Sources/` identified four structural problems for AI agents and scripts:

1. **Single-line output breaks completely under tail truncation.** Every list command emits its entire response on one line (roughly 4 KB at `--limit 5` and 20 KB or more at `--limit 25`). When a shell harness truncates long lines or clips output by byte length, the entire single line loses its ending and cannot be parsed or read cleanly. Moving run-level metadata to `stderr` in a JSONL stream introduces worse failure modes: `2>&1` merges break `jq`, runners that drop `stderr` on exit `0` silently discard `nextCursor` and **Calendar** coverage warnings, and JSON Schema Draft 2020-12 cannot describe out-of-band `stderr` lines.
2. **Every successful call repeats diagnostic fields, and keep-`false` lists leak globally.** All six `*Meta` structs emit `command`, `version`, and `commit` on every call, even though build identity belongs in `doctor`, `cobble --version`, and fatal `{error}` responses. `SmithEnvelope` merges `Meta` and `Item` `preservedFalseKeys` and applies them by bare key name across the entire JSON tree (`SmithJSON.compactValue`). Keeping `dryRun` on `PhotosMeta` therefore emits `"dryRun":false` on every Photos read, keeping `calendarsSkipped` in `CalendarEventSummary.preservedEmptyArrayKeys` emits `"calendarsSkipped":[]` on every Calendar read, and fields holding assumed normal values (`contactsAccess: "granted"`, `complete: true`, `fidelity: "sqlite_full"`, `isSystemLibrary: true`, `truncated: false`) add bytes to every response.
3. **List schemas force extra lookups and unnecessary tokens.**
   - In `cobble messages owe`, group **Conversations** list every silent member (for example, 26 participants when only 2 spoke), force callers to map raw **Handles** on **Turns** back to participant names, duplicate timestamps at both **Turn** and **Message** levels, emit separate per-person **Reaction** objects, and include full local attachment paths.
   - In `cobble mail search`, every **Email** includes long RFC **Message-ID** headers, un-capped `summary` text from Apple Mail's SQLite `Envelope Index` database, and four separate SQLite timestamps plus `storeVersion` in `indexFreshness`.
   - Six single-object commands (`doctor`, `authorize`, `stop-host`, `mail index status|sync|rebuild`) wrap one object inside `{"meta":{...},"results":[{...}]}`, and `cobble doctor` prints roughly 20 KB by default because it always emits full entitlement maps and bundled skill inventories.
4. **Metadata semantics, detail flags, and exit codes diverge across domains.** Partial or degraded results are currently reported four ways (`partial`/`partialFailure` in `SmithMeta` and `RemindersMeta`, `complete`/`partial` in `CalendarMeta`, `total`/`truncated` in `ContactsMeta`, `total` only in `PhotosMeta`), `MailResponseMeta` omits `nextCursor` and `warnings`, 13 paths in `Sources/cobble/` bypass `CommandRoute.render()`/`response()`, four overlapping detail flags (`--full`, `--notes`, `--full-notes`, `--participants`) govern verbosity, and exit codes conflict across domains (`CommandRoute.response` for `transcribe` and Reminders batch writes exit `1`, Calendar and Messages reads exit `5` on coverage warnings, and Reminders reads exit `0` on `partial: true`).

## Goals

- **Measurable UTF-8 byte reduction without losing actionable signals:** Capture baseline UTF-8 byte counts on deterministic, public-safe golden fixtures in `Tests/CobbleSchemaContractTests/Fixtures/` and enforce minimum post-cutover byte reductions:
  - `messages owe` (untitled 26-person group, 2 speakers, 3 identical reactions): **≥ 65%** reduction.
  - `reminders today` (open reminders with notes and empty subtasks): **≥ 50%** reduction.
  - `doctor` (default `summary` view): **≥ 50%** reduction.
  - `mail search` (unread list including an 850-character summary): **≥ 45%** reduction.
  - `authorize`: **≥ 40%** reduction.
  - `calendar week`: **≥ 30%** reduction.
  - `photos query`: **≥ 30%** reduction.
- **One-item-per-line single-JSON contract on `stdout`:** Render every list, lookup, and write response as one valid JSON document on `stdout` with non-default outcome/domain keys in sorted order and `"results":[` last on line 1, one minified JSON item per line, and `]}`. Collapse to `{"results":[...]}` when no line-1 keys apply and `{"results":[]}` when empty. Emit zero run-level metadata on `stderr`.
- **Consistent command-kind shape rules:** Print only the six true singletons (`doctor`, `authorize`, `stop-host`, `mail index status`, `mail index sync`, `mail index rebuild`) as flat JSON objects without `results` wrapping. Keep every lookup (`get`, `messages thread`, `memos transcript`), list, and write returning `results`.
- **Unified outcome core, Foundation-native compaction, and exit-code split:** Replace all six `*Meta` structs and global `JSONSerialization` compaction with `SmithOutcome`, `SmithRenderer`, native `JSONEncoder` `Bool?` omission (removing `SmithJSONModel.preservedFalseKeys` and global tree walks), and one documented missing-key rule in `CODING_STANDARDS.md`. Enforce one exit-code rule everywhere: read coverage gaps exit `0` with `warnings` and domain keys on line 1; batch partial failures (item failures or **Uncertain Writes**—writes that reached an Apple app whose final state could not be verified) exit `5` with per-item **Write Receipts** (structured per-item evidence) or inline errors in `results`.
- **One unified detail axis (`--view summary|full`):** Remove `--full` and fold per-domain detail flags (`--notes`, `--full-notes`, `--participants`) into `--view full` (preserving `--words` on `transcribe` because word-level alignment changes audio processing). Keep default `summary` outputs self-contained for one-turn agent actions across all seven domains (updating `messages watch` in the same release with an [ADR 0005](../adr/0005-the-consumer-owns-watch-state.md) changelog entry and preserving `account` on every **Email** per [ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)).
- **Bounded default page sizes:** Add default `--limit 25` (with `--all` override) to `mail search`, `mail threads`, `memos list`, and `memos search`.
- **Contracts, skills, and documentation updated in lockstep:** Extend `cobble schema` contract tests from 4 commands (3 in `Tests/CobbleSchemaContractTests/SchemaContractTests.swift` and 1 in `Tests/CobbleContactsTests/ContactsSchemaContractTests.swift`) to representative fixtures for every command kind across all seven domains, update all eight **Shipped Skills** in their owning domain PRs, add ADR 0012 superseding ADR 0004's output clause, add changelog entries to ADR 0005 and ADR 0011, and create root `CHANGELOG.md` documenting the `0.1.0` cutover.

## Non-Goals

- **`--compact` TSV mode:** Excluded as a third output format that fits nested domains (**Turns** / **Messages**, **Reminders** / **Subtasks**) poorly.
- **`--pretty` human-formatted output:** Deferred to a later change.
- **`isatty(stdout)` auto-formatting:** Excluded because agents often run commands inside PTYs; output format must never change based on TTY detection.
- **Out-of-band `stderr` metadata (`[cobble] ...` trailers) and JSONL as default:** Excluded in favor of one-item-per-line single JSON on `stdout` (any future opt-in `--jsonl` is deferred until measured demand exists, and would use typed in-band lines matching `messages watch`).
- **Free-form `--fields` column projection:** Deferred until measured demand shows a gap that `--view summary|full` and `jq` do not cover.
- **Multi-ID `get` read batching:** Deferred to its own follow-up design document so this output-contract migration stays bounded and addresses cross-account Mail **Scope Token** isolation (preventing out-of-scope existence probing) and mixed item/error union schemas in dedicated scope.
- **Mac OS Roman / emoji encoding diagnostics:** Excluded from this design.
- **One-release backward-compatibility switch (`--contract v1` or environment variable):** Excluded in favor of a direct `0.1.0` cutover documented in `CHANGELOG.md`.
- **Net-new domain triage, reply, or fetch commands:** Excluded to preserve [ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)'s phased Mail write roadmap and keep this redesign focused on the output contract.

## Critical User Journeys (CUJs)

### CUJ 1: Agent triages unanswered Messages and replies or reacts in one turn

- **Given**: The user has 10 unanswered **Conversations** in Apple Messages, including an untitled 26-person group **Conversation** where 2 members spoke and 3 people added a 😂 **Reaction**.
- **When**: An agent runs `cobble messages owe --limit 10`.
- **Then**: `stdout` contains one valid JSON document with `{"results":[` on line 1 and one minified **Conversation** per line; `stderr` is empty. The 26-person group reports `"participantCount":26` (including self), carries a computed `label` without fabricating a `title`, places `"from":{"handle":"+15550100","name":"Jordan"}` directly on each **Turn**, groups **Reactions** as `[{"count":3,"emoji":"😂","senders":[...]}]`, omits the duplicate **Turn**-level timestamp, and retains `latestMessageId` so the agent can immediately run `cobble messages reply`, `react`, or `--expect-latest` without calling `cobble messages thread` first.

### CUJ 2: Agent searches Emails across isolated Mail Accounts with bounded defaults

- **Given**: A **Scope Token** (an opaque `cbl_`-prefixed credential in `COBBLE_SCOPE_TOKEN` restricting access to declared domains and accounts) grants read access to the `personal` **Mail Account**, which has 40 unread **Emails**, including one with an 850-character `Envelope Index` summary.
- **When**: An agent runs `cobble mail search --account personal "is:unread"`.
- **Then**: `stdout` returns at most 25 **Emails** by default (overridable via `--limit` or `--all`), one minified **Email** per line, with empty `stderr`. Every **Email** retains `"account":"personal"` (satisfying ADR 0011), omits `internetMessageId` and false `read`/`flagged` keys (emitting `"unread":true` and `"flagged":true` only when true), truncates the 850-character `summary` to 160 characters with `"summaryTruncated":true`, and omits build `version`/`commit`/`command` fields. Passing `--view full` or calling `cobble mail get V10:401` returns `internetMessageId` and full content.

### CUJ 3: Agent distinguishes read coverage gaps from batch partial failures

- **Given**: One of the user's five **Calendars** fails to load during a schedule check, and separately an agent runs `cobble reminders complete id1 id2 id3` where `id2` ends as an **Uncertain Write**.
- **When**: The agent runs `cobble calendar week` and later runs `cobble reminders complete id1 id2 id3`.
- **Then**: `cobble calendar week` exits `0` with `calendarsSkipped`, `calendarsRead`, and `warnings` on line 1 before `"results":[`, signaling which **Calendar** was missed before the agent treats any open slot as free. `cobble reminders complete id1 id2 id3` exits `5` with `"results":[...]` containing per-item **Write Receipts** identifying `id2`'s uncertain state (distinguishable from a fatal error on exit `5` because the root object has `"results"` rather than `"error"`).

### CUJ 4: Agent inspects host health and privacy permissions from flat singleton output

- **Given**: The user runs setup or diagnostics where Calendars is `write_only`, Photos is `limited`, Accessibility is `denied`, and Automation is `on_demand`.
- **When**: An agent runs `cobble doctor` or the user runs `cobble authorize`.
- **Then**: Both commands print a single flat JSON object on `stdout` without a `results: [{...}]` wrapper and preserve every distinct macOS TCC state (`granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, `unknown`). `cobble doctor` defaults to `summary` (retaining `version`, `commit`, `healthy`, permissions, remediations, and domain diagnostics while omitting heavy entitlement and bundled-skill inventories until `--view full`).

## Technical Plan (Architecture)

### 1. System Data Flow & Single Rendering Boundary

Every one-shot CLI command (whether executed inside `Cobblesmith.app` **Permission Host** or in-process via `--direct` / zero-permission routes) renders through one owner in `SmithCore`: `SmithRenderer`. Domain facades return typed pages or singletons; they never assemble envelope strings.

```text
CLI Command (Sources/cobble)
   │  parses args and optional --view summary|full -> resolvedView = view ?? Self.defaultView
   ▼
Permission Host Router / Scope Policy (Cobblesmith.app or --direct)
   │
   ▼
Domain Facade (CobbleMessages, CobbleMail, CobbleCalendar, ...)
   │  accepts view: OutputView on read methods; returns:
   │    • SmithPage<Extras, Item>   (lists, lookups, writes)
   │    • Singleton: Encodable      (doctor, authorize, stop-host, mail index *)
   │    • throws SmithError         (fatal error)
   ▼
SmithRenderer (Sources/SmithCore/SmithRenderer.swift)
   │  1. Native JSONEncoder encoding (Bool? omits default-false; non-optional Bool keeps meaningful false)
   │  2. One-item-per-line JSON writer (lists/lookups/writes) OR flat JSON (singletons)
   │  3. Error writer (populates version + commit onto fatal top-level {"error":{...}})
   ▼
PermissionHostOneShotResult { stdout: UTF-8 JSON, stderr: empty, exitCode }
   │
   ▼
stdout (valid single JSON document; messages watch remains NDJSON stream)
```

**Eliminating CLI bypass paths:** Today 13 code paths in `Sources/cobble/` bypass `CommandRoute.render()`/`response()`. All five JSON-encoding bypass sites (`CommandRoute.swift` legacy helpers and `MessagesWriteCommands.swift`'s `WriteInvocation.execute`, `postDispatchDisconnectResult`, and `errorResult`) migrate to `SmithRenderer`. Six intentional non-envelope boundaries remain outside `SmithRenderer`: `Cobble.main` (final stdout/stderr sink), `SchemaCommand` (raw Draft 2020-12 schema for `<target>`), `ServePermissionHost` (daemon loop), `messages watch` (NDJSON stream), `reminders export --format csv` (explicit CSV export), and `ScopeSetup` interactive TTY prompts.

### 2. Wire Format, Foundation-Native Compaction & Missing-Key Rule

#### One-Item-Per-Line Single-JSON Layout (Lists, Lookups, Writes)

Every list, lookup, or write response is one valid JSON object on `stdout`:

- **Line 1:** Opening `{`, followed by any non-default outcome and domain extra keys in **alphabetical key order**, followed by `"results":[` **always last** on line 1 (so `.sortedKeys` is used per encoded value, while `SmithRenderer` writes the root wrapper in explicit `outcome + extras -> results` order).
- **Lines 2..N+1:** One minified JSON object per item, comma-separated, with sorted keys.
- **Final line:** `]}` followed by `\n`.
- **Empty results with no line-1 keys:** Single line `{"results":[]}\n`.
- **Empty results with line-1 keys:** `{"calendarsSkipped":[...],"warnings":[...],"results":[]}\n`.
- **`stderr`:** Empty on all normal and coverage-gap runs (zero `[cobble]` trailers).

**Truncation scope:** Laying items out one per line keeps line-1 outcome keys (`nextCursor`, `warnings`) and every complete item emitted before a tail cut human-readable and extractable. Full-document JSON parsing (`jq`, `json.loads`) still fails loudly if a wrapper truncates the closing `]}` or clips a long single-item line (such as a `get` record in `full` view).

Example with line-1 pagination and warning keys (`cobble calendar week`):
```json
{"nextCursor":"eyJ0IjoxNzMzfQ","warnings":["Calendar \"Team\" could not be read."],"window":{"from":"2026-12-05","to":"2026-12-11"},"results":[
{"calendar":"Work","end":"2026-12-05T15:00:00-05:00","id":"evt-101","source":"iCloud","start":"2026-12-05T14:00:00-05:00","title":"Design review"},
{"allDay":true,"calendar":"Personal","end":"2026-12-06","id":"evt-102","source":"iCloud","start":"2026-12-06","title":"Travel day"}
]}
```

#### Flat Singleton Layout & Fatal Error Layout

- **Singletons:** One minified JSON object with sorted keys (`{...}\n`), no `results` wrapper.
- **Fatal errors:** `{"error":{...}}\n` on `stdout` with non-zero exit (`2`, `3`, `4`, `5`, or `10`). `SmithRenderer.renderError` populates `version` and `commit` on the top-level fatal `SmithErrorPayload` (never on inline per-item `error` objects inside batch `results`).

#### Foundation-Native Compaction (Replacing `SmithJSON.compactValue`)

Instead of a custom `Encoder` or global `JSONSerialization` key-name tree walk (which caused `PhotosMeta.dryRun` and `CalendarMeta.writable`/`deleted` to leak onto unrelated structs), Cobblesmith uses Swift Foundation's native `JSONEncoder` behavior directly:

1. **Omit-when-default booleans** are modeled as `Bool?` (encoded via `encodeIfPresent`, set to `nil` when `false` and `true` when set) or omitted when equal to their schema default (`[]` for empty optional arrays, `nil` for absent optional strings).
2. **Meaningful falses** stay non-optional `Bool` so `JSONEncoder` always emits `false` natively—including `SmithErrorPayload.retrySafe`, `DoctorReport.healthy`, `DoctorReport.phoneNumberMetadataReady`, `AuthorizeReport.ok`, `PermissionHostStopResult.stopped` and `.wasRunning`, `MailBodyIndexStatus.present`, `MailEmailItem.bodyDownloaded` (on body reads), `CalendarInfo.writable`, `CalendarWriteReceipt.deleted`, `ContactsDeleteReceipt.deleted`, `VoiceMemoSummary.local`, `VoiceMemoSummary.hasEmbeddedTranscript` (explicit `Bool?` distinguishing known `false` from unknown `nil`), `WriteReceiptItem.markedRead` / `.created`, `WatchFrame` mutable flags (`unread`, `muted`, `pinned`), and typed diagnostic structs (`MailDiagnostic`, `RemindersRuntimeHealth`) encoded into `DoctorReport.domainDiagnostics` (preserving `SmithCore`'s zero-dependency boundary while keeping non-optional `Bool` fields native).
3. **`SmithJSONModel` keep-lists (`preservedFalseKeys`, `preservedEmptyArrayKeys`, `preservedEmptyKeys`) and global `JSONSerialization` tree compaction are retired** once all domains migrate (kept only as a bridge inside `SmithJSON.swift` until PR 8 removes legacy `*Meta`/`SmithEnvelope`).
4. **Missing-key rule recorded in `CODING_STANDARDS.md`** (replacing the current `SmithJSONModel.preservedFalseKeys` bullet):
   - *"A missing boolean key means `false`. A missing array key means `[]`. A missing optional key means absent (`nil`), never conflated with an explicit empty string (`""`, such as silent-recording `text`). Never omit a `true`-default boolean key. Model omit-when-false flags as `Bool?` (`nil` when false) and meaningful falses as non-optional `Bool`."*

#### Unified Detail Axis (`--view summary|full`) & Shared Truncation Helper

- `CobbleViewOptions` (in `Sources/cobble/CommandRoute.swift`) declares an optional `--view` flag (`OutputView?`, accepting `summary` or `full`). Each command defines `static var defaultView: OutputView` (`.summary` for lists and `doctor`; `.full` for lookups (`get`, `messages thread`, `memos transcript`) plus `mail read` and `mail thread`) and resolves `let view = viewOptions.view ?? Self.defaultView`, passing `view` explicitly into its domain facade read method.
- The global `--full` flag is deleted (native `Bool?` omission plus declared `cobble schema` defaults make explicit-false output redundant). Per-domain detail flags (`calendar --notes`, `reminders --full-notes`, `messages thread --participants`) are folded into `--view full`. `transcribe --words` remains separate because word-level alignment changes audio processing cost.
- **`Sources/SmithCore/SmithTextTruncation.swift`** provides one shared grapheme-safe truncator (`truncate(_ text: String, maxCharacters: Int) -> (text: String, truncated: Bool)`): operates on Swift `Character` (extended grapheme clusters, never splitting emoji), trims leading/trailing whitespace, returns unchanged if `count <= maxCharacters`, otherwise prefers the last whitespace boundary at `>= maxCharacters * 3 / 4` (hard-cutting at `maxCharacters` if no space exists in that range), trims trailing whitespace, and appends `"…"`. Used at `160` characters for Mail `summary` and `500` characters for Reminders `notes`.

### 3. Command-Kind Classification (All 125 Leaf Commands)

Auditing `Sources/cobble/` accounts for all 125 leaf subcommands (123 visible, 2 hidden: `serve-host`, `messages rename-group`). Shape follows command kind, never item count:

| Command Kind | Count | Wire Shape | Default View | Commands |
| :--- | :---: | :--- | :---: | :--- |
| **Singleton** | 6 *(4 types)* | Flat `{...}` | `summary` (`doctor`); n/a (others) | `doctor`, `authorize`, `stop-host`, `mail index status`, `mail index sync`, `mail index rebuild` |
| **Lookup** | 9 | `results: [...]` | `full` | `mail get`, `mail drafts get`, `mail mailboxes get`, `calendar get`, `contacts get`, `reminders get`, `photos get`, `memos transcript`, `messages thread` |
| **List** | 48 | `results: [...]` | `summary` *(except `mail read`, `mail thread`: `full`)* | `scope list` (1); `mail` (7: `accounts`, `mailboxes`, `search`, `threads`, `drafts list`, `read`, `thread`); `messages` (5: `unread`, `recent`, `owe`, `search`, `who`); `transcribe` (1); `memos` (2: `list`, `search`); `calendar` (8: `calendars`, `events`, `today`, `tomorrow`, `week`, `next`, `past`, `search`); `contacts` (2: `find`, `duplicates`); `reminders` (18: `today`, `tomorrow`, `week`, `upcoming`, `overdue`, `now`, `due`, `list`, `search`, `lists`, `groups`, `sections`, `tags`, `smart-lists`, `templates`, `deleted`, `sharees`, `export`); `photos` (4: `libraries`, `query`, `albums`, `people`) |
| **Write** | 59 | `results: [...]` | n/a | `scope` (3: `setup`, `create`, `revoke`); `mail attachments save` (1); `memos export` (1); `messages` (13: `send`, `new`, `reply`, `react`, `unreact`, `edit`, `undo-send`, `notify-anyway`, `mark-read`, `mark-unread`, `mute`, `unmute`, hidden `rename-group`); `calendar` (3: `create`, `update`, `delete`); `contacts` (3: `create`, `update`, `delete`); `reminders` (29); `photos` (6: `export`, `import`, `edit`, `album create`, `album add`, `album remove`) |
| **Stream** | 1 | NDJSON frames | n/a | `messages watch` |
| **Meta** | 2 | Raw schema / none | n/a | `schema` (`--list` uses `results: [...]`; `<target>` prints raw Draft 2020-12 JSON Schema), hidden `serve-host` |

*(Note: `mail read` and `mail thread` are classified as `List` because they return multiple **Emails**, while their `defaultView` is `.full` because callers invoke them specifically to read full **Email** bodies.)*

**Singleton `error`-key collision check:** None of the four singleton types (`DoctorReport`, `AuthorizeReport`, `PermissionHostStopResult`, `MailBodyIndexStatus`) defines or flattens a top-level `"error"` key. A schema contract test verifies no singleton schema allows `"error"` at the root.

### 4. Unified Outcome Core (`SmithOutcome`) & Exit-Code Rules

All six legacy `*Meta` structs (`SmithMeta`, `MailResponseMeta`, `CalendarMeta`, `ContactsMeta`, `RemindersMeta`, `PhotosMeta`) are retired in favor of one `SmithOutcome` struct in `SmithCore` plus typed per-domain extras (`SmithDomainOutcomeExtras`):

```text
SmithOutcome (emitted on line 1 before "results":[; every field omitted when nil/empty):
  • nextCursor: String?     // present only when another page exists
  • warnings: [String]?     // present only when non-empty
  • total: Int?             // present only when known (Contacts find, Photos query)
  • dryRun: Bool?           // present only when true (nil otherwise)
```

#### Legacy Meta Field Disposition

| Legacy Field | Disposition |
| :--- | :--- |
| `command`, `version`, `commit` | Dropped from successful lists/lookups/writes; `version` + `commit` retained on `doctor`, `cobble --version`, and fatal `{"error":{...}}`. |
| `query` | Dropped (echoes caller input). |
| `partial`, `partialFailure` | Retired from `SmithOutcome`. Read coverage gaps are carried by `warnings` + domain keys (exit `0`); batch partial failures are carried by exit `5` + per-item **Write Receipts** / errors in `results`. |
| `complete` (Calendar), `isSystemLibrary` (Photos) | Deleted to avoid true-default keys violating the missing-key rule (`calendarsSkipped` + `warnings` and non-system `libraryPath` carry the signal directly). |
| `truncated` (Contacts) | Dropped (`nextCursor != nil` is authoritative). |
| `storesRead` (Reminders) | Dropped (internal SQLite filenames). |
| `calendarsAccess` (Calendar) | Dropped (denied Calendars exits `4` fatally; successful reads are always granted). |
| `contactsAccess` | Emitted on Messages line 1 **only** when `!= "granted"`; dropped from Contacts (always granted on success) and Calendar `get` (non-fatal enrichment). |
| `dryRun: false` | Omitted via `Bool?` (`nil` when false; `true` when previewing). |

#### Per-Domain Line-1 Extras (Emitted Only When Non-Default or Windowed)

| Domain | Line-1 Extra Keys | Emission Rule |
| :--- | :--- | :--- |
| **Messages** | `automatedHidden: Int?`, `contactsAccess: String?` | `automatedHidden` when `> 0`; `contactsAccess` only when `!= "granted"`. |
| **Mail** | `syncedAt: Date?`, `newestDateReceived: Date?` | Silent when fresh or when `latestTimestamp == nil`. When `now() - latestTimestamp > 3600s` (using injectable `now: @Sendable () -> Date = Date.init` in `MailReader`), emits `syncedAt`, `newestDateReceived`, and warning `"Mail index last updated at <ISO8601> (>1h ago)."` on line 1 with exit `0`. Full 5-field `indexFreshness` remains in `cobble doctor`. |
| **Calendar** | `window: CalendarWindow?`, `calendarsSkipped: [CalendarSkippedRef]?`, `calendarsRead: [CalendarSummaryRef]?` | `window` on windowed reads; `calendarsSkipped` when non-empty; `calendarsRead` only when a read failure occurred or `--view full`. |
| **Contacts** | `cardsScanned: Int?` | Emitted only on `contacts duplicates`. |
| **Reminders** | `fidelity: RemindersReadFidelity?`, `storesSkipped: [String]?`, `window: RemindersWindowBounds?` | `fidelity` only when `!= .sqliteFull` (`reminderkit_deleted`); `storesSkipped` when non-empty; `window` on windowed reads. |
| **Photos** | `libraryPath: String?` | Emitted **only** when querying a non-system `--library` (absence means **System Photo Library**). |
| **Memos / Transcribe** | *(none)* | Uses `SmithOutcome` directly (`warnings`). |

#### Unified Exit-Code Split & Single Owner

`SmithPage.resolvedExitCode` in `Sources/SmithCore/SmithOutcome.swift` is the single exit-code owner:

| Outcome | Line-1 Signals | Exit Code | Examples |
| :--- | :--- | :---: | :--- |
| Clean success (0 or more items) | none (or `nextCursor`/`window`/`total`) | `0` | Normal reads, empty queries (`{"results":[]}`), all-verified writes |
| **Read coverage gap** (usable results, incomplete source) | `warnings` + domain keys (`calendarsSkipped`, `fidelity`, `storesSkipped`, `contactsAccess`, stale Mail `syncedAt`) | **`0`** | Skipped Calendar, skipped Reminders store, stale Mail index (>1h), Messages degraded Contacts |
| **Batch partial failure** (at least one item failed or ended as an **Uncertain Write**) | per-item **Write Receipt** or `error` inside `results` | **`5`** | Multi-ID `reminders complete/uncomplete/delete`, multi-file `transcribe`, multi-target `messages mark-read/mute` |
| Fatal error (pre-dispatch or whole-command failure) | root `{"error":{...,"version":"...","commit":"..."}}` | `2` / `3` / `4` / `5` / `10` | Usage (`2`), not found (`3`), TCC or **Scope Token** block (`4`), single-item uncertain write or runtime failure (`5`), ambiguous target (`10`) |

**Script branching on exit `5`:** Because exit `5` covers both a batch partial failure (`{"results":[...]}`) and a fatal single-item uncertain/runtime error (`{"error":{...}}`), scripts distinguish them by inspecting the root JSON key: `"error"` present means fatal abort; `"results"` present means inspect each item's `status` / `error`.

Exact legacy exit-code sites migrated: `CommandRoute.response` (`CommandRoute.swift`, changing `transcribe` partial failure from `1` to `5`), `CalendarService` (`CalendarService.swift`, changing incomplete Calendar read from `5` to `0`), `MessagesReadService+Conversations` and `MessagesReadService+Targets.output` (changing read warnings from `5` to `0`), and Reminders batch writes (unifying failed-item batch writes from `1` to `5`).

### 5. Worked Domain Models & Singleton Shapes

Per-domain field tables for Calendar, Contacts, Reminders, Photos, and Memos/Transcribe live in their respective PR specifications under `## Detailed Implementation Plan` (and in `cobble schema`). Messages (+ `watch`), Mail, and the six singletons establish the cross-domain patterns:

#### Worked Example A: Messages (`CobbleMessages` + `messages watch`)

- **Reuses existing `MessageParticipant`** (`{handle, name?, isSelf?}` in `Sources/CobbleMessages/Reads/MessagesReadModels.swift`) rather than introducing a duplicate speaker type.
- **`ConversationReadItem`:**
  - `summary` (default on `owe`/`unread`/`recent`): `id`, `type`, `title?` (only when a real custom title exists—never fabricated), `label?` (derived only for untitled group **Conversations**: take non-self participants ordered with active speakers first by recency, then remaining non-self participants sorted by `name ?? handle`; join up to 3 `name ?? handle` values with `", "` and append `", +N"` when more than 3 non-self participants exist), `participantCount: Int` (total members including self), `latestMessageId: String?` (ID of newest **Message**, present even when `turns` is empty on `owe`/`unread`/`recent`, keeping `reply`/`react`/`--expect-latest` one-turn), optional boolean flags (`unread`, `markedUnread`, `reactionOnly`, `automated`, `windowEmpty` as `Bool?`), `unreadCount?`, `turns`, `error?`. Silent `participants` omitted.
  - *Superseded:* the speaker-first `label` order and the `reactionOnly`, `automated`, and `windowEmpty` flags. `label` is now the first three non-self members in participant order, then `, +N`, and `ConversationReadItem` exposes `truncated` and `olderCursor` instead of those retired flags; see [ADR 0012](../adr/0012-slim-single-json-output-contract.md).
  - `--view full` (and default on `messages thread`, replacing `--participants`): adds full `participants: [MessageParticipant]`.
- **`MessageTurn`:** Removes duplicate Turn-level `at`; replaces `sender: String` with `from: MessageParticipant`.
- **`MessageItem` (shared by reads and `messages watch`):** Keeps `id`, `at`, `text?`, `threadRootId?`, `editedAt?`, `isDeleted?`, `from: MessageParticipant?` (populated when outside a `MessageTurn`, i.e., `search` hits and `watch` frames), grouped `reactions: [MessageReactionGroup]` (`[{"count": 3, "emoji": "😂", "senders": ["Jordan", "Sam", "Alex"]}]` using resolved name with **Handle** fallback), and `attachments` (`{id, type, fileName?, path?, voiceNote?, loading?}` in `summary`; adds `mime`, `fileSize` in `--view full`).
- **`messages watch` (`WatchFrame`, ADR 0005 changelog entry):** Keeps its typed NDJSON frame grammar (`ready`, `message.upserted`, `message.updated`, `message.deleted`, `reaction.upserted`, `reaction.deleted`, `conversation.updated`, `conversation.deleted`, `warning`) with no `--view` flag. Updates `message.upserted`/`updated` to use the slimmed `MessageItem` (dropping per-frame `participants` arrays), adds `reaction.sender: MessageParticipant` on `reaction.upserted`/`deleted` (dropping per-frame `participants`), and keeps `participants` on `conversation.updated`. `WhoConversationItem` adds `participantCount` and `label?`.
  - *Superseded:* `watch` is now live-only. The replay grammar (`--after-rowid`, `highWaterRowId`, `replayed`) no longer exists; see [ADR 0005](../adr/0005-the-consumer-owns-watch-state.md).

#### Worked Example B: Mail (`CobbleMail`)

- **Account isolation:** Every **Email**, **Mailbox**, **Email Thread**, and receipt retains `account` ([ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)).
- **`MailEmailItem`:**
  - `summary` (default on `mail search`, `mail drafts list`): `account`, `emailId`, `subject?`, `summary?` (truncated via `SmithTextTruncation` at 160 `Character`s, setting `summaryTruncated: true` when clipped), `dateReceived?`, `unread: Bool?` (`true` only when unread), `flagged: Bool?` (`true` only when flagged), `sender: {handle, name?}` (renaming `MailParticipant`'s wire key from `displayName` to `name`), `recipients: [{handle, name?}]`. Omits `internetMessageId`.
  - `--view full` (and default on `mail get`, `mail drafts get`, `mail read`, `mail thread`): adds `internetMessageId`, un-truncated `summary` (omitted when `body` is present), `body?`, `bodyDownloaded` (non-optional `Bool` on body reads), and `bodyState`.
- **Default limits:** `mail search` and `mail threads` default to `--limit 25` (overridable via `--limit <N>` or `--all`).

#### Singletons (`doctor`, `authorize`, `stop-host`, `mail index status|sync|rebuild`)

- **`cobble authorize` (`AuthorizeReport`):** Flat `{manualSteps, newlyGranted, ok, permissions, prompted}`, replacing duplicate `before`/`after` maps and five `*Prompted: false` booleans while preserving every distinct macOS TCC state (`granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, `unknown`). `ok` is non-optional `Bool` (`true` iff `manualSteps.isEmpty` and no required grant is denied/restricted).
- **`cobble doctor` (`DoctorReport`):** Flat object accepting `--view summary|full` (default `summary`). `summary` retains `version`, `commit`, `healthy` (non-optional `Bool`), `executionMode`, `signatureKind`, `permissions` (all distinct TCC states), `phoneNumberMetadataReady` (non-optional `Bool`), `remediations`, and typed domain diagnostics (`mail`, `orphanedMessagesPids`, `remindersRuntimeHealth`). `--view full` adds `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, and `bundledSkills`.
- **`cobble stop-host` (`PermissionHostStopResult`):** Flat `{stopped, wasRunning, hint?}` (`stopped` and `wasRunning` non-optional `Bool`).
- **`cobble mail index status|sync|rebuild` (`MailBodyIndexStatus`):** Flat `{present, storeVersion?, watermarkRowId?, pendingCount?}` (`present` non-optional `Bool`).

### 6. `cobble schema` & Contract Verification

- Replace `SchemaBuilder.envelope` in `Sources/cobble/SchemaDescriptors.swift` with:
  - `SchemaBuilder.listResponse(id:title:description:outcomeExtras:item:)` (`required: ["results"]`, optional line-1 outcome/domain extras, explicit `"default": false` / `[]` on omitted-when-default fields).
  - `SchemaBuilder.singletonResponse(id:title:description:properties:required:)` (flat root object for the 6 singletons).
- Add `--view summary|full` to `Sources/cobble/SchemaCommand.swift` and update `JSONSchemaChecker` in `Tests/CobbleSchemaContractTests/SchemaContractTests.swift` to validate both `summary` and `full` views against fixture responses across every domain.

## Alternatives Considered

### Alternative A: Minimal Baseline (Keep `{meta, results}`, Strip Build Fields, One Item per Line)

- **Pros:** Keeps `{meta, results}` top-level compatibility, avoids touching domain item models, and requires fewer test updates.
- **Cons:** Leaves six divergent `*Meta` structs, global `preservedFalseKeys` key-name leakage (such as `dryRun: false` on Photos reads and five false booleans per open Reminder), conflicting exit codes (`0`/`1`/`5`), and the largest token drivers intact (24 silent group participants in `messages owe`, 30-field Reminder rows, un-capped Mail summaries, and duplicated `segments` in transcripts).
- **Reason for Rejection:** Does not deliver the target 45–65% byte reductions on Messages, Mail, Reminders, and `doctor` or fix the cross-domain exit-code and compaction defects.

### Alternative B: JSONL Default with `[cobble]` `stderr` Trailers and `--json` Envelope

- **Pros:** Removes the 16-byte `{"results":[\n\n]}` wrapper and lets `jq` read items without `.results[]` when no run-level metadata is needed.
- **Cons:** Every one-shot command is already buffered inside `Cobblesmith.app` (`PermissionHostOneShotResult`), so JSONL gives zero streaming benefit. Moving `nextCursor`, `warnings`, and empty notices to `stderr` silently drops pagination and **Calendar** coverage warnings whenever a runner discards `stderr` on exit `0`, breaks `jq` whenever `2>&1` merges streams, cannot be described in JSON Schema Draft 2020-12, and contradicts `messages watch` (which emits typed `warning` and `ready` lines in-band on `stdout`).
- **Reason for Rejection:** Breaks standard `2>&1` and `stdout`-only script consumers while yielding no streaming gain over buffered one-item-per-line JSON.

### Alternative C: `--compact` TSV Mode, `--pretty` Human View, and `isatty(stdout)` Auto-Switching

- **Pros:** TSV avoids repeating JSON keys on flat tables; human-formatted views aid manual terminal reading.
- **Cons:** TSV adds a third renderer across seven domains, fits nested structures (**Turns** / **Messages**, **Reminders** / **Subtasks**) poorly, and breaks on embedded tabs or newlines. Switching format on `isatty(stdout)` breaks agents running inside PTYs.
- **Reason for Rejection:** TSV and TTY auto-switching add maintenance surface and break PTY-hosted agents; `--pretty` is deferred to a separate change.

### Alternative D: Free-Form `--fields` Projection and Retaining `--full`

- **Pros:** Lets callers pick arbitrary subsets of fields without `jq` and keeps the existing `--full` flag intact.
- **Cons:** Nested models (**Turns**, **Messages**, **Reactions**, **Subtasks**, **Attendees**) turn `--fields` into a custom path language duplicating `jq` and complicating `cobble schema` and Mail `account` isolation. Under native `Bool?` omission with explicit `cobble schema` defaults, `--full` adds no information for machine callers while clashing with `--view full`.
- **Reason for Rejection:** Fixed `--view summary|full` covers triage vs. inspection with one detail axis and two verifiable schemas per command; `--fields` is deferred until measured demand exists.

### Alternative E: Including Multi-ID `get` Batching in This Cutover

- **Pros:** Eliminates shell loops when reading several IDs in one turn.
- **Cons:** Introduces a cross-account Mail **Scope Token** existence oracle if out-of-scope IDs fail closed with `scope_denied` (exit `4`) instead of `not_found`, creates single-ID vs. multi-ID error-shape asymmetry, requires new batch size limits and mixed item/error union schemas across eight commands, and adds net-new feature scope inside a seven-domain contract migration.
- **Reason for Rejection:** Deferred to a dedicated follow-up design document so security isolation and batch schema contracts are designed cleanly on top of the stabilized output format.

### Alternative F: Always Emitting Mail Freshness Timestamps or Unwrapping Single-ID `get`

- **Pros:** Always emitting `syncedAt`/`newestDateReceived` avoids any staleness threshold; unwrapping single-ID `get` saves 16 bytes.
- **Cons:** Always emitting Mail timestamps adds ~70 bytes to every healthy Mail read even though Mail.app updates `Envelope Index-wal` every few minutes when open (and fails closed with `mail_index_not_ready` when quit cleanly). Unwrapping `get` breaks shape uniformity if batching is added later and risks colliding item-level `error` fields with fatal `{"error":{...}}`.
- **Reason for Rejection:** Silent-when-fresh with a 1-hour stale warning aligns Mail with the cross-domain "omit when normal" rule (full 5-field `indexFreshness` stays in `doctor`), and keeping `get` inside `results` preserves one lookup shape.

### Alternative G: One-Release Compatibility Switch (`--contract v1`) and Leaving `messages watch` Unchanged

- **Pros:** A compatibility flag eases migration for existing scripts; leaving `watch` unchanged avoids touching [ADR 0005](../adr/0005-the-consumer-owns-watch-state.md).
- **Cons:** Supporting two wire contracts doubles serializer and schema maintenance on a pre-1.0 (`0.1.0`) CLI; leaving `watch` on the old `MessageItem` forces maintaining two parallel Messages item serializers.
- **Reason for Rejection:** Clean `0.1.0` cutover documented in `CHANGELOG.md` plus updating `watch` in the Messages PR keeps one serializer and one `MessageItem` model.

--------------------------------------------------------------------------------

## Risks & Mitigations

- **Central renderer regression affects all 127 commands:** Because `SmithRenderer` sits on the single output path, a formatting or escaping bug breaks every domain. *Mitigation:* PR 1 keeps legacy `SmithMeta`/`SmithEnvelope` intact while testing `SmithRenderer` exhaustively on sorted keys, empty results, escaping, singletons, and fatal errors before any domain migrates.
- **Schema descriptors drift from Swift `Encodable` models:** Hand-authored Draft 2020-12 schemas in `Sources/cobble/SchemaDescriptors*.swift` can diverge from Swift field changes. *Mitigation:* Every domain PR updates its schema descriptors and validates fixture outputs against `cobble schema --view summary` and `--view full` via `JSONSchemaChecker` in CI.
- **External `messages watch` consumers break on the updated `MessageItem` shape:** `WatchFrame` carries no protocol version ([ADR 0005](../adr/0005-the-consumer-owns-watch-state.md)). *Mitigation:* Document the breaking change prominently in `CHANGELOG.md` and ADR 0005's changelog; callers can check `cobble doctor`'s `version`/`commit` to detect binary upgrades.
- **Mail 1-hour stale-index warning false-alarms after Mac sleep or offline work:** `latestTimestamp` lags until Mail.app completes its first post-wake fetch. *Mitigation:* Stale Mail remains exit `0` (advisory warning + `syncedAt` + `newestDateReceived` on line 1, never blocking reads), and `MailReader` injects `now: () -> Date` for deterministic tests.
- **Plugin-route Skill/binary drift ([ADR 0006](../adr/0006-install-and-skill-delivery.md)):** While `scripts/install-macos.sh` bundles **Shipped Skills** into `Cobblesmith.app` alongside the binary, plugin installs (`--no-link-skills`) deliver Skills through the plugin cache, so an older binary and newer plugin (or vice versa) can drift temporarily. *Mitigation:* `skills/cobblesmith-setup/SKILL.md` directs agents to check `cobble doctor`'s `version`/`commit` against the installed plugin, and every domain PR updates its Skill and binary together.
- **Exit codes lost in shell pipes:** A pipeline like `cobble reminders complete id1 id2 | jq .` can mask exit `5` unless `set -o pipefail` is enabled. *Mitigation:* Every batch write failure still records explicit `status: "failed"` / `"uncertain"` and `error` inside `results`, so callers inspecting `results` detect failures even if a pipe hid exit `5`.

## Non-Functional Requirements

- **Security & Privacy:** Every **Email**, **Mailbox**, and **Email Thread** carries its `account` alias in both `summary` and `full` views ([ADR 0011](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)). All golden fixtures, schema contract tests, and `CHANGELOG.md` entries use invented names, **Handles**, and paths (zero personal data).
- **Performance & Serialization Overhead:** `SmithRenderer` and Foundation's `JSONEncoder` run in memory in `O(N)` time over already-buffered `PermissionHostOneShotResult` payloads with zero extra IPC round-trips or store queries.
- **Bounded Output Defaults:** Adding default `--limit 25` (with `--all` override) to `mail search`, `mail threads`, and `memos list`/`search` prevents accidental full-library dumps.

--------------------------------------------------------------------------------

## Additional Resources

- [ADR 0004: Own macOS permissions through an on-demand `Cobblesmith.app` bundle and non-blocking JSON CLI](../adr/0004-on-demand-permission-host-and-cli-contract.md)
- [ADR 0005: The consumer owns watch state](../adr/0005-the-consumer-owns-watch-state.md)
- [ADR 0006: Install and skill delivery](../adr/0006-install-and-skill-delivery.md)
- [ADR 0011: Split Mail between read-only local-store reads and Mail.app-mediated writes](../adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md)
- [CODING_STANDARDS.md](../../CODING_STANDARDS.md)
- [GLOSSARY.md](../../GLOSSARY.md)

## Future Improvements

- **Multi-ID `get` read batching (dedicated follow-up design):** Support passing multiple IDs to lookup commands (`mail get`, `mail drafts get`, `mail mailboxes get`, `calendar get`, `contacts get`, `reminders get`, `photos get`, `memos transcript`) with scope-safe `not_found` handling for out-of-scope Mail IDs, explicit batch size caps, sequential lookup guarantees, and a mixed item/error Draft 2020-12 union schema.
- **Deferred output formats (only if measured demand arises):** Opt-in `--jsonl` using typed in-band frames matching `messages watch`, `--pretty` human-formatted output, and bounded top-level `--fields` projection.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Work executes in **eight sequential, self-contained PRs**. Every PR builds and passes `swift build`, `swift test`, and `swift package plugin --allow-writing-to-package-directory swiftlint --strict`, updating its domain's models, CLI commands, `cobble schema` descriptors, **Shipped Skill**, and exact test files together. Legacy `SmithMeta`, `SmithEnvelope`, and `SmithResponseEnvelope` stay intact in `Sources/SmithCore/SmithJSON.swift` as a compile bridge from PR 1 through PR 7 and are deleted in PR 8 after every domain migrates. No external SwiftPM dependencies are added.

### Target Scope & File Boundary (8 PRs)

#### PR 1: `SmithCore` Foundation, Baselines, Platform Singletons & ADRs

- **Create:**
  - `Sources/SmithCore/SmithOutcome.swift` — Defines `OutputView` (`summary`, `full`), `SmithOutcome` (`nextCursor`, `warnings`, `total`, `dryRun`), `SmithDomainOutcomeExtras` (`EmptyOutcomeExtras`), and `SmithPage<Extras, Item>` with single exit-code owner `resolvedExitCode` (returning `.runtimeOrUncertainFailure` (`5`) when `hasBatchPartialFailure` is true, else `.success` (`0`)).
  - `Sources/SmithCore/SmithRenderer.swift` — Implements `renderList(_:)` (line-1 sorted outcome + extras with `"results":[` last, one minified item per line, empty `stderr`), `renderSingleton(_:)` (flat JSON, empty `stderr`), and `renderError(_:)` (injects `version` and `commit` onto fatal top-level `SmithErrorPayload`).
  - `Sources/SmithCore/SmithTextTruncation.swift` — Shared grapheme-safe (`Character`) word-boundary truncator (`truncate(_:maxCharacters:)` appending `"…"`).
  - `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift` & `Tests/CobbleSchemaContractTests/Fixtures/` — Public-safe golden fixtures and UTF-8 byte-count baselines for `messages owe`, `mail search`, `calendar week`, `reminders today`, `photos query`, `doctor`, and `authorize` (asserting default compacted output; ceilings tighten per domain PR).
  - `docs/adr/0012-slim-single-json-output-contract.md` — Records the one-item-per-line single-JSON contract, Foundation-native `Bool?` omission, unified `--view`, and exit-code split.
  - `CHANGELOG.md` — Documents the `0.1.0` breaking output-contract cutover.
- **Modify:**
  - `Sources/SmithCore/SmithError.swift` — Add optional `version: String?` and `commit: String?` to `SmithErrorPayload` (default `nil`; populated only by `SmithRenderer.renderError`).
  - `Sources/SmithCore/DoctorAndAuthorize.swift` & `Sources/SmithCore/DoctorAndAuthorizeServices.swift` — Accept `view: OutputView` in `DoctorReport` (`summary`: `version`, `commit`, `healthy`, `executionMode`, `signatureKind`, `permissions`, `phoneNumberMetadataReady`, `remediations`, typed `mail`/`orphanedMessagesPids`/`remindersRuntimeHealth`; `full`: adds `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, `bundledSkills`). Replace untyped `domainDiagnostics: [String: Data]` with typed `Encodable` fields so non-optional `Bool` health flags encode natively. Simplify `AuthorizeReport` to `{ok, permissions, newlyGranted, prompted, manualSteps}` preserving all distinct macOS TCC states.
  - `Sources/SmithCore/PermissionHostWireProtocol.swift` & `Sources/SmithCore/PermissionHostLauncher.swift` — Make `PermissionHostStopResult.stopped` and `.wasRunning` non-optional `Bool`; route `PermissionHostOneShotResult(error:)` through `SmithRenderer.renderError`.
  - `Sources/cobble/CommandRoute.swift`, `Sources/cobble/Cobble.swift`, `Sources/cobble/DoctorAuthorizeCommands.swift`, `Sources/cobble/WarmHostRouter.swift`, `Sources/cobble/ScopeCommands.swift` — Remove global `--full`; add `CobbleViewOptions` (`@Option var view: OutputView?`) with per-command `defaultView`; add `renderPage(_:)` and `renderSingleton(_:)` helpers backed by `SmithRenderer`; unwrap `doctor`, `authorize`, and `stop-host`; migrate `scope list|setup|create|revoke` onto `SmithRenderer`.
  - `Sources/cobble/SchemaCommand.swift` & `Sources/cobble/SchemaDescriptors.swift` — Add `SchemaBuilder.listResponse(...)` and `SchemaBuilder.singletonResponse(...)`; add `--view summary|full` to `cobble schema <target>`; update schemas for `doctor`, `authorize`, `stop-host`, `error`, and `scope.*`.
  - `Tests/CobbleSchemaContractTests/SchemaContractTests.swift` — Add `view: OutputView` support to `JSONSchemaChecker`, validate `doctor`, `authorize`, `stop-host`, and `scope.*` schemas, and add the singleton top-level `"error"` prohibition test.
  - `Tests/SmithCoreTests/CoreFoundationAcceptanceTests.swift`, `Tests/SmithCoreTests/CoreFoundationUnitTests.swift`, `Tests/SmithCoreTests/DoctorAuthorizeAcceptanceTests.swift`, `Tests/SmithCoreTests/DoctorAuthorizeUnitTests.swift`, `Tests/SmithCoreTests/DoctorJSONCompatibilityTests.swift`, `Tests/SmithCoreTests/DynamicDomainRegistryAcceptanceTests.swift`, `Tests/SmithCoreTests/HostScopeAndDirectAcceptanceTests.swift`, `Tests/SmithCoreTests/InstallerAcceptanceTests.swift`, `Tests/SmithCoreTests/SmithJSONModelAndSchemaAcceptanceTests.swift` — Update platform singleton, error, and `SmithRenderer` tests (retaining legacy bridge tests until PR 8).
  - `docs/adr/0004-on-demand-permission-host-and-cli-contract.md`, `CODING_STANDARDS.md`, `skills/cobblesmith-setup/SKILL.md` — Add ADR 0004 changelog entry; update `CODING_STANDARDS.md` missing-key rule; update setup Shipped Skill for flat `doctor`/`authorize` and `--view full` (removing `--full`).

#### PR 2: Messages (+ `messages watch`)

- **Modify:**
  - `Sources/CobbleMessages/Reads/MessagesReadModels.swift`, `Sources/CobbleMessages/Reads/MessagesExtendedReadModels.swift`, `Sources/CobbleMessages/Reads/MessagesReadRendering.swift`, `Sources/CobbleMessages/Reads/MessagesReadService+Conversations.swift`, `Sources/CobbleMessages/Reads/MessagesReadService+Thread.swift`, `Sources/CobbleMessages/Reads/MessagesReadService+Targets.swift`, `Sources/CobbleMessages/Reads/MessagesReadService+Search.swift` — Migrate to `SmithPage<MessagesOutcomeExtras, ...>` (`automatedHidden`, non-granted `contactsAccess`); change read coverage warnings from exit `5` to exit `0` + `warnings`; reuse `MessageParticipant` on `MessageTurn.from` and `MessageItem.from`; remove Turn-level `at`; add `MessageReactionGroup` (`[{emoji, count, senders}]`); add `participantCount` (including self), deterministic `label` for untitled groups, and `latestMessageId`; accept `view: OutputView` (omitting silent `participants` and attachment `path`/`mime`/`fileSize` in `summary`); convert default-false booleans to `Bool?`.
  - `Sources/CobbleMessages/Watch/MessagesWatchModels.swift`, `Sources/CobbleMessages/Watch/MessagesWatchFrames.swift`, `Sources/CobbleMessages/Watch/MessagesWatchService.swift` — Update `message.upserted`/`updated` to emit the updated `MessageItem` (dropping per-frame `participants`), add `reaction.sender: MessageParticipant` on `reaction.upserted`/`deleted` (dropping per-frame `participants`), and keep `participants` on `conversation.updated`.
  - `Sources/CobbleMessages/Writes/MessagesWriteModels.swift`, `Sources/CobbleMessages/Writes/MessagesAdvancedWriteHelpers.swift`, `Sources/CobbleMessages/Writes/MessagesWriteService.swift` — Migrate to `SmithPage` and route all `MessagesWriteCommands` paths through `SmithRenderer` (eliminating direct `SmithJSON.encodeToString` bypasses); set `hasBatchPartialFailure` -> exit `5` on batch write failures.
  - `Sources/cobble/MessagesCommand.swift`, `Sources/cobble/MessagesHistoryCommands.swift`, `Sources/cobble/MessagesRoutes.swift`, `Sources/cobble/MessagesWriteCommands.swift`, `Sources/cobble/MessagesWatchCommand.swift` — Add `CobbleViewOptions` (`defaultView = .summary` on `owe`/`unread`/`recent`/`search`/`who`; `.full` on `thread`), remove `--participants` (folded into `--view full`).
  - `Sources/cobble/SchemaDescriptors+Domains.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift` — Update `messages.*` schemas, add Messages + `watch` contract validations, lock ≥ 65% `messages owe` byte reduction.
  - `Tests/CobbleMessagesTests/HostedMessagesTransportTests.swift`, `Tests/CobbleMessagesTests/MessagesAdvancedWritesAcceptanceTests.swift`, `Tests/CobbleMessagesTests/MessagesAdvancedWritesUnitTests.swift`, `Tests/CobbleMessagesTests/MessagesBatchCancellationTests.swift`, `Tests/CobbleMessagesTests/MessagesCoreReadsAcceptanceTests.swift`, `Tests/CobbleMessagesTests/MessagesCoreReadsUnitTests.swift`, `Tests/CobbleMessagesTests/MessagesEngineContractTests.swift`, `Tests/CobbleMessagesTests/MessagesExtendedReadsAcceptanceTests.swift`, `Tests/CobbleMessagesTests/MessagesExtendedReadsUnitTests.swift`, `Tests/CobbleMessagesTests/MessagesHardeningAcceptanceTests.swift`, `Tests/CobbleMessagesTests/MessagesReadsContractAcceptanceTests.swift`, `Tests/CobbleMessagesTests/MessagesSearchAndBatchEdgeTests.swift`, `Tests/CobbleMessagesTests/MessagesWriteAndWatchEdgeTests.swift`, `Tests/CobbleMessagesTests/MessagesWriteHostAcceptanceTests.swift`, `Tests/CobbleMessagesTests/MessagesWriteHostUnitTests.swift`.
  - `docs/adr/0005-the-consumer-owns-watch-state.md` & `skills/texting/SKILL.md` — Add ADR 0005 changelog entry and update Messages Shipped Skill.

#### PR 3: Mail (+ `mail index` Singletons)

- **Modify:**
  - `Sources/CobbleMail/MailModels.swift`, `Sources/CobbleMail/MailIndex.swift`, `Sources/CobbleMail/MailQueries.swift`, `Sources/CobbleMail/MailReader.swift`, `Sources/CobbleMail/MailBodyIndexService.swift`, `Sources/CobbleMail/MailDomain.swift` — Retire `MailResponseMeta` for `SmithPage<MailOutcomeExtras, ...>` (`syncedAt`, `newestDateReceived` emitted with warning only when `now() - latestTimestamp > 3600s` using injectable `now: @Sendable () -> Date = Date.init`; silent when fresh or `nil`); replace preserved `read`/`flagged` with `Bool?` `unread`/`flagged`; retain `account` on every item; rename `MailParticipant` wire key `displayName` -> `name`; truncate `summary` via `SmithTextTruncation` at 160 `Character`s (`summaryTruncated: true`) in `summary` view and omit `internetMessageId` (`--view full` / `get` / `read` / `thread` include `internetMessageId` and full `body` + `bodyDownloaded`/`bodyState`, omitting `summary` when `body` is present); default `--limit 25` on `mail search` and `mail threads` (with `--all` override).
  - `Sources/cobble/MailCommand.swift`, `Sources/cobble/SchemaDescriptorsMail.swift` — Add `CobbleViewOptions` (`defaultView = .summary` on `search`/`drafts list`; `.full` on `get`/`drafts get`/`read`/`thread`); render `mail index status|sync|rebuild` via `SmithRenderer.renderSingleton`; update `mail.*` schemas.
  - `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift` — Validate Mail list, lookup, and `mail index` singleton schemas; lock ≥ 45% `mail search` byte reduction.
  - `Tests/CobbleMailTests/MailBodyAndAttachmentsAcceptanceTests.swift`, `Tests/CobbleMailTests/MailBodyIndexAcceptanceTests.swift`, `Tests/CobbleMailTests/MailDisplayNameAndLimitTests.swift`, `Tests/CobbleMailTests/MailFoundationAcceptanceTests.swift`.
  - `docs/adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md` & `skills/mail/SKILL.md` — Add ADR 0011 changelog entry and update Mail Shipped Skill.

#### PR 4: Calendar

- **Modify:**
  - `Sources/CobbleCalendar/CalendarModels.swift`, `Sources/CobbleCalendar/CalendarRequestModels.swift`, `Sources/CobbleCalendar/CalendarWriteReceipt.swift`, `Sources/CobbleCalendar/CalendarService.swift`, `Sources/CobbleCalendar/CalendarService+Writes.swift` — Retire `CalendarMeta` for `SmithPage<CalendarOutcomeExtras, ...>` (`window`, `calendarsSkipped`, `calendarsRead` only on failure or `--view full`; delete `complete` true-default key); change incomplete Calendar reads (`CalendarService.swift`) from exit `5` to exit `0` + `warnings`; pass `view: OutputView` (`summary`: `id`, `title`, `start`, `end`, `allDay?`, `calendar`, `source`, `location?`, `isRecurring?`, `attendeeCount?`; `full`: adds `calendarId`, `availability`, `url?`, `notes?`, and `CalendarEventDetail` fields on `get`); keep `CalendarInfo.writable` and `CalendarWriteReceipt.deleted` as non-optional `Bool` and remove item `preservedEmptyArrayKeys`.
  - `Sources/cobble/CalendarCommand.swift`, `Sources/cobble/CalendarWriteCommands.swift`, `Sources/cobble/SchemaDescriptors+Domains.swift` — Add `CobbleViewOptions` (`defaultView = .summary` on lists, `.full` on `get`), fold `--notes` into `--view full`, update `calendar.*` schemas.
  - `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift`, `Tests/CobbleCalendarTests/CalendarEdgeCaseTests.swift`, `Tests/CobbleCalendarTests/CalendarParticipantLookupTests.swift`, `Tests/CobbleCalendarTests/CalendarReadsAcceptanceTests.swift`, `Tests/CobbleCalendarTests/CalendarReadsUnitTests.swift`, `Tests/CobbleCalendarTests/CalendarWriteVerificationTests.swift`, `Tests/CobbleCalendarTests/CalendarWritesAcceptanceTests.swift`, `Tests/CobbleCalendarTests/CalendarWritesUnitTests.swift`, `Tests/CobbleCalendarTests/WarmCalendarCacheAcceptanceTests.swift` — Lock ≥ 30% `calendar week` byte reduction.
  - `skills/calendar/SKILL.md` — Update Calendar Shipped Skill (line-1 `window`/`calendarsSkipped`/`warnings`, exit `0` coverage gaps, `--view full`).

#### PR 5: Contacts

- **Modify:**
  - `Sources/CobbleContacts/ContactsModels.swift`, `Sources/CobbleContacts/ContactsService.swift`, `Sources/CobbleContacts/ContactsService+Writes.swift` — Retire `ContactsMeta` for `SmithPage<ContactsOutcomeExtras, ...>` (`cardsScanned` on `duplicates`; drop `truncated`); pass `view: OutputView` (`summary` omits redundant `givenName`/`familyName` and duplicate raw phone `value` when equal to `normalized`; `full` includes them, plus `ContactsFullCard` on `get`); keep `ContactsDeleteReceipt.deleted` as non-optional `Bool` and `ContactsUpdateReceipt.changedFields` as non-optional `[String]`.
  - `Sources/cobble/ContactsCommand.swift`, `Sources/cobble/SchemaDescriptors+Domains.swift` — Add `CobbleViewOptions` (`defaultView = .summary` on `find`, `.full` on `get`), update `contacts.*` schemas.
  - `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleContactsTests/ContactsAcceptanceTests.swift`, `Tests/CobbleContactsTests/ContactsCreateVerificationTests.swift`, `Tests/CobbleContactsTests/ContactsEdgeCaseTests.swift`, `Tests/CobbleContactsTests/ContactsSchemaContractTests.swift`, `Tests/CobbleContactsTests/ContactsUnitTests.swift`, `Tests/CobbleContactsTests/WarmSharedCachesAcceptanceTests.swift`.
  - `skills/contacts/SKILL.md` — Update Contacts Shipped Skill.

#### PR 6: Reminders

- **Modify:**
  - `Sources/CobbleReminders/RemindersModels.swift`, `Sources/CobbleReminders/RemindersContainerModels.swift`, `Sources/CobbleReminders/RemindersReceipts.swift` — Retire `RemindersMeta` for `SmithPage<RemindersOutcomeExtras, ...>` (`fidelity` only when `!= .sqliteFull`, `storesSkipped`, `window`; drop `storesRead`); unify multi-ID write partial failures to exit `5` (instead of `1` vs. `5`); keep skipped-store reads at exit `0` + `warnings`; pass `view: OutputView` onto `ReminderRecord` (`summary`: `id`, `title`, `listId`, `listTitle`, `account?`, `section?`, `parentId?`, `parentTitle?`, `completed?`, `dueDate?`, `allDay?`, `priority?`, `flagged?`, `urgent?`, `tags?`, `openSubtaskCount?`, bounded 500-char `notes?` + `notesTruncated?` via `SmithTextTruncation`; `full` / `get`: adds full `notes`, `subtasks`, `attachments`, `alarms`, `earlyReminders`, `recurrence`, `richLinks`, `url`, `messagingHandles`, `assignment`, `deepLink`, `startDate`, `completionDate`, plus smart-list `filterEncoding` and template `sections`/`itemTitles`); convert default-false booleans to `Bool?` and drop `preservedEmptyArrayKeys = ["subtasks"]`.
  - `Sources/cobble/RemindersReadCommands.swift`, `Sources/cobble/RemindersWriteCommands.swift`, `Sources/cobble/RemindersContainerWriteCommands.swift`, `Sources/cobble/RemindersAdvancedWriteCommands.swift`, `Sources/cobble/SchemaDescriptors+Apps.swift` — Add `CobbleViewOptions` (`defaultView = .summary` on lists, `.full` on `get`/`export`), fold `--full-notes` into `--view full`, update `reminders.*` schemas.
  - `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift`, `Tests/CobbleRemindersTests/RemindersLazyAlertEdgeTests.swift`, `Tests/CobbleRemindersTests/RemindersListExclusionEdgeTests.swift`, `Tests/CobbleRemindersTests/RemindersPermissionsAcceptanceTests.swift`, `Tests/CobbleRemindersTests/RemindersPrivateWritesAcceptanceTests.swift`, `Tests/CobbleRemindersTests/RemindersPrivateWritesUnitTests.swift`, `Tests/CobbleRemindersTests/RemindersPublicWritesAcceptanceTests.swift`, `Tests/CobbleRemindersTests/RemindersPublicWritesUnitTests.swift`, `Tests/CobbleRemindersTests/RemindersReadAndPreviewEdgeTests.swift`, `Tests/CobbleRemindersTests/RemindersReadsAcceptanceTests.swift`, `Tests/CobbleRemindersTests/RemindersReadsUnitTests.swift`, `Tests/CobbleRemindersTests/RemindersRecurringCompletionEdgeTests.swift`, `Tests/CobbleRemindersTests/RemindersTargetedGetTests.swift`, `Tests/CobbleRemindersTests/RemindersWriteReadbackEdgeTests.swift` — Lock ≥ 50% `reminders today` byte reduction.
  - `skills/reminders/SKILL.md` — Update Reminders Shipped Skill.

#### PR 7: Photos

- **Modify:**
  - `Sources/CobblePhotos/Models/PhotosModels.swift`, `Sources/CobblePhotos/Models/PhotosAssetDetailModels.swift`, `Sources/CobblePhotos/Models/PhotosWriteAndExportModels.swift`, `Sources/CobblePhotos/PhotoEXIFInfo.swift`, `Sources/CobblePhotos/PhotosService.swift`, `Sources/CobblePhotos/PhotosService+Queries.swift`, `Sources/CobblePhotos/PhotosService+Writes.swift`, `Sources/CobblePhotos/PhotosService+Export.swift` — Retire `PhotosMeta` for `SmithPage<PhotosOutcomeExtras, ...>` (`libraryPath` emitted only for non-system `--library`, deleting `isSystemLibrary` true-default key); delete dead `PhotosOutput.preservedFalseKeys` and stop emitting `dryRun: false` on reads; pass `view: OutputView` (`PhotoAssetSummary` `summary` omits `uti`, `keywords`, `rating`, `isHidden`, `burstCount`, `location`, omits `scope` when `"personal"`, and deletes redundant `isShared`; `PhotoAlbumInfo` `summary` omits `participants` and duplicate `folderPath`; `full` / `get` adds them plus `PhotoAssetDetail` fields); keep meaningful falses (`PhotoLibraryInfo.isSystemLibrary`, `PhotoExportReceipt.exists`/`degraded`, `PhotoEXIFInfo.flashFired`) as non-optional `Bool` on their owning structs.
  - `Sources/cobble/PhotosCommand.swift`, `Sources/cobble/PhotosRichReadCommands.swift`, `Sources/cobble/PhotosExportCommand.swift`, `Sources/cobble/PhotosWriteCommands.swift`, `Sources/cobble/SchemaDescriptors+Apps.swift` — Add `CobbleViewOptions` (`defaultView = .summary` on lists, `.full` on `get`), update `photos.*` schemas.
  - `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift`, `Tests/CobblePhotosTests/PhotosDecodersClusterTests.swift`, `Tests/CobblePhotosTests/PhotosDecodersUnitTests.swift`, `Tests/CobblePhotosTests/PhotosExportUnitTests.swift`, `Tests/CobblePhotosTests/PhotosHardeningUnitTests.swift`, `Tests/CobblePhotosTests/PhotosQueryOrderingTests.swift`, `Tests/CobblePhotosTests/PhotosQueryScopeSizeAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosRichReadReviewTests.swift`, `Tests/CobblePhotosTests/PhotosSchemaResolverTests.swift`, `Tests/CobblePhotosTests/PhotosStage1AcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosStage1DiscoveryAndCLIAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosStage2DecodersAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosStage2ExportAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosStage2WritesAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosUnnamedClustersAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosWritesUnitTests.swift`, `Tests/CobblePhotosTests/Stage2WritesSupport.swift` — Lock ≥ 30% `photos query` byte reduction.
  - `skills/photos/SKILL.md` — Update Photos Shipped Skill.

#### PR 8: Memos / Transcription, Legacy Bridge Removal & Final Docs

- **Modify:**
  - `Sources/CobbleTranscription/VoiceMemosModels.swift`, `Sources/CobbleTranscription/TranscriptionModels.swift`, `Sources/CobbleTranscription/VoiceMemosService.swift`, `Sources/CobbleTranscription/TranscriptionService.swift`, `Sources/CobbleTranscription/LiveTSRPVoiceMemosStore.swift` — Pass `view: OutputView` (`VoiceMemoSummary` moves `uniqueId` to `full`; `VoiceMemoTranscriptResult` and `TranscriptionResultItem` move `segments` to `full`; preserve `false` on `local` and `hasEmbeddedTranscript` natively; preserve empty `text: ""` for silent recordings); default `--limit 25` on `memos list`/`search` (with `--all` override).
  - `Sources/cobble/MemosCommand.swift`, `Sources/cobble/TranscribeCommand.swift`, `Sources/cobble/CommandRoute.swift`, `Sources/cobble/SchemaDescriptors+Apps.swift` — Migrate `MemosCommand` and `TranscribeCommand` from `CommandRoute.response` onto `SmithPage` / `SmithRenderer` (changing multi-file `transcribe` partial failures from exit `1` in `CommandRoute.response` to exit `5`); keep `--words` on `transcribe`; update `memos.*` and `transcribe` schemas.
  - `Sources/SmithCore/SmithJSON.swift` — Delete legacy `SmithMeta`, `SmithEnvelope`, `SmithResponseEnvelope`, `SmithJSONModel` keep-list protocol, and `compactValue` global tree compaction now that all domains use `SmithRenderer` and Foundation `JSONEncoder`.
  - `Tests/CobbleTranscriptionTests/BatchAndExportAcceptanceTests.swift`, `Tests/CobbleTranscriptionTests/DiarizationAcceptanceTests.swift`, `Tests/CobbleTranscriptionTests/LocalTranscriptionAcceptanceTests.swift`, `Tests/CobbleTranscriptionTests/TranscriptionEdgeCaseTests.swift`, `Tests/CobbleTranscriptionTests/VoiceMemosAcceptanceTests.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift`, `Tests/SmithCoreTests/SmithJSONModelAndSchemaAcceptanceTests.swift`.
  - `skills/transcribe/SKILL.md` & `README.md` — Update Transcribe Shipped Skill and top-level `README.md` CLI examples.

---

## Numbered Acceptance Scenarios

Each scenario maps to a deterministic automated test locked before implementation of its owning PR.

1. **S-01 — One-item-per-line single-JSON layout on `stdout`:** Running any list, lookup, or write command with 2+ items writes one valid JSON document to `stdout` with non-default outcome/domain keys sorted alphabetically and `"results":[` last on line 1, one minified JSON item with sorted keys per subsequent line, `]}` on the final line, and empty `stderr`.
2. **S-02 — Empty results collapse without ambiguity:** Running a list command that matches zero records with no warnings writes `{"results":[]}\n` on `stdout`, empty `stderr`, and exits `0`; when a coverage warning is present on an empty result, line 1 includes `"warnings":[...]` before `"results":[]`.
3. **S-03 — Flat singletons and no top-level `error` key collision:** Running `doctor`, `authorize`, `stop-host`, `mail index status`, `mail index sync`, or `mail index rebuild` writes one flat minified JSON object with no `results` wrapper; a schema contract test verifies no singleton schema allows a top-level `"error"` property.
4. **S-04 — Build info removed from success paths and preserved on diagnostics/errors:** Successful list, lookup, and write outputs omit `command`, `version`, and `commit`; `cobble doctor` and fatal `{"error":{...}}` outputs include `version` and `commit`, while inline per-item errors inside batch `results` omit `version` and `commit`.
5. **S-05 — Foundation-native compaction eliminates global key leakage:** A Photos read never emits `"dryRun":false`; a Calendar read never emits `"calendarsSkipped":[]` or `"complete":true`; an open Reminder in `summary` omits `"completed":false`, `"flagged":false`, `"urgent":false`, `"allDay":false`, `"notesTruncated":false`, and `"subtasks":[]`; meaningful falses (`SmithErrorPayload.retrySafe:false`, `DoctorReport.healthy:false`, `MailEmailItem.bodyDownloaded:false`, `VoiceMemoSummary.local:false`, `VoiceMemoSummary.hasEmbeddedTranscript:false`) are preserved; silent-recording `text: ""` is preserved; passing removed `--full` fails with usage exit `2`.
6. **S-06 — Read coverage gaps exit `0` with line-1 `warnings` and domain keys:** When a Calendar selection has a failing Calendar (`calendarsSkipped` + `calendarsRead` populated), when one of several Reminders stores cannot be read (`storesSkipped`), or when Messages runs with degraded Contacts access (`contactsAccess != "granted"`), the command exits `0` with `"warnings":[...]` and domain keys on line 1 and returns all usable items (with no `partial` key). Reminders reads without Full Disk Access are not a coverage gap: they fail closed with exit `4` (`full_disk_access_required`).
7. **S-07 — Batch partial failures exit `5` with `results`:** When a multi-ID batch write (`reminders complete`, `messages mark-read`) or multi-file `transcribe` succeeds on some items and fails or ends as an **Uncertain Write** on others, the command exits `5` with `"results":[...]` containing per-item **Write Receipts** or errors (no `partial` key on line 1; distinguishable from exit-`5` fatal `{"error":{...}}` by root key `"results"` vs. `"error"`).
8. **S-08 — Mail stale-index threshold contract:** With injected `now`, when `now() - latestTimestamp <= 3600s` or `latestTimestamp == nil`, `cobble mail search` emits no freshness fields on line 1; when `now() - latestTimestamp > 3600s`, line 1 emits `"syncedAt"`, `"newestDateReceived"`, and warning `"Mail index last updated at <ISO8601> (>1h ago)."` while exiting `0`. `cobble doctor` continues to report the full five-field `indexFreshness`.
9. **S-09 — Mail `summary` vs. `--view full`, grapheme truncation, default limit, and ADR 0011 `account`:** `cobble mail search` defaults to `--limit 25`, emits `account` on every **Email**, omits `internetMessageId` and false `read`/`flagged` keys (emitting `"unread":true` / `"flagged":true` only when true), uses `sender: {"handle", "name?"}`, and truncates `summary` > 160 Swift `Character`s via `SmithTextTruncation` with `"summaryTruncated":true` without splitting emoji. Passing `--view full` restores `internetMessageId` and un-truncated `summary`.
10. **S-10 — Messages `owe` `summary` vs. `--view full` and one-turn write readiness:** On an untitled 26-person group **Conversation** with 2 active speakers and 3 identical 😂 **Reactions**, `cobble messages owe` omits the 24 silent participants, emits `"participantCount":26` (including self), emits deterministic `"label"` (leaving `"title"` absent), emits `"latestMessageId"`, puts `"from":{"handle":"...","name":"..."}` on each **Turn** with no Turn-level `at`, groups reactions as `[{"count":3,"emoji":"😂","senders":[...]}]`, and trims attachment `path`/`mime`/`fileSize`. Passing `--view full` restores full `participants` and attachment metadata; `messages thread` defaults to `full`.
11. **S-11 — Messages `watch` adopts the updated `MessageItem` and `MessageParticipant` shape:** `cobble messages watch` emits NDJSON frames on `stdout` (`ready`, `message.upserted`, `message.updated`, `message.deleted`, `reaction.upserted`, `reaction.deleted`, `conversation.updated`, `conversation.deleted`, `warning`), emits `MessageParticipant` (`from`) and grouped `MessageReactionGroup` on `message.*` frames without per-frame `participants`, emits `reaction.sender` on `reaction.*` frames without per-frame `participants`, and keeps `participants` on `conversation.updated`.
12. **S-12 — `authorize` and `doctor` preserve all distinct macOS TCC states:** `cobble authorize` emits flat `{manualSteps, newlyGranted, ok, permissions, prompted}` preserving `granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, and `unknown`; `cobble doctor` defaults to `summary` (omitting `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, `bundledSkills`) and includes them under `--view full`.
13. **S-13 — Five remaining domains honor `--view summary|full` and default limits:** `calendar`, `contacts`, `reminders`, `photos`, and `memos`/`transcribe` omit their `full`-only fields in `summary` (`segments` on transcripts, `notes`/`availability`/`calendarId` on Calendar, `subtasks`/`attachments`/`alarms` on Reminders, `uti`/`keywords`/`location` on Photos) and emit them under `--view full`; `PhotoAssetSummary` removes `isShared` in both views; `memos list`/`search` default to `--limit 25`.
14. **S-14 — Full `cobble schema` Draft 2020-12 contract compliance:** `cobble schema <target>` with `--view summary` and `--view full` emits valid Draft 2020-12 schemas that validate representative list, lookup, write, singleton, and `watch` fixture responses across all seven domains via `JSONSchemaChecker`.
15. **S-15 — Locked UTF-8 byte-budget reductions:** `Tests/CobbleSchemaContractTests/OutputTokenBudgetTests.swift` passes all post-cutover ceiling assertions across `messages owe` (≥ 65%), `reminders today` (≥ 50%), `doctor` (≥ 50%), `mail search` (≥ 45%), `authorize` (≥ 40%), `calendar week` (≥ 30%), and `photos query` (≥ 30%).

### Scenario-to-Test Mapping

| Scenarios | Owning PR | Test File | Fixture / Test Double |
| :--- | :---: | :--- | :--- |
| S-01, S-02, S-03, S-04, S-05, S-12 | PR 1 | `Tests/SmithCoreTests/CoreFoundationAcceptanceTests.swift`, `DoctorAuthorizeAcceptanceTests.swift`, `Tests/CobbleSchemaContractTests/SchemaContractTests.swift` | Stub `SystemEnvironment` with all 9 TCC states; `SmithRenderer` unit fixtures |
| S-06 (Messages), S-07 (Messages), S-10, S-11 | PR 2 | `Tests/CobbleMessagesTests/MessagesCoreReadsAcceptanceTests.swift`, `MessagesWriteAndWatchEdgeTests.swift`, `MessagesAdvancedWritesAcceptanceTests.swift` | Fake `MessagesReadEngine` with 26-member untitled group + degraded `ContactResolver` + fake `Watch` stream |
| S-03 (`mail index`), S-08, S-09 | PR 3 | `Tests/CobbleMailTests/MailFoundationAcceptanceTests.swift`, `MailDisplayNameAndLimitTests.swift`, `MailBodyIndexAcceptanceTests.swift` | In-memory SQLite `Envelope Index` fixture + injected `now` clock (`+30m` fresh vs. `+2h` stale) |
| S-06 (Calendar), S-13 (Calendar) | PR 4 | `Tests/CobbleCalendarTests/CalendarReadsAcceptanceTests.swift`, `CalendarWritesAcceptanceTests.swift` | Stub `CalendarStore` with 1 failing Calendar and Event detail fixtures |
| S-13 (Contacts) | PR 5 | `Tests/CobbleContactsTests/ContactsAcceptanceTests.swift`, `ContactsSchemaContractTests.swift` | Stub `ContactsRepository` with full/compact card fixtures |
| S-05 (Reminders), S-06 (Reminders), S-07 (Reminders), S-13 (Reminders) | PR 6 | `Tests/CobbleRemindersTests/RemindersReadsAcceptanceTests.swift`, `RemindersPublicWritesAcceptanceTests.swift` | Stub Reminder store (fail-closed read without Full Disk Access + batch Uncertain Write receipt) |
| S-05 (Photos), S-13 (Photos) | PR 7 | `Tests/CobblePhotosTests/PhotosStage1AcceptanceTests.swift`, `PhotosStage2WritesAcceptanceTests.swift` | Stub `PhotosLibraryEngine` (system vs. non-system `--library`, shared vs. personal assets) |
| S-05 (Memos), S-07 (Transcribe), S-13 (Memos) | PR 8 | `Tests/CobbleTranscriptionTests/BatchAndExportAcceptanceTests.swift`, `VoiceMemosAcceptanceTests.swift` | Stub `VoiceMemosStore` (silent `text: ""`, 30+ memos for default `--limit 25`) + failing second audio file |
| S-14, S-15 | PR 1–PR 8 | `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `OutputTokenBudgetTests.swift` | Golden fixtures in `Tests/CobbleSchemaContractTests/Fixtures/` (tightened per PR) |

### Verification Plan

- **Compilation / Build:** `swift build` (runs SwiftLint build plugin; zero errors).
- **Unit, Acceptance & Contract Tests:** `swift test` (all 12 test targets, including `Tests/CobbleSchemaContractTests/` validating every schema target in both `summary` and `full` views and `OutputTokenBudgetTests`).
- **Static Analysis & Linting (matching CI `.github/workflows/ci.yml`):** `swiftlint --strict` and `swift package plugin --allow-writing-to-package-directory swiftlint --strict`.
- **Live macOS Verification (through signed `Cobblesmith.app` Permission Host per `CODING_STANDARDS.md`):**
  - Install rebuilt `Cobblesmith.app` via `scripts/install-macos.sh` and pipe every command below into `jq .` and `python3 -m json.tool` (asserting empty `stderr`):
    - `cobble doctor` -> exit `0`, flat JSON with `version`/`commit`/`healthy`, omitting `entitlements`/`bundledSkills`.
    - `cobble doctor --view full` -> exit `0`, flat JSON including `entitlements` and `bundledSkills`.
    - `cobble messages owe --limit 5` -> exit `0`, line-1 `{"results":[`, one **Conversation** per line, `latestMessageId` and `from: {handle, name?}` present.
    - `cobble mail search --account <alias> "is:unread"` -> exit `0`, ≤ 25 **Emails**, every item carrying `account`, omitting `internetMessageId` and `read`/`flagged` false keys.
    - `cobble calendar week`, `cobble reminders today`, `cobble photos query --limit 5` -> exit `0`, line-1 non-default keys only, zero `"dryRun":false` or `"calendarsSkipped":[]`.
    - `cobble mail get --account <alias> <well-formed-nonexistent-id>` -> exit `3`, `{"error":{"code":"email_not_found",...,"version":"...","commit":"..."}}`.
    - `cobble messages watch --events message.upserted` -> valid NDJSON `ready` + `message.upserted` frames using `MessageParticipant` and `MessageReactionGroup`.
