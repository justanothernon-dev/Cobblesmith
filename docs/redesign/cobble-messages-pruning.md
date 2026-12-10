# Messages Beeper-First Redesign and Domain Pruning (`CobbleMessages`)

- **Author:** justanothernon-dev
- **Status:** Proposed (Round 2 Cross-Model Verification Resolved)
- **Date:** 2026-12-09

---

## Overview

`CobbleMessages` and its CLI layer (`7,676` lines across `44` Swift files in `Sources/CobbleMessages/`, `1,024` lines across `6` `Sources/cobble/Messages*.swift` files, and `130` lines in `Sources/cobble/SearchHostSources+Messages.swift` = `8,830` production lines across `51` files, plus `6,629` test lines across `43` tracked Swift files in `Tests/CobbleMessagesTests/` at commit `a4853c9efae2`) grew around pinned `beeper/platform-imessage` (`0.26.6`, `BetterSwiftAX 0.5.0`) by accumulating custom SQLite search/metadata queries, duplicate read and write services, shadow constructors, a `936`-line multi-process secondary-`Messages.app` tracker, and stale CLI flags.

Benchmarks on a large multi-thousand-**Conversation** macOS 27.2.1 store, pinned `platform-imessage 0.26.6` fixture proofs, two parallel 8-subagent `xhigh` Goldfish brainstorms, a 5-lens Round 1 review, and a 4-track Round 2 verification pass established a clear Beeper-first boundary: **let `beeper/platform-imessage 0.26.6` own Apple Messages decoding, search, UI automation, retries, and live events; keep `CobbleMessages` strictly to the thin agent-CLI layer covering what Beeper does not provide.**

**Explicit landing order (prerequisite):** This pull request **rebases after the Core-first PR** ([cobble-calendar-phone-core-pruning.md](./cobble-calendar-phone-core-pruning.md), planned `ADR 0018`), which retires `CobbleSchemas` (Charter Rule 12) and **Scope Tokens** (Charter Rule 11), retains and hardens the Unix domain socket **Permission Host**, consolidates `DomainDescriptor.init` with `allowDirect: Bool = false` and 3-arg `inspectDiagnostics`, and consolidates `SmithIdentity` onto `PhoneNumberKit 5.0.15`. Landing after Core removes all dual-base `CobbleSchemas` / `ScopePolicy` / `inspectDiagnosticsWithView:` branching; Slice 1 explicitly overrides Messages from Core's transitional `allowDirect: true` to `allowDirect: false`. At rebase onto Core, verify that standalone behavior assertions previously in `Tests/CobbleSchemaContractTests/` (doctor omission, `owe`/`who`/`watch` empty-title checks, and the existing relative `owe` byte-ceiling check) are preserved in `Tests/CobbleMessagesTests/`.

Using the domain terms in [GLOSSARY.md](../../GLOSSARY.md) and the shared rules in [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md) (Rules 1–6 and 8–12; Rule 7 for **Semantic Index** scans is explicitly parked for the separate end-of-charter pass), this redesign lands as **five independently compilable, green-tested slices** (`swift build --build-tests && swift test` passes after every slice).

### Reconciled Code-Cut Ledger (Estimated Net Deltas Against `51` Prod / `43` Test Files)

| Slice / Area | Measured Baseline Removed (Prod) | Relocated Once | Est. New / Rewritten (Prod) | Est. Net Prod Delta | Prod File Delta | Est. Net Test Delta (`43` → `37`) |
| --- | ---: | ---: | ---: | ---: | :---: | ---: |
| **Slice 1:** Host-only cutover (`allowDirect: false`), lease-safe single-PID secondary lifecycle (`SecondaryInstance/` `4 → 1` file), `PhoneNumberKit 5.0.15` handle normalization, config cleanup, `MessagesAsyncBridge` & `attemptWriteProbeForTesting` removal, unified `SQLiteChatStore.mapDatabaseError` (all 4 error classes), and all Slice-1 consumer/test migrations | `−875` | `117` (`MessagesWatchBroadcaster` → `Watch/`) | `+145` (correlated launch provenance, held-inode `flock` guard on both live & recovery paths, legacy `secondaryMessages` + `secondaryProcesses` migration, sync bounded `onForceCleanup`, 4-class SQLite error mapping) | **`−730`** | `−2` (`−3`, `+1`) | **`−380`** (`−1` file: `FixtureSecondaryMessagesRuntime.swift`) |
| **Slice 2:** Beeper-first Reads (`hydrateCandidates`, `MessagesExtendedReadStore`, dead search fallback, `--skip-reaction-only`, 5-day buffer/`windowEmpty`, automated-sender hiding, PNG SQLite fallback, unscoped-search reactions), lazy `limit + 1` paging (+ undated tail on `recent`), bounded 2-**Turn** preview (up to `100` **Messages** + `olderCursor`), deterministic first-3-members untitled group `label`, classic/custom **Reaction** fidelity (preserving `"sticker": "🖼️"`), `--view full` links/RCS buttons, indexed targets & `Reads/` merge (`16 → 9` files) | `−740` | `0` | `+185` (lazy `limit + 1` paging w/ edited-chat merge & undated `recent` tail, bounded lookahead across edits/ties + `olderCursor`, empty-page tie recovery & raw advance, 6-line hex PNG decode, `links`/`buttons` projection, `owe` retraction & lookahead fix) | **`−555`** | `−7` (`−7`, `0`) | **`−220`** (`−2` files: `MessagesLatestMessageIdTests.swift`, `FixtureMessagesExtendedReadStore.swift`) |
| **Slice 3:** Live-only Beeper `watch` (`--after-rowid` & `SQLiteChatStore+Watch.swift` deleted; live row-ID retargeted to bare-GUID `messageRowIds(guids:)`), shared `MessagesReadRendering`, `.read`-only patch filter, pre-subscribe `--chat`, batch-correlated typed reaction removal, generation-guarded async debounce flush, bounded pre-filtered queue + terminal `watch_buffer_overflow` (`exit 5`) | `−255` | `0` | `+80` (`.read` filter, typed batch correlation + unkeyed warning, generation-checked flush across `await`, bounded filtered queue w/ deliverable overflow frame) | **`−175`** | `−1` (`−1`, `0`) | **`−200`** (`−1` file: `FixtureMessagesWatchStore.swift`) |
| **Slice 4:** Single `MessagesWriteService`, drop `writeReadEngine`, `sendReply`/`EngineReplyOutcome.swift`, `MessagesAdvancedWriteModels.swift`, `MessagesAdvancedWriteService.swift`, `MessagesAdvancedWriteHelpers.swift`; delete `--dry-run`, `timedTarget`, `ensureWritePermissions()` SQLite open, 3-step `mark-read` ladder & `love`/`haha`; keep full file/sender/root post-send verifier, positive storage membership + single-chat SDK check, 3-state `ConversationReadObservation`, mixed-unit-safe covering-index `--expect-latest` + `attributedBody`, pre/post `chat.db` reaction proof, sequential **Write Lane** `batch()`, narrowed `new`, and hosted `load-attachment` | `−580` | `0` | `+215` (passive AX check, positive membership + part + multi-chat guard, file/sender/root verifier, pre/post reaction DB proof + skin-tone refusal, pending/errored `undo-send` refusal, 3-state unread probe, mixed-unit covering-index `--expect-latest`, `load-attachment`, narrowed `new`) | **`−365`** | `−4` (`−4`, `0`) | **`−150`** (`−1` file: `FixtureMessagesAdvancedWriteEngine.swift`) |
| **Slice 5:** Narrow `public` API to verified `cobble` client inventory, `Encodable`-only output DTOs, `MessageItem.at`, delete `decodeError`, `MessagesHandle.swift`, `MessagesTimeParser` & `ThreadRead`, `ISO8601Format()`, SQLite helper dedup, test consolidation (`FixtureSQLiteChatDB` & `FixtureLineCollector`, fold 3 micro-files), ADRs, `README.md`, `CODING_STANDARDS.md` & **Shipped Skill** | `−360` | `0` | `+40` (shared test helpers & doc updates) | **`−320`** | `−1` (`−1`, `0`) | **`−340`** (`−3` folded, `+2` created) |
| **Total (`CobbleMessages` + `Sources/cobble/Messages*`)** | **`−2,810`** | **`117`** | **`+665`** | **`−2,145` (−24.3% of `8,830`)** | **`−15` (`51 → 36`)** | **`−1,290` (`43 → 37`)** |

*(Counts exclude `docs/`, `skills/`, `README.md`, and the `276` `Sources/CobbleSchemas/` lines already deleted by prerequisite Core `ADR 0018`. Zero `Package.swift` or `Package.resolved` changes.)*

---

## Terms & Exit-Code Legend

This specification uses the ubiquitous language in [GLOSSARY.md](../../GLOSSARY.md) (**Conversation**, **Message**, **Turn**, **Thread Root**, **Reaction**, **Handle**, **Contact Card**, **Contact Resolution**, **Permission Host**, **Write Lane**, **Write Receipt**, **Uncertain Write**, **Shipped Skill**, **Semantic Index**; `chat`/`thread` appear only in SQLite/SDK symbol names) plus:
- **Core-first PR (planned `ADR 0018`):** [cobble-calendar-phone-core-pruning.md](./cobble-calendar-phone-core-pruning.md), a prerequisite base that deletes `CobbleSchemas` and **Scope Tokens**, keeps the hardened Unix socket **Permission Host**, introduces `DirectExecutionPolicy`, `CommandRoutingPolicy`, and single-init `DomainDescriptor` (`allowDirect: Bool = false`, 3-arg `inspectDiagnostics`), and consolidates `SmithIdentity` onto `PhoneNumberKit 5.0.15`.
- **Slice:** One independently compilable, green-tested commit boundary (`swift build --build-tests && swift test` passes at every slice boundary).
- **Classic Tapback vs. Custom Emoji & Sticker Reactions:** The six built-in Apple Messages tapbacks (`associated_message_type` `2000..2005`, serialized as Beeper's exact six canonical keys `heart`, `like`, `dislike`, `laugh`, `emphasize`, `question`), custom emoji **Reactions** (`associated_message_type = 2006`, serialized as literal Unicode emoji such as `😂` or `❤️`), and sticker tapbacks (`associated_message_type = 2007`/`3007`, displayed as `"🖼️"` on read/watch via `isEmoji == false` while SIP-on sticker writes remain refused with `exit 2`).
- **Offloaded Attachment:** An Apple Messages attachment stored in iCloud whose local file is not finished or not readable on disk (`loading: true` on reads).

Exit codes remain strictly uniform across `cobble messages`: `0` (verified success), `2` (usage error, invalid config, or SIP-on refusal), `3` (target, **Message**, or file not found), `4` (pre-dispatch permission, screen-lock, `direct_not_allowed`, outgoing-only unread verification refusal, or `--expect-latest` staleness guard), `5` (runtime failure, batch partial failure, watch overflow, or **Uncertain Write** with `results[]`), `10` (ambiguous target with `candidates[]`).

---

## The Problem

Empirical checks on a large multi-thousand-**Conversation** macOS 27.2.1 database, pinned `platform-imessage 0.26.6` fixture execution, and multi-lens Goldfish reviews exposed six architectural problems:

1. **Custom SQLite layers that are slower and drift from macOS 27.2.1:**
   - Custom filtered search (`hydrateCandidates` + `indexedSearchRows`, `155` lines) runs `3+` full `api.getMessage` round-trips per candidate row (initial unpaired observations showed ~`5×` higher latency than native `searchMessages`; a paired same-**Conversation** rare/common/absent comparison is required pre-merge).
   - On macOS 27.2.1, Apple Messages leaves `date_retracted = 0` on unsent **Messages** (encoding retracted part indices in `message_summary_info` `rp` plus `date_edited > 0`), stores `text IS NULL` with `attributedBody IS NOT NULL` on a meaningful share of recent incoming **Messages** (dropping `--expect-latest` preview text), stores non-empty `display_name` on some one-to-one (`style = 45`) **Conversations** (polluting `titledConversations`), and triggers a temporary B-tree sort (`~64 ms` on a large group **Conversation**) when `--expect-latest` wraps `m.date` in `CASE WHEN` or orders by `m.ROWID` instead of Apple's covering-index pair `(j.message_date, j.message_id)` (`<1 ms`, zero sort).
   - `SQLiteChatStore.resolveAttachmentLocalPath` opens a fresh SQLite snapshot per `.png` attachment even though Beeper's `asset://$accountID/<hex>` URL already hex-encodes the exact UTF-8 disk path.
   - `SQLiteChatStore.normalizedHandle` calls `SmithIdentity.canParseSamplePhoneNumber`, reloading `PhoneNumberMetadata.json` (`~11.5 ms` each) and hardcoding `"US"`.
2. **Full-catalog O(N) enumeration and unbounded default Turn dumps:**
   - `unread`, `recent`, and `owe` call `listConversationsWithWarnings()`, paginating the entire **Conversation** catalog before applying `--limit` (taking nearly `2 s` warm for `recent --limit 1` on a large store).
   - `thread <name>` and `search --in <name>` fall back to full `listConversations()` even after handle lookup (`~16×` slower than GUID lookup); `watch --chat` and unknown write targets also enumerate every **Conversation**; `new` scans all `chat_handle_join` memberships up to `13` times.
   - The 5-day active buffer hides **Turns** on the majority of older unread **Conversations** (`windowEmpty: true, turns: []`), while removing it without a bounded message ceiling allows a single long one-way **Turn** (hundreds of consecutive **Messages**) to burn tens of thousands of tokens on a routine `unread` call even though typical 2-**Turn** streaks are only a few **Messages**.
3. **Verified correctness and write-safety defects:**
   - **False **Uncertain Writes** on recovered retries:** Live testing proved `react 😂` failed on Beeper attempt 1 (`characterPickerPopover not found`), retried and **succeeded** in `chat.db`, yet Cobblesmith's process-wide `session.takeReports()` returned `exit 5` (`status: "uncertain"`).
   - **Classic vs. custom **Reaction** collision & mapper removal quirk:** Real bubbles carry both classic `HA HA` (`2003`) and custom `😂` (`2006`); `MessagesFormatting.tapbackEmoji` collapsed them into `{"count": 2, "emoji": "😂"}`, while upstream `MessageMapper+Associated.swift:73–95` removes the first reaction by participant rather than by key and `PlatformAPI.waitForMessageSend(..., reactionsOnly: true)` does not check reaction key or add/remove direction.
   - **Batch UI collision & swallowed exit-4 guards:** The 20-line unstructured `timedTarget` 15-second race abandons Beeper's still-running `sendReadReceipt` UI task and starts the next target against hidden `Messages.app`, while `batch()` turns exit-4 permission guards into exit-5 per-target `failed` loops.
   - **Write-target membership & concurrent send hazards (fixture-proved):** `PlatformAPI.getMessage(threadID:messageID:)` queries by GUID globally (returning a **Message** from Conversation A when queried via Conversation B), `resolveMessageReference` echoes nonexistent part suffixes like `_99`, and `waitForSentMessageIDs` can return an unrelated concurrent outgoing row (for files, taking the first eligible row).
   - **`watch` noise, leaks & unbounded memory:** Sending 1 **Message** emitted `4` duplicate `message.updated` frames from `.read`-only `.updateMessages` patches; `debounce` swallows cancellation and can flush an obsolete generation across a suspended participant lookup; `watch` starts `EventWatcher` before validating `--chat`; and subscriber queues are unbounded.
   - **`owe`, `mark-unread`, `send`, and `reply` gaps:** `owe` emits a false `nextCursor` on the final page and ignores retracted outgoing parts; `isConversationUnread` collapses "read incoming row" and "outgoing-only **Conversation** with zero incoming rows" into `false`; `send` accepts whitespace-only `--text` (45s typing-indicator hang) and skips readable/regular-file checks; and `reply` mislabels general errors as `reply_thread_mismatch`.
4. **Oversized multi-host secondary tracking & stale CLI surface:**
   - Supporting `--direct` on Messages forced `936` lines across `4` `SecondaryInstance/` files, a `50 ms` polling loop, direct-write journals, `finalizeDirectWrite`, and a `39`-line `RunLoop.main.run` `MessagesAsyncBridge`.
   - Superseded flags and keys (`--dry-run`, `--no-dry-run`, `messages.defaultDryRun`, `--skip-reaction-only`, `--no-automated`, `--include-automated`, `--context-since`, `unread --all`, `--primary-instance`, `messages.primaryInstance`, `COBBLE_MESSAGES_PRIMARY_INSTANCE`, `messages.writeHostIdleTimeout`, `love`/`haha` aliases, `watch --after-rowid`) carry drift and dead branches.
5. **Single-consumer internal sprawl (Charter Rule 2):**
   - Circularly coupled `MessagesWriteService` + `MessagesAdvancedWriteService`, duplicate `MessagesReadEngine` conformance on `LiveBeeperMessagesWriteEngine`, dead `MessagesExtendedReadStore`, duplicate `ReadWindow` / `WatchFrameMapper`, `548` `public` declarations (`77` public types, `58` manual `public init`s) for a single CLI consumer (`cobble`), `11` output structs carrying unused `Codable` decoders, test-only `attemptWriteProbeForTesting()` shipped in release builds, and `18` copy-pasted SQLite builders across `Tests/CobbleMessagesTests/`.
6. **Two underutilized Beeper `0.26.6` capabilities:**
   - iCloud-offloaded attachments (`transfer_state != 5` or absent from disk) have no CLI command to invoke Beeper's `PlatformAPI.loadAttachment(messageID:)`.
   - Rich links and RCS/Business cards have decoded `links` and HTTP(S) `buttons` on `PlatformSDK.Message` that `CobbleMessages` currently discards.

---

## Goals

- **Host-only execution (`allowDirect: false`) & lease-safe single-PID secondary lifecycle:** Rebase after Core (`ADR 0018`), lock `messages` to `allowDirect: false`, delete `runDirect`, `finalizeDirectWrite`, `MessagesAsyncBridge`, and 3 `SecondaryInstance/` files, and replace them with one lease-safe single-PID tracker inside `MessagesHostCoordinator` (correlated launch provenance, held-inode `flock` guard, non-`.regular` verification before every signal, legacy multi-PID migration, bounded synchronous `onForceCleanup`, `"2h"` default `messages.secondaryIdleTimeout`).
- **Beeper-first Reads & Live-Only Watch:** Delete custom filtered search (`hydrateCandidates`/`indexedSearchRows`/`MessageMetadataQuery`), dead non-`fastSearch` fallback, `MessagesExtendedReadStore`, unscoped-search `hydrateMissingReactions`, SQLite `.png` lookup (6-line PNG `asset://` hex decode), `--skip-reaction-only`, automated-sender hiding, 5-day buffer / `windowEmpty`, and `watch --after-rowid` (`SQLiteChatStore+Watch.swift`). Add lazy `limit + 1` paging (with edited-chat merge and composite cursor), bounded 2-**Turn** previews (`default 50`, `1...100` via `--max-turn-messages`, per-item `truncated` + `olderCursor`), empty-page history advance, 4-line untitled group `label`, classic/custom **Reaction** symmetry, `--view full` `links`/`buttons`, global-search `reactionsOmitted: true`, shared `MessagesReadRendering`, batch-correlated typed reaction removal, generation-guarded debounce cancel, and bounded filtered subscriber queues.
- **Single, verified, Beeper-aligned Write path + `load-attachment`:** Collapse into one `MessagesWriteService`, drop `writeReadEngine` and `sendReply`/`EngineReplyOutcome.swift`, delete `--dry-run`, `--primary-instance`, `love`/`haha`, `timedTarget`, `ensureWritePermissions()` SQLite open (keeping passive 1-line `MacPermissions.getAuthStatus(.accessibility)`), and `mark-read` rungs 2–3. Keep full file/sender/root post-send verification, positive **Conversation** storage membership + exact part verification, exact SQLite reaction-row verification on recovered retries, 3-state `ConversationReadObservation` on `mark-unread`, `(j.message_date, j.message_id)` covering-index `--expect-latest` + `attributedBody` previews, sequential **Write Lane** `batch()` with phase-aware exit-4/partial handling, narrowed `new`, and explicit hosted `cobble messages load-attachment <target> --message <id>`.
- **Single-consumer `public` boundary & complete docs:** Narrow `public` declarations to the compile-checked `Sources/cobble/` inventory, switch output DTOs to `Encodable`, remove `attemptWriteProbeForTesting()`, `MessagesHandle.swift`, `MessagesTimeParser`, `decodeError`, and `ThreadRead`, consolidate `Tests/CobbleMessagesTests/`, and update ADRs `0002`, `0004`, `0005`, `0012`, `README.md`, `CODING_STANDARDS.md`, `skills/texting/SKILL.md`, and `docs/redesign/architecture-pruning-charter.md`.

---

## Non-Goals

- **No `SQLiteChatStore+SemanticScan.swift` or `SearchHostSources+Messages.swift` redesign in this PR (Rule 7 explicitly parked):** Hidden `cobble messages index-scan` and its `thread --since --before --all` hydration caller stay compiling and tested; the verified Semantic Index leads (Rule 7 `page.warnings` active-ID safety, `date_retracted` vs `message_summary_info` unsends, stale pre-edit text, emptied-chat full-scan pruning) are logged in `docs/redesign/architecture-pruning-charter.md`'s End-of-Charter Pass.
- **No Mach XPC Permission Host migration:** Finalized Core `ADR 0018` keeps the hardened Unix domain socket **Permission Host**; Mach XPC is reserved for `cobble-ml`.
- **No legacy `--dry-run` / `defaultDryRun` / `primaryInstance` / `writeHostIdleTimeout` compatibility shims:** Pure deletion with standard keyed config decoding ignoring unknown keys and defaulting omitted valid keys.
- **No `messages.requireExpectLatest` policy feature** (keep `--expect-latest` opt-in).
- **No `deleteThread`, `sendActivityIndicator`, `getThreadActivityStatus`, `onThreadSelected`, `sendFileFromBuffer`, or `getOriginalObject` CLI verbs.**
- **No shared `SmithSQLite` internal refactoring** (parked in the Charter's end-of-charter pass).

---

## Evidence Matrix (Observation vs. Pinned Fixture vs. Pre-Merge Gate — Charter Rule 10)

| Item | Evidence Kind | Measured / Verified Result | Design Consequence |
| --- | --- | --- | --- |
| **1. Filtered search vs. native `searchMessages`** | Unpaired initial observation + pinned fixture | Initial unpaired observations showed local `hydrateCandidates` running roughly `5×` slower than native `searchMessages`; fixture proved empty `hasMore: true` continuation pages and showed native search scans `m.text`/`m.attributedBody` before RCS card titles. *(Pre-merge gate: paired same-**Conversation**, same-query, same-filter warm/cold comparison on rare, common, and absent body hits with explicit RCS-title-only exception.)* | Delete `hydrateCandidates`/`indexedSearchRows`/`MessageMetadataQuery` (`−155` lines); keep following empty `hasMore` continuations; document narrower RCS-title search scope. |
| **2. Name lookup & full-catalog enumeration** | Live observation | Name-targeted `thread` ran ~`16×` slower than GUID lookup; warm `recent --limit 1` walked the full catalog in nearly `2 s`. | Avoid full SDK `listConversations()` hydration via candidate Handle/`style = 43` title lookup and lazy `limit + 1` paging. |
| **3. `--expect-latest` index & `attributedBody`** | Live observation + in-memory SQLite `EXPLAIN QUERY PLAN` | `CASE WHEN` `normalizedDateSQL` caused a temporary B-tree sort (`~64 ms` on a large group **Conversation**). `ORDER BY j.message_date, m.ROWID` still showed `USE TEMP B-TREE FOR LAST TERM OF ORDER BY`; **`ORDER BY j.message_date, j.message_id`** eliminated the sort (`<1 ms`), while mixed-unit synthetic checks proved raw-integer-only seeks miss a newer legacy-second row after a nanosecond anchor. A meaningful share of recent incoming ordinary rows had `text IS NULL, attributedBody IS NOT NULL`. | Seek and order by exact `(j.message_date, j.message_id)` covering-index pair, merging two unit-specific index ranges chronologically when `hasLegacySecondDates` is true; decode `attributedBody` fallback for previews. |
| **4. Retry-report false **Uncertain Write** & `HA HA` / `😂` collision** | Live self-**Conversation** run + pinned fixture | `react 😂` hit attempt-1 popover error, retried & succeeded, yet `session.takeReports()` returned `exit 5` (`uncertain`). Readback merged `laugh` + `😂` into `{"count": 2, "emoji": "😂"}`. Upstream `MessageMapper+Associated.swift:73–95` removes first reaction by participant, `waitForMessageSend(..., reactionsOnly: true)` does not verify key or direction, and write normalization strips skin-tone modifiers. | Emit/accept exact 6 classic keys + literal custom emoji (preserving `"sticker": "🖼️"` on read/watch); scope diagnostics per write operation; verify **every** `react`/`unreact` against pre-dispatch boundary + current final `chat.db` state; reject lossy skin-tone modifiers pre-UI (`exit 2`). |
| **5. `watch` read-receipt frames & macOS 27.2.1 unsends** | Live self-**Conversation** run | 1 sent **Message** emitted `4` identical `message.updated` frames from `.read`-only patches (`seen`/`isDelivered`/`behavior`/`isErrored`). `date_retracted` was `0` on unsent rows (retracted part indices stored in `message_summary_info` `rp` + `date_edited > 0`). | Filter `.read`-only patches before hydration; verify `undo-send` against Beeper-mapped retraction (rejecting failed/pending rows pre-UI) and distinguish partial vs. full retraction on `owe`/`--expect-latest`. |
| **6. Unread distribution, 2-Turn streaks & `mark-read`/`mark-unread`** | Live observation + live toggle | Majority of unread **Conversations** >5d old (`windowEmpty: true`). Typical 2-**Turn** streaks are a few **Messages**, while outlier one-way streaks can span hundreds of **Messages** and dominate response size. `mark-read` Rung 1 cleared badge in `90–348 ms`; `markAsUnread` unconditionally presses `Cmd+Shift+U`; outgoing-only self-**Conversation** flips no incoming `is_read` row. | Drop 5-day buffer; add bounded 2-**Turn** preview (`50` default / `100` max + `truncated`/`olderCursor`); delete `mark-read` rungs 2–3; use 3-state `ConversationReadObservation` on `mark-unread`. |
| **7. PNG `asset://`, titled 1:1 chats, offloaded attachments & rich links** | Source verification + live DB inspection | `MessageMapperUtilities.swift:190` hex-encodes UTF-8 PNG file paths inside `asset://$accountID/<hex>`; live store contains titled `style = 45` **Conversations**, `transfer_state = 0` attachments absent from disk (pending downloadability proof), and rich-link/RCS cards. *(Pre-merge gate: signed-host `load-attachment` test on an eligible self-only offloaded attachment verifying identical IDs become readable regular files + before/after read-state check.)* | Hex-decode PNG file route (`−45` lines); scope `titledConversations()` to `style = 43`; adopt hosted `load-attachment` and `--view full` `links`/`buttons`. |
| **8. Concurrent send, global `getMessage` & history ties** | Pinned `0.26.6` fixture execution | `waitForSentMessageIDs` accepted a concurrent unrelated outgoing row; `getMessage(chatB, msgFromChatA)` ignored `chatB` (and multi-chat `chat_message_join` lets GUID-only lookup select a different **Conversation**); `resolveMessageReference` echoed `_99`; date-only history dropped `1/21` equal-date rows; `20` skipped scheduled rows returned empty page with `hasMore: true`. | Retain full sender/**Conversation**/file/text/root post-send verifier, positive storage membership + single-chat SDK target check + exact part check, history tie recovery (including empty mapped pages), and raw frontier advance. |

---

## Technical Plan (Architecture)

### High-Level Architecture

```text
                       cobble messages <verb> (signed CLI; allowDirect: false)
                                               │
                         Hardened Unix Domain Socket (Core ADR 0018;
                         no Scope Tokens, no CobbleSchemas, no runDirect)
                                               │
                                               ▼
                     PermissionHostServer (Cobblesmith.app; --options runtime)
            ┌──────────────────────────────────┼──────────────────────────────────┐
            │                                  │                                  │
   Concurrent Read & Watch Lane        Messages FIFO Write Lane         Warm Beeper Session
   • Passive reads (`unread`,          • Serialized writes (13 verbs:   • 1 PlatformAPI
     `recent`, `owe`, `thread`,          12 existing + `load-attachment`) (useSecondaryInstance: true)
     `search`, `who`)                  • Sequential await (no           • 1 MessagesHostCoordinator
   • Live-only `watch` fan-out           timedTarget race!)               (internal MessagesLane ordering
     (`MessagesWatchBroadcaster`,      • Held until active UI work        idle timer, config reload,
     pre-filtered bounded queue)         settles                          writes & shutdown; lease-safe
   • Hidden `index-scan` (parked)              │                          single-PID tracker; 2h idle)
            │                                  │                        • Shared ContactResolver
            ▼                                  ▼                          (PhoneNumberKit 5.0.15)
    MessagesReadService                 MessagesWriteService (single merged service)
  • Lazy limit+1 paging               • 1-line passive MacPermissions.getAuthStatus(.accessibility)
    (+ edited-chat merge)             • Positive storage membership & exact part verification
  • Bounded 2-Turn previews           • Merged send/reply + full sender/file/text/root verifier
    (default 50, max 100 +            • Exact chat.db reaction-row verification on retries
     truncated + olderCursor)         • 5-line undo-send failed check; 3-state mark-unread guard
  • Native Beeper searchMessages      • Covering-index (j.message_date, j.message_id) --expect-latest
  • 6-line hex PNG decode               + attributedBody preview
  • Classic 6 keys + literal emoji    • Explicit hosted load-attachment (no-UI fast path if local)
  • --view full links & RCS buttons
```

---

### 1. Host-Only Cutover, Lease-Safe Single-PID Lifecycle & Core Alignment (Slice 1)

- **Core-first prerequisite & `allowDirect: false` policy:**
  - Assumes Core `ADR 0018` has landed on `main` (single `DomainDescriptor.init` with `allowDirect: Bool = false` and 3-arg `inspectDiagnostics`, `DirectExecutionPolicy`, `CommandRoutingPolicy`, zero `CobbleSchemas`, zero **Scope Tokens**).
  - `CobbleMessagesDomain.descriptor` omits `allowDirect:` (explicitly overriding Core's transitional `allowDirect: true` to `false`), drops `capabilityLevels`, no-op `inspectPermissions`, and `hostIdleTimeout`, and uses 3-arg `inspectDiagnostics: { _, environment, _ in ... }`.
  - Follow `SmithCore`'s exact `DirectExecutionPolicy` semantics (no Messages-only divergence): explicit `--direct` exits `4` (`direct_not_allowed`) across reads, writes, `watch`, and hidden `index-scan`; config-only `direct: true` routes host-only domains through the **Permission Host** cleanly (keeping `HostDirectExecutionAcceptanceTests` green while moving `messages` into the host-only domain list). Local SIP-on usage refusals (`exit 2`) continue rejecting pre-host.
  - Delete `WriteInvocation.runDirect`, `MessagesHostCoordinator.finalizeDirectWrite`, and `MessagesAsyncBridge` (`39` lines). Give hosted `Watch` a clean async streaming `CommandRoute` (updating `CommandRoute.swift` streaming helper so `runStreaming` is `async` or hosted-only without a synchronous `RunLoop` bridge, retaining `WatchInterrupt` SIGINT/SIGTERM handling in `Cobble.swift:144` and updating `UnifiedCommandRouteAcceptanceTests.swift`). Retain Unix-socket `POSIXError(.EPROTO)` → `uncertain_write` in `MessagesRoutes.swift:81`.
- **Lease-safe single-PID secondary tracker inside `MessagesHostCoordinator.swift`:**
  - Move `MessagesWatchBroadcaster` (`117` lines) to `Sources/CobbleMessages/Watch/MessagesWatchBroadcaster.swift`, making `MessagesLane` `internal` (not `fileprivate`) so both `MessagesHostCoordinator` and `MessagesWatchBroadcaster` share it.
  - Delete `LiveSecondaryMessagesRuntime.swift`, `MessagesProcessProbe.swift`, and `SecondaryMessagesRuntime.swift`, plus the `50 ms` `proc_listpidspath` polling loop, `MessagesSecondaryController`, and multi-host direct-write journal logic.
  - Preserve `MessagesHostCoordinator`'s internal `MessagesLane` ordering idle-expiry timer, config reload, write completion, and host shutdown so idle secondary disposal never races a new write and never breaks an attached `watch` stream (never calling `PlatformAPI.dispose()` on idle secondary teardown).
  - **Positive ownership provenance & held-inode termination (live AND recovery paths):**
    - Always bootstrap `BeeperPlatformSession` with `useSecondaryInstance: true` (deleting `--primary-instance`, `messages.primaryInstance`, `COBBLE_MESSAGES_PRIMARY_INSTANCE`, and `primary_controller_in_use`).
    - Identify the host-owned secondary PID strictly from **positive provenance**: inspect the **Permission Host**'s own open file descriptors for `/private/tmp/beeper-imessage-messages-<pid>-<uid>.lock` and persist `{ pid, startTime }` atomically (temp-file-and-rename) to `~/.local/state/cobble/secondary-messages-pid.json` immediately once observed. Never claim an unrelated concurrent launch, and if the host crashes *before* Beeper acquires the lock or before journaling completes, leave unprovable `Messages.app` processes untouched (owner can invoke `cobble stop-host --restart-messages` explicitly). On startup/cleanup, decode and union **both** actual legacy fields in `permission-host-messages.json` (`secondaryMessages` single optional identity AND `secondaryProcesses` array of identities — plus any outstanding legacy per-direct-process `direct-messages-*.json` journals under `~/.local/state/cobble/`), validate each identity's `startTime`, bundle ID, and `activationPolicy != .regular`, retain any foreign-leased or unresolved identities, and remove the legacy file only once safely drained.
    - **Require an active verified exclusive `flock` lease before EVERY signal on both live and recovery paths** (no unleased fallback termination): acquire/hold an independent exclusive `flock` FD (`LOCK_EX | LOCK_NB`) on the validated `/private/tmp/beeper-imessage-messages-<pid>-<uid>.lock` inode across the entire termination sequence (on live-owner teardown, hand off from Beeper's lock by acquiring the validated inode nonblocking; if `EWOULDBLOCK` shows another live owner holds the lease, skip termination). Revalidate `startTime`, bundle ID (`com.apple.MobileSMS`), `activationPolicy != .regular`, and held lock ownership before **both** `SIGTERM` and `SIGKILL`. Foreign-leased PIDs are skipped and **excluded** from `orphanedMessagesPids` (which reports only actionable unleased orphans).
    - Keep `onForceCleanup` (`DomainHostHooks.onForceCleanup: () throws -> Void`) bounded and synchronous (short bounded synchronous exit poll on already-signaled PIDs, never `Task.sleep` inside the sync closure; async idle/dispose uses `Task.sleep`, never `Thread.sleep` and never holding `NSLock` across disk I/O).
    - Move `LiveSecondaryMessagesRuntime.restart()` (for `cobble stop-host --restart-messages`) to `public static func restartPrimaryMessages()` on `MessagesHostCoordinator` (`WarmHostRouter.swift:116`).
- **Config, `PhoneNumberKit 5.0.15`, and unified SQLite error separation (all Slice-1 consumers updated atomically):**
  - `CobbleMessagesConfig` retains only `autoMarkRead: Bool = true` and `secondaryIdleTimeout: String = "2h"` (`7,200` s; accepts duration strings or `"never"`). Delete `defaultDryRun`, `writeHostIdleTimeout`, `primaryInstance`, `hostIdleTimeout(rawData:)`, and zero-prod-caller `SmithConfig` helpers (`replacingMessages`, `resolvedWriteHostIdleSeconds`, `applyingOverrides`). Pure deletion with standard keyed decoding: empty/partial valid `messages` objects default omitted fields, unknown retired keys are ignored cleanly, invalid value types on retained keys fail with the config file path. Update `MessagesWriteCommands.swift`, `MessagesRoutes.swift`, `MessagesWriteService.swift`, `MessagesAdvancedWriteService.swift`, `MessagesAdvancedWriteHelpers.swift` (replace `config.messages.defaultDryRun` → `false`, `SecondaryMessagesRuntime.isScreenLocked()` → `MessagesHostCoordinator.isScreenLocked()`, drop deleted runtime parameter from cleanup/helpers while preserving explicit `--dry-run` routing until Slice 4 deletes `--dry-run`), `LiveBeeperMessagesEngine+Writes.swift`, and `LiveBeeperMessagesEngine+Watch.swift` (`IMessageHost.isEventWatching`) in Slice 1 so Slice 1 compiles and tests green on its own!
  - Delete `SQLiteChatStore.normalizedHandle(_:)` and update `MessagesTargetMatching.swift` and `MessagesWriteShared.swift` in Slice 1 to use warm `ContactResolver.normalizeHandle(_:)` (`PhoneNumberKit 5.0.15` + `PhoneNumberUtility.defaultRegionCode()`) and `HandleKeys.keys(_:)`.
  - Delete `SQLiteChatStore.attemptWriteProbeForTesting()` in Slice 1, moving `@testable import CobbleMessages` forward in Slice 1 for `MessagesSharedSQLiteAcceptanceTests.swift` and `MessagesReadsContractAcceptanceTests.swift` so their direct `SQLiteChatStore.withReadOnlyDatabase` probe tests compile green at Slice 1.
  - Consolidate `mapReadDatabaseError` / `mapDatabaseError` onto one owner `SQLiteChatStore.mapDatabaseError(_:)` in **Slice 1** and separate all 4 SQLite error classes in `SQLiteChatStore.withReadOnlyDatabase(_:)`: `.permissionDenied` → FDA `exit 4` (`missingPermission: "full_disk_access"`); `.notFound`/`.unavailable` → `messages_database_unavailable` (`exit 5`, no FDA claim); `.notReadOnly` → `messages_database_read_only_violation` (`exit 5`, no FDA claim); attempted write inside `withReadOnlyDatabase` (`SmithSQLiteError.readOnlyViolation`) → mapped outward via `SQLiteChatStore.mapDatabaseError` to `SmithError(code: "messages_database_read_only_violation", exitCode: .runtimeError, retrySafe: false, hint: "Cobblesmith refuses any write against Apple Messages chat.db.")` (`exit 5`, no FDA claim, asserting the probe table was never created and no raw SQLite error escapes the **Permission Host**).

---

### 2. Beeper-First Reads, Lazy Paging, Bounded Previews & Rich Links/RCS (Slice 2)

- **Deleted legacy filters, shadow paths & Slice-2 consumer updates:**
  - Delete `--skip-reaction-only`, `reactionOnly`, `lastActivityIsReactionOnly`, and `has_unread_non_reaction`.
  - Delete the 5-day buffer (`unreadActiveWindow`, `--context-since`, `unread --all`, `windowEmpty`, `newestDisplayableId`). Retain `unread` default `limit = 15` (overridable via `--limit`) so removing the 5-day active window never dumps all unread **Conversations** unboundedly.
  - Delete automated-sender hiding (`--no-automated`, `--include-automated`, `automated`, `automatedHidden`, `isAutomatedHandle`).
  - Delete `MessagesExtendedReadStore.swift` (removing `indexStore` injection from `MessagesReadService`, `MessagesHostCoordinator`, and `MessagesDomainDescriptor` in Slice 2), dead non-`fastSearch` fallback (`indexedCandidates`, `searchMessages`, `storageGuid`, `extendedHistory`, `listMessages(conversationId:)`, `indexedConversationGuids`, `indexedMessageGuids`), custom `155`-line `hydrateCandidates`/`indexedSearchRows`/`MessageMetadataQuery`, and `20`-line unscoped-search `hydrateMissingReactions`. Keep `LiveBeeperMessagesWriteEngine`'s transitional `MessagesReadEngine` witnesses updated in Slice 2 (delegating to `LiveBeeperMessagesEngine+FastReads.swift`) until Slice 4 drops `writeReadEngine`.
  - Delete `SQLiteChatStore.resolveAttachmentLocalPath` and `MessagesReadEngine.resolveAttachmentPath` (updating `MessagesWatchFrames.swift` and `LiveBeeperMessagesEngine+Writes.swift` in Slice 2); replace with a 6-line pure-Swift PNG `asset://$accountID/<hex>` decoder in `MessagesReadRendering` that strictly matches hex-encoded file paths (`asset://$accountID/<even-hex>`), validates UTF-8, and checks `FileManager.default.isReadableFile(atPath:)` (leaving Digital Touch, Handwriting, sticker, and thread-image `asset://` routes untouched).
- **Lazy `limit + 1` conversation paging (`unread`, `recent`, `owe`) + undated `recent` tail:**
  - Page `api.getThreads(folderName: "normal", pagination:)` lazily with equal-date tie recovery via one shared `fetchThreads(api:matchingIDs:)` helper (preventing double enrichment). For `recent`, once dated pages exhaust (including when a full native page ends on a `NULL` last date), page never-messaged undated **Conversations** (`MAX(j.message_date) IS NULL`, excluding Recently Deleted) deterministically by `chat.ROWID` so undated tails remain reachable; `unread` and `owe` naturally require **Messages**.
  - For `recent --since`, independently merge **Conversation** IDs from `historyChanges(since:before:)`, deduplicate, drain the complete millisecond-timestamp tie at the page cutoff, and resume on the public composite `(timestampMs, rowId)` cursor (exhausting when few **Conversations** qualify).
  - For `owe`, count **only** proven owed **Conversations** (passing `lastSpeakerIsSelf` and `otherPartySpokeLast`) toward `limit + 1` lookahead — emit `nextCursor` only when a `(limit + 1)`-th genuinely owed **Conversation** exists, preserving unreadable-candidate warnings separately without treating an inline load error as proof that a **Conversation** is owed. Distinguish partial vs. full retraction on macOS 27.2.1 (`message_summary_info` `rp` with surviving parts vs. all parts retracted) so a fully retracted outgoing row does not hide an incoming question underneath, while a partially retracted row with surviving text/attachments still counts as answered; exclude typed SMS reaction actions in the time-bounded branch.
- **Bounded 2-**Turn** previews (`default 50`, `1...100`) & empty-page tie-safe history advance:**
  - Add `--max-turn-messages <1...100>` (`default 50`, validated `1...100` → `usage_error` `exit 2` outside range) on `unread`, `recent`, `owe`, and `thread` (ignored when explicit `--lines` or `--all` is passed on `thread`).
  - Enforce `maxTurnMessages` and stable `(date, rowId)` ordering **across** normal rows, equal-date siblings, AND recovered edits (`changedIds`), stopping hydration once both the visible `maxTurnMessages` window and its continuation (`truncated` / `olderCursor`) are established (for example, a synthetic 300-**Message** streak stops paging as soon as the native page establishing `eligibleCount >= maxTurnMessages + 1` arrives instead of loading the entire archive).
  - Whenever **any** eligible **Message** in the requested 2-**Turn** preview is omitted by `maxTurnMessages` (including at `--max-turn-messages 1` when two singleton **Turns** exist so the second **Turn** is omitted!), set `truncated: true` AND `olderCursor: String` (the oldest emitted part's composite cursor token) on that `ConversationReadItem` (and set top-level `nextCursor` on `thread`) so callers can paginate straight to older **Messages** via `cobble messages thread '<id>' --cursor <olderCursor>` without re-reading from the newest end!
  - Retain equal-date boundary tie recovery (`recoverBoundary`). When `api.getMessages` returns an empty mapped page with `hasMore: true` (e.g., `20` consecutive skipped scheduled rows), obtain the exact raw page frontier from `oldestJoinDateBefore(conversationID:beforeRawDate:limit:)` in `SQLiteChatStore+ExtendedReads.swift` under Beeper's exact predicates and direction, run `recoverBoundary` tie recovery on that raw frontier **even for an empty mapped page** (so a visible 21st row tied with 20 skipped rows is never dropped), then advance strictly past that frontier; surface an explicit warning if no advancing raw boundary exists.
- **Native Beeper `searchMessages` everywhere:**
  - Route every `cobble messages search` straight to `api.searchMessages(typed:threadID:mediaOnly:sender:pagination:limit:)`.
  - Keep CLI `--from` values unchanged (`me`, `others`, `target`): pass `sender: "me"` for `--from me`, `sender: "others"` for `--from others` and `--from target`, AND retain exact normalized **Handle** filtering in Swift for `--from target` so two incoming senders in a group **Conversation** never leak into each other.
  - Keep following empty `searchMessages` pages while `page.hasMore == true` and `oldestCursor` advances (checking `Task.checkCancellation()` and creation-date `--since` bound, with `SearchSelection` aligned to `includeChanges: false`).
  - Carry lookahead (`limit + 1`) separately across `attachConversations` (dropping unresolvable hits with warnings), sort and deduplicate before slicing to `limit`, and derive `nextCursor` from the last emitted hit only when a valid `(limit + 1)`-th hit exists.
  - On global `search` (without `--in`), omit per-hit **Reactions** and emit `reactionsOmitted: true` on `MessagesOutcomeExtras` (omitted everywhere else) so callers never confuse omitted **Reactions** with "zero reactions" (Charter Rule 6).
- **Classic vs. custom **Reaction** fidelity (preserving sticker display), deterministic untitled group `label`, and `--view full` links & RCS buttons:**
  - Replace `MessagesFormatting.tapbackEmoji`'s 6 classic entries with exact non-colliding canonical keys (`heart`, `like`, `dislike`, `laugh`, `emphasize`, `question`) for classic tapbacks (`2000..2005`), keep literal Unicode emoji (`😂`, `❤️`) for custom emoji **Reactions** (`2006`), and preserve the 1-line `"sticker": "🖼️"` display mapping for sticker tapbacks (`isEmoji == false`, `2007`/`3007`, keeping SIP-on sticker writes refused with `exit 2` and preserving existing wire assertions without colliding with literal `"🖼️"`).
  - Simplify `MessagesReadRendering.label` for untitled group **Conversations** (`type == "group"` and empty `title`): filter out `isSelf`, deduplicate by **Handle** preserving participant order, map each via resolved **Contact Card** name or raw **Handle**, take up to 3 names joined by `", "`, and append `", +N"` when more than 3 remain (for example, `["Alice", "Bob", "Carol", "Dave"]` → `"Alice, Bob, Carol, +1"`).
  - Project `PlatformSDK.Message.links` (`[MessageLinkItem(url: link.url, title: link.title)]`) and `PlatformSDK.Message.buttons` (`[MessageButtonItem(label: btn.label, url: btn.linkURL)]`, HTTP/HTTPS only) through `EngineMessageSnapshot`, `LiveBeeperMessagesEngine.snapshot`, `enrichMessages`, `withRealRowId` (preserving `links` and `buttons` when rebuilding scoped-search snapshots!), `LiveBeeperMessagesWatchEngine`, and `MessagesReadRendering` (including button-only RCS cards), emitting them **only** on `--view full` (and on `watch`, which always renders `.full`) when non-empty (omitted in `--view summary`).
- **Candidate Handle narrowing & `Reads/` consolidation (`16 → 9` files):**
  - Replace full `listConversations()` scan in `resolveTarget` with candidate-**Conversation** narrowing (`engine.conversations(matchingHandles:)` querying indexed exact `handle.id IN (...)` canonical variants first, falling back to normalized-**Handle** matching only for non-canonical storage formats while still avoiding full SDK **Conversation** hydration, then verifying exact full participant sets) plus `api.lookupExistingThreadGUIDs` for exact GUIDs; scope `SQLiteChatStore.titledConversations()` to `AND style = 43` (including titled group **Conversations** and excluding titled one-to-one `style = 45` **Conversations**) while keeping the mapped-group check.
  - Unify `ReadWindow` and `MessageReadWindow`, retain `MessagesReadRendering.makeMessage(_:includeSender:)` as the single shared renderer (deleting the 2 unused renderer convenience overloads; warnings stay attached via `MessagesReadService`), and merge the `16` `Reads/` files into `9` cohesive files (`MessagesReadEngine.swift`, `MessagesReadModels.swift`, `MessagesReadRendering.swift`, `MessagesReadService.swift`, `MessagesReadService+Conversations.swift`, `MessagesReadService+Targets.swift`, `MessagesTargetMatching.swift`, `LiveBeeperMessagesEngine+FastReads.swift`, and slimmed `SQLiteChatStore+ExtendedReads.swift`).

---

### 3. Live-Only Beeper `watch` & Shared Rendering (Slice 3)

- **Pure Beeper `EventWatcher` stream (ADR 0005 update):**
  - Delete `--after-rowid` from `MessagesWatchCommand.swift`, delete `SQLiteChatStore+Watch.swift` (`73` lines, `-1` file; retarget live Watch row-ID lookup in `LiveBeeperMessagesEngine+Watch.swift` to existing `SQLiteChatStore.messageRowIds(guids:)` in `SQLiteChatStore+Metadata.swift`, passing and indexing by **bare GUID** without `_part` suffix so both ordinary and multipart live frames resolve cleanly!), and delete `replayAndAnnounceReady`, `replay(_:)`, `highWaterRowId`, `replayed`, `unjoinedMinimumRowId`, `MessagesWatchOptions.full`, `WatchSession.participants(_:including:)`'s unused `including extra:` parameter (retaining `participants(_:)` for `conversation.updated`!), and the redundant 1-arg `startWatching` overload across `MessagesWatchEngine`, `LiveBeeperMessagesWatchEngine`, and `MessagesWatchBroadcaster`.
  - Keep all `9` cases on `WatchEventType` (`ready`, `message.upserted`, `message.updated`, `message.deleted`, `reaction.upserted`, `reaction.deleted`, `conversation.updated`, `conversation.deleted`, `warning`) with `Encodable` conformance and `MessagesWatchOptions.eventTypes: Set<WatchEventType>?` (`nil` = emit every event type; `--events` parser accepts all 9 names and rejects invalid names with `exit 2`; `ready` and `warning` frames still emit unconditionally even when `--events` filters domain events).
  - Emit `ready` immediately once `EventWatcher` subscription attaches. Document exact timestamp-reconciliation coverage, merge order, and loss policy in updated `ADR 0005` and `skills/texting/SKILL.md`: after downtime, subscribe first, buffer live frames after `ready`, paginate `recent --since <timestamp>` and `thread '<id>' --since <timestamp> --all`, and **apply buffered live frames after the catch-up snapshot** (so an older snapshot never overwrites a newer live event). Treat `exit 3` on a previously tracked **Conversation** as deleted/removed, and state explicitly that timestamp reads reconcile new/edited/unsent **Messages** on surviving **Conversations** but cannot reconstruct deleted **Conversations**, mute/pin/read/title state changes without a new **Message**, or reaction-only/attachment-only changes on old **Messages** (which require a targeted `thread` refresh).
- **Noise filtering, batch-correlated typed removal, shared rendering & deliverable bounded-queue wire contract:**
  - Resolve `--chat` targets **before** subscribing to `EventWatcher` (reusing the shared Handle + `style = 43` group-title matcher while preserving `watch --chat`'s existing multi-match semantics — unlike single-target `thread`/`search --in`/writes which exit `10` on ambiguity).
  - Filter `.read`-only `.updateMessages` patches (`id`, `seen`, `behavior`, `isDelivered`, `isErrored != true` with no content/edit/retraction/attachment/link/button/reaction keys) **before** hydration.
  - Correlate `.deleteMessageReactions` at the **callback-batch** level against same-batch `.upsertMessages` typed removal actions (`MessageMapper+Associated.swift:113`) using the complete `(threadID, targetMessageID, participantID, reactionKey)` tuple, consuming each matched event once. When an unpaired `.deleteMessageReactions` ID has an empty or unparseable reaction key, emit a structured `warning` frame (`code: "unkeyed_reaction_removal"`) instead of fabricating an emoji or misparsing a Handle suffix as a classic key.
  - Delegate `WatchFrameMapper.messageItem` directly to `MessagesReadRendering(names: names, view: .full).makeMessage(message, includeSender: true)` (preserving `from` sender, classic/custom/sticker reaction keys, hex PNG paths, `isRetracted`, and full `links`/`buttons`).
  - Track a monotonic `generation: UInt64` per **Conversation** in `WatchSession.debounce`, return immediately on `Task.isCancelled` after `Task.sleep`, **carry `generation` across the suspended `participants(...)` `await` and recheck both `generation` and live/non-deleted state at exact emission time** (draining/canceling in-flight flushes before `conversation.deleted` or shutdown so an obsolete update can never emit after deletion).
  - Apply `--chat` and `--events` filters **before** enqueueing into each subscriber's bounded domain inbox (`256` frames). Wire contract for overflow: `ready` is always emitted first; on domain inbox overflow, drop queued domain items, enqueue exactly one non-droppable terminal `WatchFrame(type: .warning, code: "watch_buffer_overflow", message: "...")`, drain it while the transport remains writable, and return `SmithExitCode.runtimeError` (`exit 5`) without affecting fast sibling subscribers. Distinguish a lost/stalled host socket (`PermissionHostStream` transport disconnect, where no terminal frame can cross the broken pipe and the client exits `5` on transport error). Add `Task.checkCancellation()` between `getThreads` pages.

---

### 4. Single Write Service, Beeper-Aligned Verification, Sequential `batch()` & `load-attachment` (Slice 4)

- **Collapse write services, register `load-attachment`, and preserve CLI SIP-on guards:**
  - Merge `MessagesWriteService`, `MessagesAdvancedWriteService`, `MessagesAdvancedWriteHelpers`, and `MessagesWriteShared` into one `MessagesWriteService` (keeping `MessagesWriteService.swift`, `MessagesWriteShared.swift`, `MessagesWriteModels.swift`, `MessagesWriteEngine.swift`, `LiveBeeperMessagesEngine+Writes.swift`, `LiveBeeperMessagesEngine+AdvancedWrites.swift`, and `SQLiteChatStore+Writes.swift`; deleting `EngineReplyOutcome.swift`, `MessagesAdvancedWriteModels.swift`, `MessagesAdvancedWriteService.swift`, and `MessagesAdvancedWriteHelpers.swift`).
  - Drop `MessagesReadEngine` conformance from `LiveBeeperMessagesWriteEngine` (`writeReadEngine` removed from `MessagesHostCoordinator` and `MessagesWarmService`; writes share the single `LiveBeeperMessagesEngine`).
  - Delete `--dry-run`, `--no-dry-run`, `MessagesWriteMeta`, `love`/`haha` aliases, `ensureWritePermissions()` SQLite open, `mark-read` rungs 2–3 (`openConversation` / raw `markAsUnread`), and `timedTarget`.
  - Keep CLI-side SIP-on validation for `new --title` and `new --name` inside `MessagesWriteCommands.swift` (preceding `--direct` / host routing at parser validation, before constructing `MessagesNewOptions`), and register `LoadAttachment` in `Messages.configuration.subcommands`, `WriteAction`, `WriteInvocation.execute`, and disconnect receipt construction in Slice 4!
- **Passive AX guard, positive storage membership, full send/reaction verification & phase-aware `batch()`:**
  - Replace `ensureWritePermissions()` with a 1-line passive `MacPermissions.getAuthStatus(.accessibility)` check before controller creation (no unsolicited OS prompt per `CODING_STANDARDS.md`, covers warm cached controllers, zero per-write SQLite open; map denied status and pre-dispatch Beeper AX throws to `accessibility_permission_required`, `exit 4`, `retrySafe: true`).
  - **Positive storage membership, single-**Conversation** SDK check & exact part verification:** Before `reply`, `react`, `unreact`, `edit`, `undo-send`, or `load-attachment`, verify (1) exact **Message** GUID membership in the target **Conversation** in `chat_message_join` (never substituting requested `conversationId` when `message.threadID == nil`, never conflating two distinct service-specific **Conversations** for the same address), (2) exact mapped part ID returned by `api.getMessage`, and (3) for GUID-only SDK operations (`load-attachment`), verify `chat_message_join` has no conflicting join that Beeper's first-row GUID lookup would resolve to a different **Conversation** (refusing ambiguous multi-**Conversation** mappings pre-UI with `exit 4`, `ambiguous_message_membership`, and zero UI clicks). Resolve canonical **Thread Root** (`threadRootId`) before reply dispatch (retaining scoped `store.replyOriginator` for multipart part `> 0`), compare returned `linkedMessageID` against that resolved **Thread Root**, and keep the requested child in `targetMessageId` and resolved root in `threadRootId` on `WriteReceiptItem`.
  - **Merged `send`/`reply` with full post-send identity verifier:** Route both through `sendMessage(conversationId:text:filePath:quotedMessageId:)` and check Beeper's returned `MessageSendResult` explicitly (`.boolean`/empty → `uncertain`; `.messages` → verify `isSender == true`, `!isErrored`, not `.failPermanent`/`.failRetriable`, canonical **Conversation** identity, exact resolved **Thread Root** `linkedMessageID`, and trimmed text OR sufficient independent file evidence — matching filename + byte size for non-transcodable files or unique post-dispatch transfer metadata; when two concurrent same-name/same-stem sends make identification ambiguous, return `status: "uncertain"` with observed candidate ID and `retrySafe: false` rather than certifying a competing send!). Return immediately with zero extra read when settled; only re-read a matching `.pending` ID (bounded 4s settle, verifying it did not transition to failed); emit `status: "uncertain"` with observed candidate ID and distinct `reply_thread_mismatch` vs `send_unconfirmed` on mismatch.
  - **Unconditional pre/post reaction proof & skin-tone refusal:** Scope `reportErrorMessage` strictly to active write operations (ignoring unrelated background `EventWatcher` reports) and drain attempt-1 retry reports when terminal evidence verifies. Because `0.26.6`'s `waitForMessageSend(..., reactionsOnly: true)` can be satisfied by an unrelated reaction even on ordinary SDK success and `MessageMapper+Associated.swift:73–95` removes the first reaction by participant, prove **every** `react`/`unreact` against `chat.db`: capture pre-dispatch `maxRowId` for `associated_message_guid`, handle an already-satisfied self state explicitly before/without false failure, and post-dispatch verify BOTH (a) a subsequent (`ROWID > preDispatchMaxRowId`) self (`is_from_me = 1`) row for exact `(associated_message_guid, associated_message_type, associated_message_emoji)` matching key and add (`2000..2006`) vs remove (`3000..3006`) direction, AND (b) that the **latest** self row for `(part, key)` leaves the requested state active (`react`) or inactive (`unreact`) — so historical `add → remove → unrelated add` can never certify a write! Reject custom emoji containing Fitzpatrick skin-tone modifiers (`U+1F3FB...U+1F3FF`) pre-UI (`exit 2`, `unsupported_reaction_modifier`, hinting the neutral base emoji) so dispatch, `chat.db` verification, and receipt keys stay 100% literal and exact; note upstream's participant-first scoped readback quirk in `skills/texting/SKILL.md`.
  - **Fail-closed `undo-send`:** Carry `isErrored: Bool` and send status on `EngineMessageSnapshot`; reject failed (`isErrored == true`), `.pending`, or indeterminate targets pre-dispatch (`exit 4`, `cannot_undo_failed_message` / `cannot_undo_pending_message`) without a duplicate `getMessage`, then confirm exact part retraction post-dispatch (a missing post-read returns `status: "uncertain"` rather than claiming remote undo).
  - **3-state `ConversationReadObservation` & phase-tracked sequential **Write Lane** `batch()`:** Replace Boolean `isConversationUnread` with `enum ConversationReadObservation { case unread, read, noIncomingRows }`: `mark-unread` skips if `.unread`, dispatches + verifies if `.read`, and fails closed pre-UI (`exit 4`, `cannot_verify_unread_state`) on `.noIncomingRows` (outgoing-only self-**Conversation**). Delete `timedTarget`; `batch()` awaits each target sequentially on the **Write Lane** and holds the lane until the active task cannot dispatch any more UI work. Track per-item dispatch phase (`preDispatch` vs `dispatched`) explicitly rather than list index: pre-dispatch guard (`exit 4`) or queued `permission_host_busy` before any item dispatches throws `exit 4` (`retrySafe: true`); if any item (including item 1!) has dispatched UI/RPC and then fails, times out, or cancels, emit `status: "uncertain"` (`retrySafe: false`) for that item, stop dispatching further items, retain earlier completed/skipped receipts on a live connection, mark untouched remaining items `status: "not_sent"` (`retrySafe: true`), and exit `5` (`partialFailure: true`). On dropped host socket / lost reply, surface unknown/uncertain outcomes (`exit 5`).
  - **Input validation, mixed-unit-safe covering-index `--expect-latest`, and narrowed `new`:** Reject whitespace-only `send --text` and non-regular/unreadable `--file`; translate `parkedWindowHint` inside the Beeper adapter (updating the hint wording to recommend `cobble stop-host --restart-messages` with no `--primary-instance` reference!). For `--expect-latest` (`SQLiteChatStore+Writes.newestIncomingMessages`), keep the sort-free covering-index seek **`(j.message_date, j.message_id)`** (zero temp B-tree sort) for uniform stores, and when `hasLegacySecondDates` is true for that **Conversation**, run **two unit-specific covering-index range seeks** (`>= 1_000_000_000_000` nanoseconds and `< 1_000_000_000_000` legacy seconds), normalize dates in Swift, apply the exact same `(normalizedDate, messageId)` rule across anchor lookup, filtering, and chronological merge, decode `attributedBody` when `m.text IS NULL`, exclude fully retracted/scheduled/detonated rows, deduplicate by base GUID, and cap `newMessages` at `20` items (reporting overflow count across the merged stream in `hint`). For `new`, keep existing-1:1 DM preflight before dispatch (routing a unique existing 1:1 DM through verified `send`, `created: false`); for genuinely new group creation, verify the exact full participant set and sent **Message** **post-create** (narrowing candidate **Conversation** IDs by recipient **Handle**s first, loading full member sets, returning `status: "uncertain"` if postcondition cannot be proven).
- **Explicit hosted verb: `cobble messages load-attachment <target> --message <id>`:**
  - Runs on the Messages **Write Lane** (`allowDirect: false`).
  - Resolves `<target>`, verifies positive storage membership, no conflicting multi-**Conversation** SDK join (`exit 4`, `ambiguous_message_membership`), and exact mapped part (`exit 3` if missing; `exit 2`, `no_attachments` if part has no attachments; `exit 2`, `no_downloadable_attachments` if part holds only virtual plugin assets with no downloadable local file), capturing the exact expected `attachmentID` set before dispatch.
  - **No-UI fast path:** If every expected `attachmentID` on that part already has `loading == false` AND points to a readable **regular file** on disk (`URLResourceValues.isRegularFile == true` and readable, rejecting directories — works even if screen is locked or AX denied, zero UI calls), returns immediately with `status: "verified"`, `downloaded: false`, and canonical `attachments[]` matching the full `MessageAttachmentItem` read projection (including `voiceNote` and its omission rules).
  - **Offloaded download path:** Checks screen lock + passive Accessibility status (`exit 4` pre-dispatch if blocked), invokes `PlatformAPI.loadAttachment(messageID:)`, re-reads the exact part via Beeper, hex-decodes any PNG path, verifies every originally expected `attachmentID` (rejecting empty or substituted sets and distinguishing a failed sibling attachment on another part from a failed requested attachment) now has terminal transfer state (`loading == false`) and a readable regular file on disk, and returns `status: "verified"`, `downloaded: true`, and canonical `attachments[]`. On post-click timeout, unreadable/missing bytes, or disconnect, return `status: "uncertain"` with `downloaded` omitted (`nil`). Explicitly document in `skills/texting/SKILL.md` that opening a **Conversation** in hidden `Messages.app` to click an attachment cell may mark it read.

---

### 5. Single-Consumer `public` Boundary, Model Cleanup, Test Consolidation & Docs (Slice 5)

- **Compile-checked `public` boundary (`CobbleMessages` → `Sources/cobble/`):**
  - Keep `public` strictly on the compile-checked `Sources/cobble/` inventory in **Interface Contracts** below: `21` directly named public types/aliases (`14` public initializers actually invoked by `Sources/cobble/`), `12` indirectly exposed `Encodable` output DTO types returned inside `SmithPage` / `WriteReceiptItem` (internal synthesized initializers only — zero unused public initializers), and `3` parked Semantic Index types (down from `77` public types and `58` manual `public init`s). Convert remaining test files to `@testable import CobbleMessages` in Slice 5 while keeping one dedicated ordinary-`import CobbleMessages` public-API compilation & DTO test (`MessagesDocsSkillAcceptanceTests.swift` / `CLIContractMessagesAcceptanceTests.swift` public-boundary check) so the public client contract stays compiler-verified.
  - Switch all `11` read/watch output DTOs and `WriteReceiptItem` to `Encodable` (keeping `CobbleMessagesConfig` and the secondary PID record `Codable`), rename `MessageItem.timestamp → at` (deleting 11-line `CodingKeys`), delete `EngineMessageSnapshot.decodeError`, delete `MessagesHandle.swift` and `MessagesTimeParser` (Slice 5, updating `HandleKeysAndContactQueryMatcherTests.swift` in the same commit), delete `ThreadRead` (`commandName: "thread"` directly on `MessagesThread`), make `ConversationArgument` internal and reuse in `Send`, reuse `MessagesFormatting.threadCommand` (exposed `public` for `MessagesWriteCommands`), replace per-message `ISO8601DateFormatter()` with `date.ISO8601Format()`, and share internal SQLite helpers on `SQLiteChatStore` (`static func clampedInt64(_: Int) -> Int64`, `func hasLegacySecondDates(in: OpaquePointer, chatRowId: Int64) -> Bool`, `static func placeholders(count: Int) -> String` — excluding parked `SQLiteChatStore+SemanticScan.swift`; `mapDatabaseError(_:)` already consolidated in Slice 1).
- **Test consolidation (`43 → 37` files in `Tests/CobbleMessagesTests/`):**
  - Create `FixtureSQLiteChatDB.swift` (replaces `18` inline SQLite setup blocks) and `FixtureLineCollector.swift` (replaces `5` line-collector copies); replace hand-rolled `locateCobbleExecutable` with `TestCLI.executable()`.
  - Fold `MessagesExpectLatestPreviewTests.swift` (preserving mixed-date & displayed-timestamp checks), `MessagesSQLiteRetryUnitTests.swift` (preserving busy-contention retry coverage), and `MessagesBatchCancellationTests.swift` (preserving non-cooperative operation / no-second-dispatch proof) into `MessagesExpectLatestOrderingTests.swift`, `MessagesSharedSQLiteAcceptanceTests.swift`, and `MessagesAdvancedWritesUnitTests.swift`.
- **Docs, ADRs & Charter:** Update `docs/adr/0002-beeper-as-sole-messages-engine.md`, `0004-on-demand-permission-host-and-cli-contract.md`, `0005-the-consumer-owns-watch-state.md`, `0012-slim-single-json-output-contract.md`, `docs/designs/cli-contract.md` (marking superseded speaker-first `label` and Watch replay grammar), `README.md` (remove automated filter, 15s batch continuation, and 30m idle default claims), `CODING_STANDARDS.md` (point atomic-write reference to `MessagesHostCoordinator.swift`), `skills/texting/SKILL.md` (remove deleted flags/fields, add `load-attachment`, `--max-turn-messages`, `--view full` links/buttons, global-search `reactionsOmitted`, exact classic/custom/sticker **Reaction** keys + skin-tone refusal & upstream scoped-readback note, PNG disk path note, live-only `watch` gap reconciliation + merge order + limits, and `~/.config/cobble/config.json` keys), and `docs/redesign/architecture-pruning-charter.md`.

---

## Interface Contracts (Compile-Checked `Sources/cobble/` Inventory)

Every `public` type, method, property, and initializer required by the `9` files in `Sources/cobble/` importing `CobbleMessages` (`Cobble.swift`, `WarmHostRouter.swift`, `MessagesCommand.swift`, `MessagesHistoryCommands.swift`, `MessagesWriteCommands.swift`, `MessagesAdvancedWriteCommands.swift`, `MessagesWatchCommand.swift`, `MessagesRoutes.swift`, `SearchHostSources+Messages.swift`):

```swift
// MARK: - 1. Domain Descriptor, Config & Warm Host Service

public enum CobbleMessagesDomain {
    public static let descriptor: DomainDescriptor // allowDirect: false, writeLane: "messages", 3-arg inspectDiagnostics
    public static func register(in registry: DomainRegistry = .shared)
}

public struct CobbleMessagesConfig: Codable, Sendable, Equatable {
    public let autoMarkRead: Bool              // default: true
    public let secondaryIdleTimeout: String    // default: "2h" (duration string or "never")

    static func validate(rawData: Data, fileURL: URL) throws // exact (Data, URL) throws -> Void signature for DomainDescriptor
}

public extension SmithConfig {
    var messages: CobbleMessagesConfig { get } // read by MessagesWriteCommands.swift (autoMarkRead) & coordinator
}

public extension DoctorReport {
    var orphanedMessagesPids: [Int32] { get }
}

public struct MessagesWarmService: Sendable {
    public let coordinator: MessagesHostCoordinator
    public let watchService: MessagesWatchService

    public init(contactResolver: ContactResolver = ContactResolver())
}

public final class MessagesHostCoordinator: Sendable {
    public func performRead<T: Sendable>(
        _ work: @Sendable (MessagesReadService) async throws -> T
    ) async throws -> T
    public func performWrite<T: Sendable>(
        _ work: @Sendable (MessagesWriteService) async throws -> T
    ) async throws -> T
    public static func restartPrimaryMessages() async throws // called by WarmHostRouter.swift (`stop-host --restart-messages`)
}

// MARK: - 2. Read & Watch Services, Options & Encodable Output Types

public final class MessagesReadService: Sendable {
    public func unread(_ options: MessagesReadOptions) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem>
    public func recent(_ options: MessagesReadOptions) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem>
    public func owe(_ options: MessagesReadOptions) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem>
    public func thread(_ options: MessagesThreadOptions) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem>
    public func search(_ options: MessagesSearchOptions) async throws -> SmithPage<MessagesOutcomeExtras, SearchHitItem>
    public func who(query: String, view: OutputView = .summary) async throws -> SmithPage<MessagesOutcomeExtras, WhoConversationItem>
}

public struct MessagesWatchService: Sendable {
    public func run(
        _ options: MessagesWatchOptions = MessagesWatchOptions(),
        emit: @escaping @Sendable (String) -> Void,
        waitUntilCancelled: @escaping @Sendable () async -> Void
    ) async throws -> SmithExitCode
}

public struct MessagesReadOptions: Sendable, Equatable {
    public var noGroups: Bool
    public var limit: Int?
    public var maxTurnMessages: Int?           // default: 50, allowed: 1...100
    public var since: String?
    public var before: String?
    public var cursor: String?
    public var view: OutputView

    public init(
        noGroups: Bool = false, limit: Int? = nil, maxTurnMessages: Int? = nil,
        since: String? = nil, before: String? = nil, cursor: String? = nil,
        view: OutputView = .summary
    )
}

public struct MessagesThreadOptions: Sendable, Equatable {
    public var target: String
    public var lines: Int?
    public var maxTurnMessages: Int?           // default: 50, allowed: 1...100 (ignored when lines or all is set)
    public var since: String?
    public var before: String?
    public var all: Bool
    public var from: String?
    public var cursor: String?
    public var view: OutputView

    public init(
        target: String, lines: Int? = nil, maxTurnMessages: Int? = nil,
        since: String? = nil, before: String? = nil, all: Bool = false,
        from: String? = nil, cursor: String? = nil, view: OutputView = .full
    )
}

public struct MessagesSearchOptions: Sendable, Equatable {
    public var query: String
    public var inTarget: String?
    public var from: String?
    public var since: String?
    public var before: String?
    public var mediaOnly: Bool
    public var limit: Int?
    public var cursor: String?
    public var view: OutputView

    public init(
        query: String, inTarget: String? = nil, from: String? = nil,
        since: String? = nil, before: String? = nil, mediaOnly: Bool = false,
        limit: Int? = nil, cursor: String? = nil, view: OutputView = .summary
    )
}

public enum WatchEventType: String, Encodable, Sendable, Equatable, CaseIterable {
    case ready
    case messageUpserted = "message.upserted"
    case messageUpdated = "message.updated"
    case messageDeleted = "message.deleted"
    case reactionUpserted = "reaction.upserted"
    case reactionDeleted = "reaction.deleted"
    case conversationUpdated = "conversation.updated"
    case conversationDeleted = "conversation.deleted"
    case warning
}

public struct MessagesWatchOptions: Sendable, Equatable {
    public var chatTargets: [String]
    public var eventTypes: Set<WatchEventType>? // nil = all event types (`ready` & `warning` always emit)
    public var debounceMilliseconds: Int

    public init(chatTargets: [String] = [], eventTypes: Set<WatchEventType>? = nil, debounceMilliseconds: Int = 250)
    public static func parseEventTypes(_ raw: [String]) throws -> Set<WatchEventType>?
}

// Indirectly exposed Encodable-only output DTOs (12 types; internal synthesized inits — zero unused public inits):
//   MessagesOutcomeExtras (contactsAccess: String?, reactionsOmitted: Bool?)
//   ConversationReadItem (removes reactionOnly/automated/windowEmpty; adds truncated: Bool?, olderCursor: String?)
//   SearchHitItem, WhoConversationItem, MessageTurn, MessageParticipant, MessageReactionGroup,
//   MessageReactionItem, MessageAttachmentItem (canonical full projection including voiceNote), ConversationInlineError
//   MessageItem (Swift property `at: String`; optional `links: [MessageLinkItem]?` & `buttons: [MessageButtonItem]?` on --view full / watch)
//   MessageLinkItem (url: String, title: String?), MessageButtonItem (label: String, url: String)

// MARK: - 3. Single Merged Write Service, Options & WriteReceiptItem

public typealias MessagesWritePage = SmithPage<EmptyOutcomeExtras, WriteReceiptItem>

public final class MessagesWriteService: Sendable {
    public static func unsupportedSIPOnError(feature: String) -> SmithError
    public static func validateSend(_ options: MessagesSendOptions) throws
    public static func validateCreation(_ options: MessagesNewOptions) throws
    public static func validateReply(_ options: MessagesReplyOptions) throws
    public static func reactionKey(_ raw: String) throws -> String // exact 6 classic keys or single neutral Unicode emoji (no love/haha, rejects skin-tone modifiers)

    public func send(_ options: MessagesSendOptions) async throws -> MessagesWritePage
    public func createConversation(_ options: MessagesNewOptions) async throws -> MessagesWritePage
    public func reply(_ options: MessagesReplyOptions) async throws -> MessagesWritePage
    public func react(_ options: MessagesReactionOptions) async throws -> MessagesWritePage
    public func unreact(_ options: MessagesReactionOptions) async throws -> MessagesWritePage
    public func edit(_ options: MessagesEditOptions) async throws -> MessagesWritePage
    public func undoSend(_ options: MessagesUndoSendOptions) async throws -> MessagesWritePage
    public func markRead(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage
    public func markUnread(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage
    public func mute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage
    public func unmute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage
    public func notifyAnyway(_ options: MessagesNotifyAnywayOptions) async throws -> MessagesWritePage
    public func loadAttachment(_ options: MessagesLoadAttachmentOptions) async throws -> MessagesWritePage
}

public struct MessagesSendOptions: Sendable, Equatable {
    public let target: String; public let texts: [String]; public let filePath: String?
    public let markRead: Bool?; public let expectLatest: String?
    public init(target: String, texts: [String] = [], filePath: String? = nil, markRead: Bool? = nil, expectLatest: String? = nil)
}
public struct MessagesNewOptions: Sendable, Equatable {
    public let recipients: [String]; public let text: String; public let markRead: Bool?
    public init(recipients: [String], text: String, markRead: Bool? = nil)
}
public struct MessagesReplyOptions: Sendable, Equatable {
    public let target: String; public let messageId: String; public let text: String?; public let filePath: String?
    public let markRead: Bool?; public let expectLatest: String?
    public init(target: String, messageId: String, text: String? = nil, filePath: String? = nil, markRead: Bool? = nil, expectLatest: String? = nil)
}
public struct MessagesReactionOptions: Sendable, Equatable {
    public let target: String; public let messageId: String; public let reaction: String; public let markRead: Bool?
    public init(target: String, messageId: String, reaction: String, markRead: Bool? = nil)
}
public struct MessagesEditOptions: Sendable, Equatable {
    public let target: String; public let messageId: String; public let text: String
    public init(target: String, messageId: String, text: String)
}
public struct MessagesUndoSendOptions: Sendable, Equatable {
    public let target: String; public let messageId: String
    public init(target: String, messageId: String)
}
public struct MessagesBatchTargetOptions: Sendable, Equatable {
    public let targets: [String]
    public init(targets: [String])
}
public struct MessagesNotifyAnywayOptions: Sendable, Equatable {
    public let target: String
    public init(target: String)
}
public struct MessagesLoadAttachmentOptions: Sendable, Equatable {
    public let target: String; public let messageId: String
    public init(target: String, messageId: String)
}

public struct WriteReceiptItem: Encodable, Sendable, Equatable {
    public let conversationId: String?         // optional for disconnected `new`
    public let status: String                  // "verified" | "uncertain" | "not_sent" | "failed"
    public let retrySafe: Bool?
    public let sentMessageId: String?
    public let targetMessageId: String?
    public let threadRootId: String?           // preserved for verified/uncertain replies
    public let created: Bool?
    public let markedRead: Bool?
    public let warning: String?
    public let hint: String?
    public let nextCommand: String?
    public let itemKind: String?
    public let error: ConversationInlineError?
    public let candidates: [SmithCandidate]?
    public let downloaded: Bool?               // load-attachment: false if local, true if fetched, nil on uncertain/non-load verbs
    public let attachments: [MessageAttachmentItem]? // load-attachment resolved attachments (canonical MessageAttachmentItem projection)

    // Exact existing parameter order preserved; new load-attachment fields appended with defaults.
    public init(
        conversationId: String? = nil, status: String, retrySafe: Bool? = nil,
        sentMessageId: String? = nil, targetMessageId: String? = nil, threadRootId: String? = nil,
        created: Bool? = nil, markedRead: Bool? = nil, warning: String? = nil,
        hint: String? = nil, nextCommand: String? = nil, itemKind: String? = nil,
        error: ConversationInlineError? = nil, candidates: [SmithCandidate]? = nil,
        downloaded: Bool? = nil, attachments: [MessageAttachmentItem]? = nil
    )
}

// MARK: - 4. Utilities & Parked Semantic Index Public Seam

public enum MessagesFormatting {
    public static func threadCommand(for conversationId: String) -> String // reused by MessagesWriteCommands
}

// Parked Semantic Index seam (unchanged for MessagesCommand.IndexScan & SearchHostSources+Messages.swift):
//   public struct SQLiteChatStore { public init(databaseURL: URL = ...) ; public func scanConversationsForIndexing(...) throws -> MessagesSemanticScanBatch }
//   public struct MessagesSemanticScanBatch { public let nextCursor: String? ; public let conversations: [MessagesSemanticConversation] }
//   public enum MessagesConversationExclusion { public static func matches(_: String, patterns: [String]) -> Bool }
```

---

## Unified Contract Changes

| Surface | Item | Before | After | Reason / Charter Rule |
| --- | --- | --- | --- | --- |
| **CLI Route** | `cobble messages ... --direct` | Allowed (`allowDirect: true`) | Explicit `--direct` exits `4` (`direct_not_allowed`); config `direct: true` routes via **Permission Host** | Host-only cutover (`DirectExecutionPolicy`); deletes multi-host tracker & `MessagesAsyncBridge` |
| **CLI Verbs** | `load-attachment <target> --message <id>` | Absent (agent stuck on `loading: true`) | Added (hosted, **Write Lane**, no-UI fast path if local, else Beeper `loadAttachment` → verified `attachments[]`) | Unlocks Beeper `0.26.6` `loadAttachment` for offloaded files |
| **CLI Flags (removed)** | `--dry-run`, `--no-dry-run`, `--primary-instance`, `--skip-reaction-only`, `--no-automated`, `--include-automated`, `--context-since`, `unread --all`, `watch --after-rowid` | Accepted | Removed (unknown flag → `exit 2`; `watch --full` already absent from parser) | Charter Rules 1, 2, 9 + Beeper-first simplification |
| **CLI Flags (added)** | `--max-turn-messages <1...100>` (`unread`, `recent`, `owe`, `thread`) | Absent (5-day cutoff hid older unreads) | Optional `1...100` (default `50`); sets `truncated: true` + `olderCursor` (and `nextCursor` on `thread`) when clipped | Keeps all-age chats readable while bounding outlier **Turns** |
| **CLI Input** | `react` / `unreact --reaction` | Accepted `love`/`haha` aliases; read collapsed classic `laugh` → `"😂"` | Accepts & emits exact 6 classic keys (`heart`, `like`, `dislike`, `laugh`, `emphasize`, `question`) and literal custom emoji (`😂`, `❤️`); preserves `"sticker": "🖼️"` on read/watch (`isEmoji == false`); rejects Fitzpatrick skin-tone modifiers pre-UI (`exit 2`) | Eliminates classic vs. custom collision and lossy skin-tone mismatch while preserving sticker display |
| **Env & Error Codes** | `COBBLE_MESSAGES_PRIMARY_INSTANCE`, `primary_controller_in_use`, `target_timeout`, `parkedWindowHint` | Supported primary override & 15s batch race timeout | Removed; `batch()` runs sequentially on **Write Lane** with per-item dispatch-phase tracking (exit `4` pre-dispatch; `uncertain`/`not_sent` `exit 5` after dispatch); `parkedWindowHint` recommends `cobble stop-host --restart-messages` only | Single hidden secondary mode; eliminates live UI collision |
| **Config** | `messages.defaultDryRun`, `messages.primaryInstance`, `messages.writeHostIdleTimeout`, `messages.secondaryIdleTimeout` | Accepted all 4 (`secondaryIdleTimeout` default `"30m"`) | Retired first 3 (keyed decode ignores unknown keys; valid partial configs keep defaults); `secondaryIdleTimeout` defaults to `"2h"` | Charter Rules 2, 9 |
| **JSON Output** | `ConversationReadItem`, `MessagesOutcomeExtras`, `MessageItem`, `WriteReceiptItem`, `watch` | `reactionOnly`, `automated`, `automatedHidden`, `windowEmpty`, top-level `dryRun`, `status: "dry_run"`, `highWaterRowId`, `replayed`; `links`/`buttons` dropped; speaker-sorted `label`; unscoped search hydrated reactions | Removed dead keys; added `truncated: true` + `olderCursor` (when clipped), `reactionsOmitted: true` (global `search` outcome), `links`/`buttons` on `--view full` & `watch`, `downloaded`/`attachments` (canonical `MessageAttachmentItem` incl. `voiceNote`) on `load-attachment`, deterministic first-3-members `label`, hex-decoded PNG `path`, `watch` `--events` preserving all 9 `WatchEventType` cases (`ready` first + terminal `warning` `code: "watch_buffer_overflow"` `exit 5` on inbox overflow + `unkeyed_reaction_removal` warning), and creation-date-bounded `search --since` | Charter Rules 2, 6 + Beeper `0.26.6` native contract |
| **ADRs & Docs** | ADRs `0002`, `0004`, `0005`, `0012`, `docs/designs/cli-contract.md`, `README.md`, `CODING_STANDARDS.md`, `skills/texting/SKILL.md` | Documented 5-day buffer, `--dry-run`, `--after-rowid`, `allowDirect: true`, `"30m"`, automated filters, 15s batch continuation, speaker-first `label`, `LiveSecondaryMessagesRuntime.swift` | Updated in Slice 5 to match live-only `watch` (with explicit gap-reconciliation merge order & limits), Beeper-first reads/writes, `allowDirect: false`, `"2h"`, `MessagesHostCoordinator.swift`, and `load-attachment` | Charter Rule 2 |

---

## Risks & Mitigations

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| **Native `searchMessages` skips RCS card titles absent from raw `m.text`/`m.attributedBody`** | Low | Low | Document in `skills/texting/SKILL.md` that `search` matches **Message** bodies while `thread --view full` exposes full RCS `links`/`buttons`; follow empty `hasMore: true` pages and run paired same-**Conversation** benchmarks pre-merge. |
| **Removing `--after-rowid` leaves consumers without row-ID gap replay on `watch`** | Certain | Low (`ADR 0005` already required `recent --since` for edits/unsends/unreads) | Document the gap-reconciliation sequence (`watch` subscribe → `ready` → `recent --since` + `thread --since --all` → apply buffered live frames after snapshot) and explicit loss policy (deleted **Conversations**, mute/pin/read/title state changes, reaction/attachment-only old changes) in updated `ADR 0005` and `skills/texting/SKILL.md`. |
| **Secondary `Messages.app` teardown killing personal `Messages.app` or Beeper Desktop's secondary** | Low | High | Positive launch provenance (host open lock FD), held-inode exclusive `flock` across **both** live-owner handoff and crash/orphan termination, revalidation of `startTime`, bundle ID, `activationPolicy != .regular`, and held lease before every signal (`SIGTERM` and `SIGKILL`), and failing closed (leaving unprovable processes untouched) on pre-journal crashes. Foreign-leased PIDs stay out of `orphanedMessagesPids`. |
| **Removing `timedTarget` lets a wedged Beeper AX call hold the **Write Lane**** | Low | Medium | Beeper `0.26.6` bounds post-action waits (`3s`/`5s`/`45s`/`60s`); sequential `await` holds the lane until active UI work cannot re-dispatch, and `cobble stop-host --force` handles a genuinely wedged host. |
| **Concurrent outgoing **Message** on another device or multi-**Conversation** `chat_message_join` misattributes a write** | Low | High | Retain full in-memory post-send verification (sender `== true`, canonical **Conversation**, text or unambiguous file evidence, exact resolved **Thread Root**, settled status — returning `uncertain` on competing same-name/same-stem ambiguity) and positive `chat_message_join` membership + single-**Conversation** SDK check + exact part verification before every targeted write. |
| **Upstream `0.26.6` `MessageMapper+Associated` removes first reaction by participant, `waitForMessageSend` ignores key/direction, and `deleteMessage` re-checks `isErrored` internally** | Medium | Medium | Verify **every** `react`/`unreact` against pre-dispatch `maxRowId` + latest final `chat.db` self row for exact `(part, key, direction)`, reject lossy Fitzpatrick skin-tone modifiers pre-UI (`exit 2`), reject failed/pending/indeterminate targets pre-UI on `undo-send`, and document upstream's participant-first scoped readback quirk in `skills/texting/SKILL.md`. |
| **`load-attachment` clicking an offloaded cell may mark the **Conversation** read or time out** | Medium | Medium | Fast-path already-readable regular files with zero UI (`downloaded: false`, works while locked/AX-denied); reject virtual-only plugin assets pre-UI; verify every expected `attachmentID` has terminal transfer state and readable regular file post-download; omit `downloaded` on `uncertain`; test live on a genuinely offloaded self-only attachment before PR handover. |

---

## Exact File-by-File Plan (5 Independently Compilable Slices)

Every slice leaves `swift build --build-tests && swift test` green on the Core-first (`ADR 0018`) base.

### Relocated & Retired Symbols Table (Complete)

| Symbol(s) | Old Home | New Home / Disposition (Slice) |
| --- | --- | --- |
| `MessagesWatchBroadcaster` | `SecondaryInstance/MessagesHostCoordinator.swift` | `Watch/MessagesWatchBroadcaster.swift` (Slice 1; `MessagesLane` made `internal`) |
| `LiveSecondaryMessagesRuntime.restart()` | `SecondaryInstance/LiveSecondaryMessagesRuntime.swift` | `MessagesHostCoordinator.restartPrimaryMessages()` (Slice 1; `WarmHostRouter.swift:116`) |
| `LiveSecondaryMessagesRuntime.isScreenLocked()` | `SecondaryInstance/LiveSecondaryMessagesRuntime.swift` | `MessagesHostCoordinator.isScreenLocked()` (Slice 1) |
| `MessagesAsyncBridge` | `Sources/cobble/MessagesCommand.swift` | Deleted (Slice 1; hosted `Watch` uses async streaming `CommandRoute`) |
| `SQLiteChatStore.attemptWriteProbeForTesting()` | `Sources/CobbleMessages/SQLiteChatStore.swift` | Deleted (Slice 1; tests call `withReadOnlyDatabase` directly) |
| `SQLiteChatStore.normalizedHandle(_:)` | `Writes/SQLiteChatStore+Writes.swift` | Deleted (Slice 1; callers use `ContactResolver.normalizeHandle` / `HandleKeys`) |
| `MessagesExtendedReadStore` | `Reads/MessagesExtendedReadStore.swift` | Deleted (Slice 2; handle lookup unified on `MessagesReadEngine.conversations(matchingHandles:)`) |
| `MessageReactionItem` | `Reads/MessagesReadModels.swift` | `Watch/MessagesWatchModels.swift` (Slice 2) |
| `MessageHistoryRequest`, `HistoryChangeMode`, `ConversationListingResult`, `FastSearch*`, `MessageReadWindow`, `MessageSenderFilter`, `SearchSelection` | `Reads/MessagesReadRequests.swift`, `Reads/MessagesExtendedReadFilters.swift` | Merged into `Reads/MessagesReadEngine.swift` (Slice 2; `ReadWindow` deleted) |
| `SearchHitItem`, `WhoConversationItem`, `MessagesThreadOptions`, `MessagesSearchOptions` | `Reads/MessagesExtendedReadModels.swift` | Merged into `Reads/MessagesReadModels.swift` (Slice 2) |
| `SQLiteChatStore.messageRowId(guid:)` | `Watch/SQLiteChatStore+Watch.swift` | Deleted (Slice 3; live `Watch` calls existing `SQLiteChatStore.messageRowIds(guids:)` in `SQLiteChatStore+Metadata.swift` keyed by bare GUID) |
| `EngineReplyOutcome` | `Writes/EngineReplyOutcome.swift` | Deleted (Slice 4; merged into `EngineSendOutcome` in `Writes/MessagesWriteEngine.swift`) |
| `MessagesReplyOptions`, `MessagesReactionOptions`, `MessagesEditOptions`, `MessagesUndoSendOptions`, `MessagesBatchTargetOptions`, `MessagesNotifyAnywayOptions` | `Writes/MessagesAdvancedWriteModels.swift` | Moved into `Writes/MessagesWriteModels.swift` alongside `MessagesLoadAttachmentOptions` (Slice 4) |
| `MessagesAdvancedWriteService` & `MessagesAdvancedWriteHelpers` | `Writes/MessagesAdvancedWriteService.swift`, `Writes/MessagesAdvancedWriteHelpers.swift` | Merged into `Writes/MessagesWriteService.swift` & `Writes/MessagesWriteShared.swift` (Slice 4) |
| `mapReadDatabaseError` / `mapDatabaseError` | `LiveBeeperMessagesEngine.swift`, `Writes/LiveBeeperMessagesEngine+Writes.swift` | Single owner `SQLiteChatStore.mapDatabaseError(_:)` (Slice 1) |
| `MessagesHandle` (`typealias HandleKeys`) | `Sources/CobbleMessages/MessagesHandle.swift` | Deleted (Slice 5; call `HandleKeys` directly) |
| `MessagesTimeParser` (`typealias SmithTimeParser`) | `Sources/CobbleMessages/MessagesFormatting.swift` | Deleted (Slice 5; call `SmithTimeParser` directly) |
| `ThreadRead` | `Sources/cobble/MessagesCommand.swift` | Deleted (Slice 5; `commandName: "thread"` directly on `MessagesThread`) |
| `ConversationArgument` (`private` in `MessagesAdvancedWriteCommands.swift`) | `Sources/cobble/MessagesAdvancedWriteCommands.swift` | Made `internal` and reused in `Send` (`MessagesWriteCommands.swift`, Slice 5) |
| `MessagesFormatting.threadCommand(for:)` | `Sources/CobbleMessages/MessagesFormatting.swift` | Made `public` and reused in `WriteInvocation` (Slice 5) |

### Slice 1 — Host-Only Cutover, Lease-Safe Single-PID Lifecycle & Core Alignment
- **Delete (`3`):** `SecondaryInstance/LiveSecondaryMessagesRuntime.swift`, `SecondaryInstance/MessagesProcessProbe.swift`, `SecondaryInstance/SecondaryMessagesRuntime.swift`.
- **Create (`1`):** `Watch/MessagesWatchBroadcaster.swift`.
- **Modify (all consumers migrated atomically):** `MessagesDomainDescriptor.swift`, `MessagesConfig.swift`, `SQLiteChatStore.swift`, `Writes/SQLiteChatStore+Writes.swift`, `SecondaryInstance/MessagesHostCoordinator.swift` (`internal` `MessagesLane`), `LiveBeeperMessagesEngine.swift` (`useSecondaryInstance: true`, drop `watcherActive`, use `SQLiteChatStore.mapDatabaseError`), `Reads/MessagesTargetMatching.swift`, `Writes/MessagesWriteShared.swift`, `Writes/MessagesWriteService.swift`, `Writes/MessagesAdvancedWriteService.swift`, `Writes/MessagesAdvancedWriteHelpers.swift` (drop deleted `defaultDryRun` / `SecondaryMessagesRuntime` calls while keeping explicit `--dry-run` compiling until Slice 4), `Writes/LiveBeeperMessagesEngine+Writes.swift`, `Watch/LiveBeeperMessagesEngine+Watch.swift` (`IMessageHost.isEventWatching`), `Sources/cobble/CommandRoute.swift` (async/hosted streaming route), `Sources/cobble/MessagesRoutes.swift`, `Sources/cobble/MessagesCommand.swift` (drop `MessagesAsyncBridge`), `Sources/cobble/MessagesWriteCommands.swift`, `Sources/cobble/MessagesWatchCommand.swift`, `Sources/cobble/WarmHostRouter.swift:116`.

### Slice 2 — Beeper-First Reads, Lazy Paging, Bounded Previews & Rich Links/RCS
- **Delete (`7`):** `Reads/MessagesExtendedReadStore.swift`, `Reads/MessagesExtendedReadModels.swift`, `Reads/MessagesExtendedReadFilters.swift`, `Reads/MessagesReadRequests.swift`, `Reads/MessagesReadService+Search.swift`, `Reads/MessagesReadService+Selection.swift`, `Reads/MessagesReadService+Thread.swift`.
- **Modify (all consumers migrated atomically):** `LiveBeeperMessagesEngine.swift`, `SQLiteChatStore+Metadata.swift`, `MessagesFormatting.swift`, `Reads/SQLiteChatStore+ExtendedReads.swift`, `Reads/LiveBeeperMessagesEngine+FastReads.swift`, `Reads/MessagesReadEngine.swift` (including relocated `HistoryChangeMode`), `Reads/MessagesReadModels.swift`, `Reads/MessagesReadRendering.swift`, `Reads/MessagesReadService.swift`, `Reads/MessagesReadService+Conversations.swift`, `Reads/MessagesReadService+Targets.swift`, `Reads/MessagesTargetMatching.swift`, `SecondaryInstance/MessagesHostCoordinator.swift` (drop `indexStore`), `MessagesDomainDescriptor.swift` (drop `indexStore`), `Watch/MessagesWatchFrames.swift` (drop `resolveAttachmentPath` call), `Writes/LiveBeeperMessagesEngine+Writes.swift` (drop `resolveAttachmentPath`; update transitional `MessagesReadEngine` witnesses until Slice 4 drops `writeReadEngine`), `Sources/cobble/MessagesCommand.swift`, `Sources/cobble/MessagesHistoryCommands.swift`.

### Slice 3 — Live-Only Beeper `watch` & Shared Rendering
- **Delete (`1`):** `Watch/SQLiteChatStore+Watch.swift`.
- **Modify:** `Watch/LiveBeeperMessagesEngine+Watch.swift` (retarget row IDs to bare-GUID `SQLiteChatStore.messageRowIds(guids:)`, `.read`-only patch filter, batch-correlated typed removal + `unkeyed_reaction_removal` warning, project `links`/`buttons`, single 3-arg `startWatching`), `Watch/MessagesWatchFrames.swift` (delegate to `MessagesReadRendering(..., view: .full).makeMessage(..., includeSender: true)`, `watch_buffer_overflow` warning frame), `Watch/MessagesWatchModels.swift` (keep all 9 `Encodable` `WatchEventType` cases), `Watch/MessagesWatchService.swift` (drop replay, pre-subscribe multi-match `--chat`, generation-guarded async flush across `await`, bounded pre-filtered subscriber queue + deliverable overflow exit `5`), `Watch/MessagesWatchBroadcaster.swift`, `Sources/cobble/MessagesWatchCommand.swift`.

### Slice 4 — Single Write Service, Beeper-Aligned Verification, Sequential `batch()` & `load-attachment`
- **Delete (`4`):** `Writes/EngineReplyOutcome.swift`, `Writes/MessagesAdvancedWriteModels.swift`, `Writes/MessagesAdvancedWriteService.swift`, `Writes/MessagesAdvancedWriteHelpers.swift`.
- **Modify:** `Writes/MessagesWriteEngine.swift`, `Writes/MessagesWriteModels.swift` (preserving existing `WriteReceiptItem.init` label order + appending `downloaded`/`attachments`), `Writes/MessagesWriteService.swift`, `Writes/MessagesWriteShared.swift`, `Writes/LiveBeeperMessagesEngine+Writes.swift`, `Writes/LiveBeeperMessagesEngine+AdvancedWrites.swift`, `Writes/SQLiteChatStore+Writes.swift` (mixed-unit-safe covering-index `--expect-latest` + pre/post reaction DB proof), `SecondaryInstance/MessagesHostCoordinator.swift` (single `MessagesWriteService`, drop `writeReadEngine`), `MessagesDomainDescriptor.swift` (drop `writeReadEngine`), `Sources/cobble/MessagesCommand.swift` (register `LoadAttachment`), `Sources/cobble/MessagesRoutes.swift`, `Sources/cobble/MessagesWriteCommands.swift` (CLI-side `new --title`/`--name` SIP guard, `LoadAttachment` dispatch & disconnect receipt), `Sources/cobble/MessagesAdvancedWriteCommands.swift`.

### Slice 5 — Narrow `public` Boundary, Model Cleanup, Test Consolidation & Docs
- **Delete (`1`):** `Sources/CobbleMessages/MessagesHandle.swift`.
- **Modify:** Apply compile-checked `public` boundary across `Sources/CobbleMessages/`, `Encodable`-only output DTOs, `MessageItem.at`, `decodeError` removal, `MessagesTimeParser` & `ThreadRead` removal, `ConversationArgument` & `threadCommand` reuse, `date.ISO8601Format()`, `SQLiteChatStore.clampedInt64`, `hasLegacySecondDates`, `placeholders(count:)` (excluding parked `SQLiteChatStore+SemanticScan.swift`), plus ADRs `0002`, `0004`, `0005`, `0012`, `docs/designs/cli-contract.md`, `README.md`, `CODING_STANDARDS.md`, `skills/texting/SKILL.md`, and `docs/redesign/architecture-pruning-charter.md`.

### Exact Per-File Test Dispositions (All `43` `Tests/CobbleMessagesTests/` Files + Cross-Target Tests)

| Test File | Slice(s) Touched | Exact Disposition & Required Coverage |
| --- | :---: | --- |
| `FixtureSQLiteChatDB.swift` *(new)*, `FixtureLineCollector.swift` *(new)* | 5 | **Create** shared synthetic `chat.db` builder (replaces 18 inline copies) and thread-safe line collector (replaces 5 copies). |
| `FixtureSecondaryMessagesRuntime.swift` | 1 | **Delete** in Slice 1 alongside all runtime-fixture callers (replaced by compact injected probe closure on `MessagesHostCoordinator`). |
| `FixtureMessagesExtendedReadStore.swift` | 2 | **Delete** in Slice 2 alongside `MessagesExtendedReadStore`. |
| `MessagesLatestMessageIdTests.swift` | 2 | **Delete** in Slice 2 after transplanting nonempty-Turn `latestMessageId` assertion into `MessagesCoreReadsAcceptanceTests.swift`. |
| `FixtureMessagesWatchStore.swift` | 3 | **Delete** in Slice 3 after migrating replay assertions in `CLIContractMessagesAcceptanceTests`, `MessagesEngineContractTests`, `MessagesWatch*`, and `MessagesWriteAndWatchEdgeTests`. |
| `FixtureMessagesAdvancedWriteEngine.swift` | 4 | **Delete / Merge** into `FixtureMessagesWriteEngine.swift` in Slice 4 (preserving scripted errors and post-dispatch behavior). |
| `MessagesExpectLatestPreviewTests.swift` | 4, 5 | Update schema (`j.message_date`) in Slice 4; **fold** (preserving mixed-date & displayed-timestamp tests) into `MessagesExpectLatestOrderingTests.swift` in Slice 5. |
| `MessagesSQLiteRetryUnitTests.swift` | 5 | **Fold** (preserving lock-contention retry coverage) into `MessagesSharedSQLiteAcceptanceTests.swift` in Slice 5. |
| `MessagesBatchCancellationTests.swift` | 1, 4, 5 | Update runtime in Slice 1; replace `timedTarget` test with non-cooperative operation / no-second-dispatch lane proof in Slice 4; **fold** into `MessagesAdvancedWritesUnitTests.swift` in Slice 5. |
| `LiveSecondaryMessagesRuntimeTests.swift` | 1 | **Rewrite** in Slice 1: correlated launch provenance, atomic `{ pid, startTime }`, `2h`/`"never"`/short idle timeout, held-inode `flock` foreign-lease exclusion, PID reuse, regular-app exclusion, multi-entry legacy journal migration, restart, and idle-vs-active-watch survival. |
| `MessagesConfigCompatibilityTests.swift` | 1 | **Update** in Slice 1: `secondaryIdleTimeout` (`"2h"` default, overrides, `"never"`), partial/empty valid objects, ignored retired keys (`defaultDryRun`/`primaryInstance`/`writeHostIdleTimeout`), and top-level `hostIdleTimeout` preserved. |
| `MessagesDoctorDiagnosticTests.swift` | 1 | **Update** in Slice 1: 3-arg `inspectDiagnostics`, `orphanedMessagesPids` summary omission / full inclusion, and exclusion of foreign-leased PIDs. |
| `HostedMessagesTransportTests.swift`, `UnifiedMessagesHostAcceptanceTests.swift` | 1, 3, 4 | **Update**: Slice 1 host-only routes & idle concurrency; Slice 3 live-only subscriber lifecycle; Slice 4 merged `performWrite` & `load-attachment` disconnect receipt. |
| `CLIContractMessagesAcceptanceTests.swift` | 1, 2, 3, 4, 5 | **Update**: Slice 1 runtime; Slice 2 bounded preview / `label` / `links` / `buttons` / 26-member byte budget; Slice 3 live-only `watch` shapes; Slice 4 merged write service; Slice 5 `@testable import CobbleMessages`. |
| `FixtureMessagesReadEngine.swift` | 2, 5 | **Update** in Slice 2 with lazy page/continuation and mandatory native search/target seams; Slice 5 `internal` projection. |
| `MessagesCoreReadsAcceptanceTests.swift`, `MessagesCoreReadsUnitTests.swift`, `MessagesReadsContractAcceptanceTests.swift`, `MessagesCatchUpTests.swift` | 1, 2, 3, 5 | **Update**: Slice 1 config/probe; Slice 2 lazy `limit + 1` paging, edited-chat ranking, bounded 2-**Turn** preview (`50`/`100`, `truncated`, `olderCursor`), hex PNG decode, canonical reaction keys, `links`/`buttons`; Slice 3 gap-reconciliation; Slice 5 `@testable` & shared fixtures. |
| `MessagesExtendedReadsAcceptanceTests.swift`, `MessagesExtendedReadsUnitTests.swift` | 2 | **Update** in Slice 2 for native `searchMessages` (empty `hasMore` continuation, `--from target` multi-sender group isolation, global `reactionsOmitted: true` vs. scoped reactions). |
| `MessagesOweLastSpeakerTests.swift`, `MessagesTitleTargetTests.swift` | 1, 2, 4 | **Update**: Slice 1 runtime; Slice 2 `owe` final-page lookahead + partial/full retraction + `style = 43` titled group inclusion (excluding titled 1:1 `style = 45` **Conversations**) + zero-`listConversations` target lookup; Slice 4 merged write targets. |
| `FixtureMessagesWatchEngine.swift`, `HostedMessagesWatchTests.swift`, `MessagesWatchAcceptanceTests.swift`, `MessagesWatchUnitTests.swift` | 3 | **Update** in Slice 3: live-only `watch` (no replay), `.read`-only patch filter, pre-subscribe `--chat` + group titles, batch-correlated typed reaction removal, generation-guarded debounce cancel, bounded pre-filtered queue + `watch_buffer_overflow` (`exit 5`) isolating fast peers. |
| `FixtureMessagesWriteEngine.swift`, `UnscriptedWrites.swift`, `MessagesWriteHostAcceptanceTests.swift`, `MessagesWriteHostUnitTests.swift`, `MessagesAdvancedWritesAcceptanceTests.swift`, `MessagesAdvancedWritesUnitTests.swift`, `MessagesEngineContractTests.swift`, `MessagesInputAliasTests.swift`, `MessagesSearchAndBatchEdgeTests.swift`, `MessagesWriteAndWatchEdgeTests.swift` | 1, 2, 3, 4, 5 | **Update** across touching slices: Slice 1 runtime/config/`--direct`; Slice 2 read protocol; Slice 3 replay removal; Slice 4 merged service, full send/file/root verifier, positive storage membership + part proof, exact reaction DB verification, passive AX check, 3-state `mark-unread`, sequential `batch()` + phase-aware exit 4/5, `load-attachment` (local fast-path + offloaded + failure), `new` full-set check; Slice 5 alias & `@testable` cleanup. |
| `MessagesExpectLatestOrderingTests.swift` | 4, 5 | **Update** in Slice 4 with real `(j.message_date, j.message_id)` covering-index DDL (`EXPLAIN QUERY PLAN` zero temp B-tree), `attributedBody` preview decode, retraction filter, and `20`-item cap; absorb `MessagesExpectLatestPreviewTests` in Slice 5. |
| `MessagesHardeningAcceptanceTests.swift`, `MessagesHardeningUnitTests.swift`, `MessagesSharedSQLiteAcceptanceTests.swift` | 1, 2, 4, 5 | **Update**: Slice 1 runtime, `@testable import CobbleMessages`, `.notFound`/`.notReadOnly`/write-attempt SQLite error separation, direct `withReadOnlyDatabase` write-probe test; Slice 2 reads; Slice 4 wrong-file / pending-to-failed / `parkedWindowHint`; Slice 5 `TestCLI.executable()`. |
| `MessagesDocsSkillAcceptanceTests.swift` | 1, 5 | **Update** with doc/CLI changes in Slices 1 & 5 (keeping plain `import CobbleMessages` to verify the public `CobbleMessages` client surface alongside `README.md`, ADRs, `docs/designs/cli-contract.md`, and `skills/texting/SKILL.md`). |
| `MessagesSemanticScanTests.swift` | 1, 5 | **Keep green** + add synthetic `index-scan` parser/route and `SearchHostSources+Messages` `thread --since --before --all` caller checks in Slice 5. |
| **Cross-target:** `Tests/SmithCoreTests/HostDirectExecutionAcceptanceTests.swift` (from Core `ADR 0018`), `UnifiedCommandRouteAcceptanceTests.swift`, `UnifiedHostCutoverAndDocsAcceptanceTests.swift`, `DoctorJSONCompatibilityTests.swift` | 1, 5 | **Update** in Slice 1 (`messages` moved to `allowDirect: false`, streaming route shape, doctor omission / empty-title / relative `owe`-budget assertions preserved after Core schema-test deletion) and keep `secondaryIdleTimeout`, `stop-host`, and `orphanedMessagesPids` green. |
| **Cross-target:** `Tests/SmithIdentityTests/HandleKeysAndContactQueryMatcherTests.swift`, `DomainIdentityMigrationAcceptanceTests.swift` | 1, 5 | **Update** `HandleKeysAndContactQueryMatcherTests` in Slice 5 when `MessagesHandle.swift` is deleted; add warm `ContactResolver` region-aware normalization test in Slice 1. |

---

## Numbered Acceptance Scenarios (For `test-lock`)

Each scenario names its first green slice, exact checkable result, and unique scoped `@Test` anchor(s) so `test-lock` locks independently slice by slice.

| ID | First Green Slice | Checkable Result | Scoped Locked Test Anchor(s) |
| --- | :---: | --- | --- |
| **S-01** | 1 | `CobbleMessagesDomain.descriptor` sets `allowDirect: false` and 3-arg `inspectDiagnostics`; explicit `--direct` returns `direct_not_allowed` (`exit 4`) on reads, writes, `watch`, and hidden `index-scan` (while SIP-on parser flags still fail pre-host with `exit 2`), config `direct: true` routes via **Permission Host**, `MessagesAsyncBridge` and `runDirect` are deleted, and hosted `watch` handles SIGINT/disconnect cleanly. | `UnifiedMessagesHostAcceptanceTests::s01_hostOnlyDirectPolicyAndHostedWatchShutdown`, `HostDirectExecutionAcceptanceTests::messagesDomainRequiresHost` |
| **S-02** | 1 | `MessagesHostCoordinator` runs secondary-only (`--primary-instance`, `messages.primaryInstance`, `COBBLE_MESSAGES_PRIMARY_INSTANCE` deleted), defaults `messages.secondaryIdleTimeout` to `"2h"` (honoring overrides & `"never"`), migrates both `secondaryMessages` and `secondaryProcesses` (plus legacy direct journals), requires a verified held exclusive `flock` inode + `startTime` + bundle ID + `activationPolicy != .regular` before every `SIGTERM` and `SIGKILL` on both live-owner and recovery paths (testing lease transfer between signals and leaving pre-journal unprovable processes untouched), excludes foreign-leased PIDs from `orphanedMessagesPids`, keeps `onForceCleanup` bounded & synchronous, and preserves live `watch` across idle disposal. | `LiveSecondaryMessagesRuntimeTests::s02_secondaryLifecycleHeldLeaseAndLegacyMigration`, `MessagesDoctorDiagnosticTests::s02_orphanedPidsExcludeForeignLeases`, `MessagesConfigCompatibilityTests::s02_secondaryIdleTimeoutAndRetiredKeys` |
| **S-03** | 1 | `SQLiteChatStore.attemptWriteProbeForTesting()` and `SQLiteChatStore.normalizedHandle(_:)` are deleted; unified `SQLiteChatStore.mapDatabaseError` separates `.permissionDenied` (FDA `exit 4`), `.notFound`/`.unavailable` (`messages_database_unavailable`, `exit 5`, no FDA), `.notReadOnly` (`messages_database_read_only_violation`, `exit 5`), and write attempts (`messages_database_read_only_violation`, `exit 5`, no probe table created); Handle normalization uses warm `ContactResolver` (`PhoneNumberKit 5.0.15`) / `HandleKeys`. | `MessagesSharedSQLiteAcceptanceTests::s03_fourClassSQLiteErrorSeparationAndNoWriteProbe`, `DomainIdentityMigrationAcceptanceTests::s03_messagesUsesWarmRegionAwareContactResolver` |
| **S-04** | 2 | `unread`, `recent`, and `owe` page Beeper `getThreads` lazily (`limit + 1` qualifying **Conversations**), reach undated `recent` tails deterministically by `ROWID` after dated pages exhaust, merge `historyChanges` IDs independently on `recent --since`, drain full millisecond timestamp ties, enrich tie-recovered **Conversations** once, and emit `owe` `nextCursor` only when another genuinely owed **Conversation** exists (excluding inline load errors from owed counts and handling partial vs. full `message_summary_info` retraction). | `MessagesCoreReadsAcceptanceTests::s04_lazyConversationPagingAndUndatedRecentTail`, `MessagesCatchUpTests::s04_recentSinceHistoryChangesMergeAndTieDrain`, `MessagesOweLastSpeakerTests::s04_oweLookaheadRetractionAndErrorIsolation` |
| **S-05** | 2 | `--skip-reaction-only`, `reactionOnly`, automated-sender hiding (`--no-automated`, `--include-automated`, `automated`, `automatedHidden`), and the 5-day buffer (`--context-since`, `unread --all`, `windowEmpty`) are removed; default 2-**Turn** previews return all-age **Turns** bounded across normal rows, ties, and recovered edits by `--max-turn-messages` (`default 50`, `1...100`), emitting `truncated: true` + `olderCursor` whenever any requested preview **Message** is omitted (including `--max-turn-messages 1` with two singleton **Turns**, and `nextCursor` on `thread`); empty mapped history pages run tie recovery on the raw frontier before advancing strictly; untitled group `label` emits deterministic first-3 non-self members plus `", +N"`. | `MessagesCoreReadsAcceptanceTests::s05_boundedTurnPreviewEmptyPageTieAndGroupLabel`, `CLIContractMessagesAcceptanceTests::s05_retiredReadFlagsAndRelativeOweBudget` |
| **S-06** | 2 | `MessagesExtendedReadStore`, non-`fastSearch` fallback, `hydrateCandidates`/`indexedSearchRows`/`MessageMetadataQuery`, unscoped-search `hydrateMissingReactions`, and SQLite `.png` fallback are deleted; all searches run via Beeper `searchMessages` (preserving empty `hasMore` continuations, `--from target` multi-sender group isolation, and `limit + 1` lookahead across `attachConversations`, emitting `reactionsOmitted: true` on global `search` vs. reactions on scoped `search`); `.png` `asset://$accountID/<hex>` URLs hex-decode to verified readable local paths in Swift without SQLite. | `MessagesExtendedReadsAcceptanceTests::s06_nativeSearchContinuationFromTargetAndGlobalOmission`, `MessagesReadsContractAcceptanceTests::s06_hexDecodedPngAttachmentPathsWithoutSQLite` |
| **S-07** | 2 | Single-target `thread`, `search --in`, and write target resolution narrow candidates via Handle lookup without enumerating `listConversations()`, scope `titledConversations()` to `style = 43` (including titled groups and excluding titled 1:1 `style = 45` **Conversations**), and preserve exit-`10` ambiguity and exit-`4` degraded-Contacts fail-closed guards. | `MessagesTitleTargetTests::s07_narrowedSingleTargetLookupStyle43AndAmbiguity` |
| **S-08** | 2 *(reads)*, 4 *(writes)* | `love`/`haha` aliases and classic-to-emoji `tapbackEmoji` mapping are deleted; classic tapbacks emit/accept exact canonical keys (`heart`, `like`, `dislike`, `laugh`, `emphasize`, `question`), custom emoji **Reactions** stay literal (`😂`, `❤️`) without colliding on the same bubble, `"sticker": "🖼️"` display is preserved (`isEmoji == false`) while sticker writes and Fitzpatrick skin-tone modifiers reject pre-UI (`exit 2`); `--view full` projects non-empty `links` (`url`, `title`) and HTTP(S) `buttons` (`label`, `url`) across `thread` and `search` (including `withRealRowId` scoped search and button-only RCS cards) while `--view summary` omits them. | `MessagesCoreReadsUnitTests::s08_reactionKeysStickerDisplayAndFullViewRichCards`, `MessagesInputAliasTests::s08_reactionWriteValidationAndSkinToneRefusal` |
| **S-09** | 3 | `--after-rowid`, `SQLiteChatStore+Watch.swift`, `highWaterRowId`, `replayed`, and `MessagesWatchOptions.full` are deleted (live row IDs use bare-GUID `SQLiteChatStore.messageRowIds(guids:)` on ordinary and multipart frames); `watch` keeps all 9 `Encodable` `WatchEventType` cases (`--events ready,warning` accepted; `ready` emitted first), resolves multi-match `--chat` (including `style = 43` group titles) before subscribing, suppresses `.read`-only `.updateMessages` patches, renders via `MessagesReadRendering(..., view: .full, includeSender: true)` (including full `links`/`buttons` and `"sticker": "🖼️"`), batch-correlates typed reaction removals (emitting `unkeyed_reaction_removal` warning on unparseable unpaired IDs), checks `generation` across suspended `participants(...)` `await` before emitting, and delivers one terminal `warning` (`code: "watch_buffer_overflow"`, `exit 5`) on domain inbox overflow while isolating fast sibling subscribers and blocked host sockets. | `MessagesWatchAcceptanceTests::s09_liveOnlyWatchFiltersRenderingAndOverflowWire`, `MessagesWatchUnitTests::s09_watchReadPatchTypedRemovalAndAsyncDebounce`, `HostedMessagesWatchTests::s09_watchMultiSubscriberOverflowAndTransportDisconnect` |
| **S-10** | 4 | `MessagesWriteService` absorbs `MessagesAdvancedWriteService`, drops `writeReadEngine` and `EngineReplyOutcome.swift`, deletes `--dry-run`/`--no-dry-run`/`dry_run` completely, keeps `WriteReceiptItem.init` label order compatible, preserves CLI-side SIP-on refusals (`new --title`/`--name` ahead of `--direct`), validates passive Accessibility via `MacPermissions.getAuthStatus(.accessibility)` before controller creation (no OS prompt, no per-write SQLite open), rejects whitespace-only `send --text` and unreadable/non-regular `--file`, and translates `parkedWindowHint` inside the Beeper adapter. | `MessagesWriteHostAcceptanceTests::s10_singleWriteServiceNoDryRunAndSipPrecedence`, `MessagesHardeningUnitTests::s10_passiveAXGuardInputValidationAndParkedHint` |
| **S-11** | 4 | `send` and `reply` share `sendMessage(..., quotedMessageId:)` with full in-memory post-send verification (sender `== true`, canonical **Conversation**, text or unambiguous file evidence returning `uncertain` on competing same-name/same-stem ambiguity, exact resolved **Thread Root** `threadRootId` with requested child preserved in `targetMessageId`, settled status including pending-to-failed rejection); targeted writes verify positive `chat_message_join` membership + exact part ID; **every** `react`/`unreact` proves pre-dispatch `maxRowId` + latest final `chat.db` self row for `(part, key, direction)` (rejecting `add → remove → unrelated add` false positives and ignoring unrelated `EventWatcher` error reports); `undo-send` refuses failed (`isErrored`), pending, or indeterminate rows pre-dispatch without a duplicate `getMessage` and verifies exact part retraction. | `MessagesWriteHostUnitTests::s11_sendReplyIdentityAndCompetingFileUncertainty`, `MessagesAdvancedWritesUnitTests::s11_prePostReactionProofAndFailClosedUndoSend`, `MessagesEngineContractTests::s11_membershipPartVerificationAndScopedDiagnostics` |
| **S-12** | 4 | `SQLiteChatStore+Writes.newestIncomingMessages` seeks and orders by exact `(j.message_date, j.message_id)` (`EXPLAIN QUERY PLAN` confirms covering index with zero temp B-tree) and merges two unit-specific covering-index seeks on mixed-unit stores (`ns ↔ s` in both directions and coincident times), decodes `attributedBody` previews when `m.text IS NULL`, excludes fully retracted/scheduled/detonated rows, and caps `newMessages` at `20` deduplicated items (overflow count in `hint`); `new` preflights existing unique 1:1 DMs through verified `send` (`created: false`) and verifies exact full participant sets + sent **Message** **post-create** for new groups (returning `uncertain` if unprovable). | `MessagesExpectLatestOrderingTests::s12_coveringIndexMixedUnitsAttributedBodyAndCap`, `MessagesWriteHostUnitTests::s12_newConversationExistingDmPreflightAndPostCreateGroupProof` |
| **S-13** | 4 | `mark-read` calls `sendReadReceipt` directly (deleting rungs 2–3 and `openConversation`); `mark-unread` uses 3-state `ConversationReadObservation` (skips `.unread`, toggles `.read`, fails closed pre-UI with `exit 4` on `.noIncomingRows` outgoing-only **Conversations**); `timedTarget` is deleted so `batch()` executes sequentially on the **Write Lane** (holding lane until active UI work cannot re-dispatch), tracking per-item dispatch phase (`preDispatch` guard / `permission_host_busy` → `exit 4` `retrySafe: true`; post-dispatch failure/cancellation including item 1 → `uncertain` `retrySafe: false`, stop further dispatch, preserve earlier completed/skipped receipts, remaining `not_sent` `retrySafe: true`, `exit 5`; dropped transport → unknown/uncertain `exit 5`). | `MessagesAdvancedWritesAcceptanceTests::s13_markReadDirectAndThreeStateMarkUnread`, `MessagesAdvancedWritesUnitTests::s13_sequentialBatchPhaseTrackingAndLaneHold` |
| **S-14** | 4 | `cobble messages load-attachment <target> --message <id>` runs on the **Write Lane**, verifies positive `chat_message_join` membership, rejects conflicting multi-**Conversation** SDK joins pre-UI (`exit 4`, `ambiguous_message_membership`), rejects missing parts (`exit 3`), no attachments (`exit 2`), and virtual-only plugin assets (`exit 2`, `no_downloadable_attachments`), returns immediately with `downloaded: false` and zero UI calls when every expected `attachmentID` is already a readable regular file on disk (rejecting directories; working even while locked/AX-denied; matching full `MessageAttachmentItem` JSON including `voiceNote: true`), otherwise runs `PlatformAPI.loadAttachment(messageID:)`, verifies every expected `attachmentID` reaches terminal transfer state and readable regular bytes (rejecting empty/substituted sets and isolating sibling failures), and omits `downloaded` on `uncertain`/disconnected receipts. | `MessagesAdvancedWritesAcceptanceTests::s14_loadAttachmentFastPathDownloadAndVoiceNoteParity`, `MessagesAdvancedWritesUnitTests::s14_loadAttachmentMultiChatVirtualAndSetIdentity`, `HostedMessagesTransportTests::s14_loadAttachmentDisconnectOmitsDownloaded` |
| **S-15** | 5 | `CobbleMessages` exposes only the compile-checked `Sources/cobble/` `public` surface (`Encodable`-only output DTOs, `MessageItem.at`, no `decodeError`, no `MessagesHandle.swift`/`MessagesTimeParser`/`ThreadRead`) verified by an ordinary non-`@testable` `import CobbleMessages` test, hidden `index-scan` parser/route + `SearchHostSources+Messages` `thread --since --before --all` pagination stay green, ADRs `0002`/`0004`/`0005`/`0012`, `docs/designs/cli-contract.md`, `README.md`, `CODING_STANDARDS.md`, `skills/texting/SKILL.md`, and `architecture-pruning-charter.md` match the contract, and zero personal data or private tracker IDs appear in tracked files or untracked redesign drafts. | `MessagesDocsSkillAcceptanceTests::s15_ordinaryImportPublicSurfaceDocsAndHygiene`, `MessagesSemanticScanTests::s15_parkedIndexScanRouteAndHydrationCaller`, `HandleKeysAndContactQueryMatcherTests::s15_directHandleKeysWithoutMessagesHandle` |

---

## Verification Plan

1. **Automated build, test, lint, and full CI-parity gate (mandatory before merge):**
   ```bash
   swift build && swift build -c release && swift test && swiftlint lint --strict
   swift build --build-tests --disable-index-store --force-resolved-versions
   swift test --skip-build --disable-xctest --disable-index-store
   swift test --traits TTS --disable-index-store --force-resolved-versions
   ```
   - Also run `.github/workflows/ci.yml`'s exported-symbol boundary check (`nm -gU` against built binaries), verify `git diff <base>...HEAD -- Package.resolved` is empty, confirm `BinaryFrameworkLinkageTests` / `TargetGraphBoundaryTests` pass, and verify zero personal names, real phone numbers, real handles, local home paths, exact owner-store statistics, or private tracker IDs appear in any tracked file or redesign draft (`CODING_STANDARDS.md`).
2. **Signed `Cobblesmith.app` live verification on macOS 27.2.1 (self-only **Conversation** strictly — Charter Rule 10):**
   - Record and back up the full prior install state before installing: `~/.local/opt/cobble/current` (including `cobble`, `cobble-ml` if present, bundles, and launchers), any external launcher/resource symlinks touched by `scripts/install-macos.sh` (including whether the prior install was ML-free), `~/Applications/Cobblesmith.app`, and any active **Model Listener** state; install with `scripts/install-macos.sh --no-link-skills --with-tts --sign-identity "<local-cert>"` (omitting `--no-ml`).
   - **Read-only checks on live `chat.db`:** run a **paired before/after search comparison** on the exact same **Conversation**, query, and filters (covering rare, common, and absent body hits with separate cold/warm timings and noting the explicit RCS-title-only exception), verify warm `recent --limit 1` and `thread "<Contact>" --lines 1` complete in `<100 ms`, confirm `EXPLAIN QUERY PLAN` for `--expect-latest` uses `chat_message_join_idx_message_date_id_chat_id` with zero temp B-tree, verify `.png` attachments emit valid local disk paths with zero SQLite lookup, and confirm `--view full` surfaces real `links`/`buttons` on a rich-link **Message**.
   - **Self-only **Conversation** write & watch checks (strictly to owner's own Handle):** run `send`, `reply`, `react <self> --message <id> --reaction laugh` and `react <self> --message <id> --reaction 😂` (confirming distinct `"laugh"` and `"😂"` keys and zero false **Uncertain Write** on retry), `edit`, `undo-send`, `mark-read`, `watch` (confirming zero `.read`-only `message.updated` duplicates), `load-attachment <self> --message <id>` on both an already-local attachment (`downloaded: false`, zero UI) and — if an eligible offloaded self-only attachment exists — a genuinely offloaded attachment (verifying the exact same `attachmentID`s become readable regular files on disk + observing before/after read state; record the gate as pending if no offloaded self-only fixture exists), `--direct` returning `direct_not_allowed` (`exit 4`), and `cobble stop-host` leaving `orphanedMessagesPids: []` in `cobble doctor --view full`.
   - Capture any visual `Messages.app` verification via `cobble screen capture --window <window-id> --output <out.png>` and inspect the exported image directly.
   - Restore the exact backed-up installation tree, external symlinks, app bundle, and listener state cleanly if testing pre-merge.

---

*Drafted with EGM*
