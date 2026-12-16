# Cobblesmith Messages Pilot: CLI Cleanup and Shipped Skill Playbook

> **Superseded in part (2026-12-16).** The Messages CLI cutover replaced this pilot's verbs with 11: `list`, `get`, `search`, `watch`, `send`, `new`, `react`, `edit`, `unsend`, `update` and `load-attachment`. Read `unread`, `recent`, `owe` and `who` below as `list --unread`, `list`, `list --owe` and `list --with`; `thread --turns` as `get --limit`; `reply` as `send --reply-to`; `unreact` as `react --remove`; `undo-send` as `unsend`; `mark-read`, `mark-unread`, `mute` and `unmute` as `update --read` or `--muted`. `notify-anyway`, the `--mark-read`/`--no-mark-read` pair and the SIP-on refusal stubs are gone. The skill lives in `skills/messages/`. Current behaviour is recorded in [ADR 0012](../adr/0012-slim-single-json-output-contract.md)'s changelog and the [messages Shipped Skill](../../skills/messages/SKILL.md); the scenarios below stay as the pilot's record.

* **Author:** justanothernon-dev
* **Status:** Proposed
* **Date:** 2026-12-11

---

## Overview

This design covers an end-to-end pilot for the Messages domain (`cobble messages` and its **Shipped Skill**). It pairs a targeted simplification of the `cobble messages` command surface with a ground-up rewrite of `skills/texting/` into `skills/messages/`, built to `agentskills.io` standards for Claude Code, Codex, and Antigravity.

The pilot ships in two pull requests:
- **PR 1 (CLI, contract cleanup, and minimal skill truthfulness patch):** Removes dead and redundant flags on `cobble messages`, hides `--direct` globally from `--help`, unifies the **Message** output shape, replaces four overlapping sizing flags on `thread` with `--turns`, improves `owe` triage, amends `GLOSSARY.md` and `docs/adr/0012-slim-single-json-output-contract.md`, and makes the minimal flag-truthfulness edits to `skills/texting/SKILL.md` and `MessagesDocsSkillAcceptanceTests.swift` so PR 1 builds green and never installs broken flag recipes before PR 2 merges.
- **PR 2 (Shipped Skill playbook and drift guards):** Renames `skills/texting/` to `skills/messages/`, rewrites `SKILL.md` as a workflow-first playbook with runnable `bash` recipes and two conditional `references/` files, cleans up stale `texting` symlinks in `scripts/install-macos.sh`, updates the 6 affected skill test files, and adds a Swift parser drift test that validates every recipe command against `Cobble.parseAsRoot(Array(tokens.dropFirst()))`.

Once this pilot lands and holds up in daily use, the same CLI-plus-skill review pattern repeats across domains 2–12.

## The Problem

Reviewing `cobble messages` alongside [skills/texting/SKILL.md](../../skills/texting/SKILL.md) exposed two linked problems that compound each other for coding agents:

1. **The CLI surface carries dead flags, noisy switches, and friction on common reads:**
   - All 20 `cobble messages` subcommands advertise `--direct / --no-direct` in `--help` even though `messages` always refuses `--direct` with exit `4` (`direct_not_allowed`). Agents never need `--direct` in `--help` on any domain; it is a dev and `swift test` escape hatch.
   - Eight write verbs (`unreact`, `edit`, `undo-send`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`) advertise `--mark-read / --no-mark-read` in `--help` even though the write service ignores that flag on all eight.
   - Six read verbs carry `--view summary|full`, even though attachment `path` already sits in `summary`, empty `links` and `buttons` already cost zero bytes, and `thread` already returns complete data. On `messages`, `--view` adds flag and doc overhead without earning its keep.
   - `thread` exposes four competing sizing knobs (`--lines`, a hidden `--limit` alias, `--max-turn-messages`, and `--all`), while `unread`, `recent`, and `owe` expose `--max-turn-messages` to tune a 50-**Message** default cap whose real job is guarding against rare one-way burst **Turns** (such as 300 bank alerts with no reply).
   - `unread`, `recent`, and `owe` preview only **2 Turns**, which cuts off the prompt **Message** in group **Conversations**; titled groups omit member names on inbox lists; `label` clashes with `buttons[].label` and `GLOSSARY.md`; and `owe` defaults to `10` **Conversations** where one-way short codes and Apple Business **Handles** consume human triage slots.
   - `--help` text still uses `Conversation GUID` and `tapback` instead of the `GLOSSARY.md` terms **Conversation ID** and **Reaction**.

2. **The Shipped Skill is written as a prose wire-protocol manual instead of a runnable agent playbook:**
   - [skills/texting/SKILL.md](../../skills/texting/SKILL.md) is 109 lines (13.7 KB) with **zero runnable `bash` examples** and single paragraphs up to 901 characters.
   - It opens with line-1 JSON framing instead of the passive-read vs. mutating-write safety boundary, burying **Confirm before sending** and **Uncertain Write** inspection at lines 76–78.
   - It loads rare branch procedures (`watch` gap recovery, `cobble stop-host --force`, `~/.config/cobble/config.json`) on every routine read instead of using `references/` files.
   - Its directory name (`skills/texting/`) does not match `cobble messages` or the `agentskills.io` `name == dirname` rule once renamed to `messages`.
   - Existing skill tests check only for substrings (`content.contains`), so runnable examples in Markdown can drift out of sync with the Swift CLI without failing CI.

## Goals

* Remove dead and redundant flags cleanly with zero backward-compatibility aliases: hide `--direct` globally from `--help` (keeping it parseable for tests/dev and exit `4` on host-only domains), remove dead `--mark-read` from the 8 no-op write verbs, drop `--view` on `cobble messages` under an amended per-domain ADR 0012 Decision 4, and replace `--lines`, hidden `--limit`, `--max-turn-messages`, and `--all` with `--turns <n>`, making the existing 50-**Message** page cap fixed and paging `--since`/`--before` windows.
* Emit one consistent **Message** shape across every Messages read (`links` and `buttons` whenever present; unified attachment shape without `mime`) and emit `memberPreview` (up to 8 other members + `, +N`) on every group **Conversation**, titled or untitled, alongside `participants` on `thread`, `who`, and `watch` `conversation.updated`.
* Make `owe` practical for human reply triage by raising its default limit from `10` to `15`, skipping deterministic automated senders on 1:1 **Conversations** before loading history or counting toward the limit, and reporting the per-page skipped count in line-1 `warnings` (amending ADR 0012 Decision 5).
* Align all Messages `--help` text and `GLOSSARY.md` definitions (**Conversation ID**, **Reaction**, **Member Preview** / `memberPreview`, **Owed Conversation**, **Automated Sender**).
* Replace `skills/texting/` with a portable `agentskills.io`-compliant `skills/messages/` playbook (~95–130 lines, `<= 1,500` words) featuring a top safety gate, runnable `bash` recipes for 80% workflows, and two conditional one-hop `references/` files (`watch-and-recovery.md`, `host-and-config.md`).
* Prevent CLI flag drift in CI by parsing every `cobble messages ...` command across fenced `bash` blocks and inline code spans in `skills/messages/` through `Cobble.parseAsRoot(Array(tokens.dropFirst()))`, enforce a retired-token deny list covering flags and removed output keys, and clean up stale `texting` symlinks during `scripts/install-macos.sh` reinstalls.

## Non-Goals

* Removing `--view` from any non-Messages domain that currently exposes it (`calendar`, `contacts`, `maps`, `notes`, `photos`, `reminders`, `calls`, `voicemail`, `memos`, `screen windows`, `transcribe`, `doctor`).
* Changing `--direct` runtime enforcement (host-only domains still exit `4` with `direct_not_allowed`, and opt-in domains still run `--direct` for `swift test` and dev runs).
* Adding backward-compatibility flag aliases or keeping `skills/texting/` beside `skills/messages/`.
* Modifying `.claude-plugin/plugin.json` or rewriting `scripts/install-macos.sh` directory bundling (`cp -R` already copies `references/`).
* Running automated multi-model LLM trigger/task evals as part of this pilot (deferred as an optional follow-up).
* Auditing or editing sibling domain skills or domain-specific flags for domains 2–12 (only the shared `CobbleOptions.direct` `help: .hidden` change affects root `--help` across domains; sibling skills mentioning `--direct` stay functionally valid until their own review updates them).

## Open Questions

None. All six architectural and delivery decisions from brainstorming and all Round 1 review findings are resolved in the sections below.

## Critical User Journeys (CUJs)

### CUJ 1: Inbox Triage Without Automated Noise (`owe`)

* **Given**: The user's Messages database contains 20 **Conversations** where someone else sent the newest **Message**, including 6 one-way 1:1 short-code or Apple Business **Handles** and 14 human **Conversations** (both 1:1 and titled groups).
* **When**: An agent runs `cobble messages owe`.
* **Then**: `cobble` skips the 6 deterministic 1:1 automated senders on the snapshot before loading their history or counting toward the page limit, returns all 14 human **Conversations** (up to `15` per page) with 3-**Turn** previews and `memberPreview` (up to 8 other members) on every group, and emits `"Skipped 6 automated 1:1 Conversations."` in line-1 `warnings` without affecting `unread` or `recent`.

### CUJ 2: Deep Conversation Read and Time-Window Catch-Up (`thread --turns` / `--since`)

* **Given**: A group **Conversation** has 20 normal **Turns** (2–4 **Messages** each) over the last 24 hours, plus a separate test **Conversation** whose newest one-way **Turn** contains 80 **Messages**.
* **When**: An agent runs `cobble messages thread '<id>'` (default), `cobble messages thread '<id>' --turns 5`, `cobble messages thread '<id>' --since 2026-12-11T00:00:00Z` (for `watch` gap catch-up), or `cobble messages thread '<burst-id>' --turns 5`.
* **Then**: On the normal group, default returns the last 3 **Turns**, `--turns 5` returns the last 5 **Turns**, and `--since` (without `--turns`) returns all **Turns** in the window paged in 50-**Message** pages via `nextCursor` (with bounded backward hydration). On the 80-**Message** burst **Turn**, the shared 50-**Message** per-page budget caps the response to the newest 50 **Messages** of that clipped **Turn** and emits `truncated: true` + `olderCursor` (the same token as `nextCursor`) so the caller fetches earlier **Messages** and **Turns** with `--cursor <olderCursor>`. Every response includes `participants`, `memberPreview`, and non-empty `links`/`buttons` with no `mime` field.

### CUJ 3: First-Try Safe Write from `skills/messages/SKILL.md`

* **Given**: A fresh agent in Claude Code, Codex, or Antigravity is asked to reply to a friend's latest **Message**.
* **When**: The agent loads `skills/messages/SKILL.md`.
* **Then**: Within the first screen, the agent sees the passive-read vs. write-confirmation gate, copies a runnable `bash` recipe (`who`/`unread` -> `thread` -> `send`/`reply` with shell-quoted **Conversation ID** and `--expect-latest`), verifies the **Write Receipt**, and never needs to load `references/` or guess removed/hidden flags (`--view`, `--lines`, `--direct`).

### CUJ 4: Clean Upgrade and Drift-Free CI

* **Given**: A Mac already has `~/.agents/skills/texting` and `~/.claude/skills/texting` symlinks from an earlier install, and a future PR renames or removes a `cobble messages` flag.
* **When**: The user runs `scripts/install-macos.sh` and CI runs `swift test`.
* **Then**: The installer bundles `skills/messages/` (including `references/`), links `messages`, and removes the dangling `texting` symlinks. In CI, the Swift parser drift test extracts every `cobble messages ...` command from fenced `bash` blocks and inline code spans across `skills/messages/` and fails the build if any recipe uses a removed, hidden, or invalid flag.

## Technical Plan (Architecture)

The pilot separates binary/contract changes (**PR 1**) from Shipped Skill packaging and verification (**PR 2**) so reviewers can validate CLI behavior before judging the rewritten playbook, while PR 1 keeps the existing `skills/texting/SKILL.md` truthful so no installed binary ever ships broken recipes.

```text
  PR 1: Swift CLI, Read Engine, Output Contract, ADRs & Minimal Skill Patch
  ─────────────────────────────────────────────────────────────────────────
  CommandRoute.swift ──────► CobbleOptions.direct (help: .hidden globally)
  Messages*Commands ───────► Drop --view, --lines, --limit, --max-turn-messages, --all,
                             and dead --mark-read on 8 verbs; add --turns <n> on thread
  MessagesReadEngine/Fast ─► MessageHistoryRequest.maxMessages = 50; lookahead stops at
                             maxMessages even when minTurnCount == nil (--since windows)
  MessagesReadService ─────► defaultTurnCount = 3, fixed 50-Message page cap,
                             pre-load 1:1 owe automated skip (counted only < limit)
  MessagesReadModels ──────► One Message shape (links/buttons kept, mime dropped),
                             memberPreview (up to 8 members + ", +N") on every group
  ADR 0012 + GLOSSARY ─────► Amend Decisions 4 & 5 directly + add Glossary terms
  skills/texting/SKILL.md ─► Minimal truthfulness patch for removed flags + skill test

           │ (PR 1 merges green and installs cleanly)
           ▼

  PR 2: Shipped Skill Playbook, Installer Cleanup & CI Drift Guard
  ────────────────────────────────────────────────────────────────
  skills/messages/
    ├── SKILL.md                        (~95–130 lines, <= 1,500 words, runnable bash)
    └── references/
        ├── watch-and-recovery.md       (live watch catch-up & overflow recovery)
        └── host-and-config.md          (Permission Host lifecycle, config.json, SIP-on)
  scripts/install-macos.sh ──► for retired in mail texting; (removes stale symlinks)
  Tests/ ────────────────────► 6 directory-aware skill tests + Cobble.parseAsRoot
                               drift test over fenced bash + inline code spans
```

### 1. Global Hidden `--direct` (`Sources/cobble/CommandRoute.swift`)
- Change `@Flag(inversion: .prefixedNo, help: ...)` on `CobbleOptions.direct` to `help: .hidden`.
- Runtime routing in `CommandRoutingPolicy` and `DirectExecutionPolicy` stays untouched:
  - Explicit `--direct` on the 5 host-only domains (`messages`, `notes`, `calls`, `voicemail`, `screen`) still exits `4` (`direct_not_allowed`).
  - Explicit `--direct` on the 6 opt-in domains (`calendar`, `contacts`, `reminders`, `photos`, `memos`, `maps`) still runs in-process for `swift test` and developer sessions (so existing sibling skills mentioning `--direct` do not break before domains 2–12 are reviewed).
- Update the three `--help` test assertions that previously required `--direct` in help output (`CoreFoundationAcceptanceTests.swift:191`, `MessagesReadsContractAcceptanceTests.swift:144`, `MessagesWatchAcceptanceTests.swift:104`).

### 2. Cleaned `cobble messages` Flag Surface (`Sources/cobble/Messages*.swift`)
- **Read verbs (`MessagesCommand.swift`, `MessagesHistoryCommands.swift`):**
  - Remove `@OptionGroup var viewOptions: CobbleViewOptions` and `defaultView` from `MessagesUnread`, `MessagesRecent`, `MessagesOwe`, `MessagesThread`, `Search`, and `Who`.
  - Remove `--max-turn-messages` from `MessagesWindowOptions` (`unread`, `recent`, `owe`) and `MessagesThread`.
  - On `MessagesThread`, remove `--lines`, hidden `--limit`, and `--all`, and add `@Option(help: "Number of recent Turns to return (default: 3).") var turns: Int?` (validated `>= 1`).
  - Update `MessagesOwe` abstract from `"10 by default"` to `"15 by default"`.
- **Write verbs (`MessagesAdvancedWriteCommands.swift`, `MessagesWriteCommands.swift`):**
  - Remove `@OptionGroup var flags: MessagesWriteFlags` (`--mark-read/--no-mark-read`) from the 8 verbs whose write service ignores `markRead`: `Unreact`, `Edit`, `UndoSend`, `MarkRead`, `MarkUnread`, `Mute`, `Unmute`, and `NotifyAnyway`. Pass `markRead: nil` in their `.messagesWrite(...)` route.
  - Keep `MessagesWriteFlags` only on the 4 verbs that actually run unread cleanup: `Send`, `New`, `Reply`, and `React`.
  - Replace `Conversation GUID` with `Conversation ID` in `ConversationArgument` (`MessagesAdvancedWriteCommands.swift:21`) and `Watch` (`MessagesWatchCommand.swift:21`), and replace `tapback` with `Reaction` in `ReactionArguments` (`MessagesAdvancedWriteCommands.swift:66`).

### 3. Unified Read Output Shape & `memberPreview` (`Sources/CobbleMessages/Reads/`)
- **One Message shape across all 7 reads (`MessagesReadModels.swift`, `MessagesReadRendering.swift`):**
  - Remove `OutputView` parameters from `MessagesReadOptions`, `MessagesThreadOptions`, `MessagesSearchOptions`, `MessagesReadService.who`, and `MessagesReadRendering`.
  - Always include `links` and `buttons` on `MessageItem` whenever non-empty (already omitted as `nil` when empty, costing zero bytes on normal **Messages**).
  - Delete `mime` from `MessageAttachmentItem` and delete `MessageAttachmentItem.summarized()`. Every attachment uses one shape: `{ id, type, fileName, path?, fileSize?, voiceNote?, loading? }`.
  - Include `participants` on `thread`, `who`, and `watch` `conversation.updated` frames only; omit `participants` on `unread`, `recent`, `owe`, and `search`.
- **`memberPreview` replaces `label` (`MessagesReadModels.swift`, `MessagesReadRendering.swift`):**
  - Rename `ConversationReadItem.label` and `WhoConversationItem.label` to `memberPreview`.
  - Emit `memberPreview` for every group **Conversation** (`type == "group"`), whether or not `title` is present.
  - Format: first **8** deduplicated non-self members (display name when resolved, **Handle** fallback) in participant order; append `, +N` when more than 8 non-self members exist.
  - Keep `title` strictly for the real Apple Messages group title (never fabricated), because exact `title` is a valid command target whereas `memberPreview` is display-only.

### 4. `--turns` Sizing, Fixed 50-Message Page Cap, and Paged Time Windows (`MessagesReadEngine.swift`, `MessagesReadService.swift`, `LiveBeeperMessagesEngine+FastReads.swift`)
- Define two fixed constants on `MessagesReadService`:
  - `static let defaultTurnCount = 3` (raised from `2`)
  - `static let defaultPageMessageCap = 50` (making the existing `50`-**Message** default fixed — removing the CLI knob while keeping one shared per-page **Message** budget so long one-way **Turns** such as bank/2FA threads cannot flood context or approach the 32 MiB **Permission Host** socket cap)
- **Precedence table for `cobble messages thread <target>`:**

| Flags passed | Turns selected | Shared per-page Message cap | Pagination & truncation |
| --- | --- | --- | --- |
| *(none)* | Latest `3` **Turns** | `50` **Messages** (shared across returned **Turns**) | Sets `nextCursor` (same token as `olderCursor`) whenever older **Messages** exist; sets `truncated: true` + `olderCursor` when the 50-**Message** cap clips a **Turn** |
| `--turns <n>` | Latest `n` **Turns** (`n >= 1`) | `50` **Messages** (shared across returned **Turns**) | Same — if the newest **Turn** alone exceeds 50 **Messages**, returns that 1 clipped **Turn** + `olderCursor` so the caller steps back with `--cursor` |
| `--since` and/or `--before` *(no `--turns`)* | **All Turns** inside the time window | `50` **Messages** per page | Returns newest 50 **Messages** in window + `nextCursor`; caller follows `nextCursor` to cover full `watch` catch-up window without `--all` |
| `--turns <n>` + `--since`/`--before` | Latest `n` **Turns** inside the window | `50` **Messages** (shared across returned **Turns**) | Composes both bounds cleanly with zero conflict errors |

- `unread`, `recent`, and `owe` use `defaultTurnCount = 3` and `defaultPageMessageCap = 50` per **Conversation** preview (emitting `truncated: true` and `olderCursor` when a preview is clipped).
- **Engine lookahead contract (`Sources/CobbleMessages/Reads/MessagesReadEngine.swift` & `LiveBeeperMessagesEngine+FastReads.swift`):**
  - Standardize `MessageHistoryRequest` in `MessagesReadEngine.swift` on `minTurnCount: Int?` and `maxMessages: Int` (default `50`), dropping `minLineCount` and `maxTurnMessages`.
  - Update `hasHistoryLookahead` (`LiveBeeperMessagesEngine+FastReads.swift:218`), `previewCutoff` (`:178`), and `recoverHistoryChanges` (`:144`) so backward page loading and change recovery stop once `request.maxMessages` displayable in-window **Messages** have been collected **even when `minTurnCount == nil`** (windowed `thread --since` without `--turns`). Without this guard update, windowed `--since` would read the entire time range and run `hydrateAllParts` on every row before trimming to 50.

### 5. `owe` Pre-Load Automated-Sender Skip (`MessagesReadService+Conversations.swift`)
- Raise `ConversationRead.owe.defaultLimit` from `10` to `15` (matching `unread` and `recent`).
- Add a pure deterministic helper `MessagesAutomatedHandle.isAutomated(_ rawHandle: String) -> Bool`:
  1. Lowercased handle starts with `urn:biz:` (Apple Business Chat).
  2. Stripping optional leading `+`, spaces, and hyphens leaves ASCII digits only with length `3...6` (SMS short codes such as `22395`, `729725`).
  3. Contains at least one ASCII letter and **no `@`** (alphanumeric one-way SMS sender IDs such as `UBER`, `FEDEX`, `Chase`, while never matching email addresses).
- **Exact pipeline order and cursor boundary:**
  - Runs **only** for `kind == .owe` and **only** on 1:1 **Conversations** (`candidate.type != "group"`, inspecting the single non-self participant **Handle** already present on `EngineConversationSnapshot.participants`). Group **Conversations** are never skipped.
  - Runs **before `loadCandidate`**, right after checking `candidate.lastSpeakerIsSelf == true` (skipping non-owed threads first so they are neither loaded nor tallied as skipped). This avoids full message-history loads on automated threads.
  - Increments `skippedAutomatedCount` **only while `selected.count < limit`**. Once `selected.count == limit` (`15`), the post-limit `hasMore` probe still skips automated threads to find whether a 16th human owed **Conversation** exists, but does **not** increment `skippedAutomatedCount` (because `nextCursor` points at `selected.last`, the 15th item, so anything after `selected.last` will be scanned and tallied on page 2 with zero double-counting).
  - When `skippedAutomatedCount > 0`, appends `"Skipped \(skippedAutomatedCount) automated 1:1 \(skippedAutomatedCount == 1 ? "Conversation" : "Conversations")."` to line-1 `warnings`.
  - `unread`, `recent`, `who`, and `index-scan` (`SearchHostSources+Messages.swift`) never call this filter, keeping verification codes visible on `unread`/`recent`, preserving an unfiltered recovery path for any misclassified handle, and leaving **Semantic Index** fail-closed Rule 7 untouched.

### 6. Shipped Skill Playbook, Installer Cleanup & Parser Drift Guard (PR 2)
- **Minimal PR 1 bridge patch:** PR 1 updates only the retired flag references and field names in `skills/texting/SKILL.md` (`--turns`, paged `--since`, `memberPreview`, 3 Turns, `owe` limit 15, no `--view` / `--max-turn-messages` / `--lines` / `--all`) and updates `Tests/CobbleMessagesTests/MessagesDocsSkillAcceptanceTests.swift` so PR 1 is green and installs truthfully before PR 2 merges.
- **Rename & playbook layout in PR 2 (`skills/messages/`):**
  - Move `skills/texting/` -> `skills/messages/` (satisfying `agentskills.io` `name == dirname`).
  - Frontmatter uses strictly portable fields (`name: messages` + front-loaded `description:` including `text`, `iMessage`, `SMS` triggers and `"Not for search, phone, notes, reminders, calendar, or contacts."`; drops `compatibility:` which Claude Code, Codex, and Antigravity ignore).
  - `SKILL.md` (~95–130 lines, `<= 1,500` words) follows the 7-part workflow playbook: (1) 3-line mental model + top write-safety/confirmation boundary + unlocked-Mac precondition; (2) `--help` secondary lookup; (3) workflow-grouped runnable `bash` recipes with `#` comments and shell-quoted **Conversation IDs** (`'iMessage;+;chat123'`); (4) **Write Receipts**, **Uncertain Write** inspection protocol, `--expect-latest`, SIP-on boundary, degraded Contacts, and `# Bad`/`# Good` pitfalls; (5) 6-row exit-code table; (6) conditional one-hop links to `references/watch-and-recovery.md` and `references/host-and-config.md`.
- **Installer stale-symlink cleanup (`scripts/install-macos.sh`):**
  - `cp -R` at line 273 already bundles `skills/messages/references/` into `Cobblesmith.app`.
  - Update line 466 from `for retired in mail; do` to `for retired in mail texting; do` so reinstalls remove dangling `~/.agents/skills/texting` and `~/.claude/skills/texting` symlinks when owned by Cobblesmith.
- **Directory-aware skill tests + `Cobble.parseAsRoot` drift guard (`Tests/`):**
  - Update the **6 test files** referencing `skills/texting` / `name: texting` to point at `skills/messages/`.
  - Split skill-content assertions into **required inline in `SKILL.md`** (all 20 verbs, `Write Receipt`, `Uncertain Write`, `--expect-latest`, `--turns`, `memberPreview`, `unsupported_sip_on`, `contacts_permission_required`) and **allowed across the `skills/messages/` directory** (`watch_buffer_overflow`, `secondaryIdleTimeout`, `autoMarkRead`, `cobble stop-host` pointer).
  - Add `Tests/CobbleSemanticIndexTests/MessagesSkillRecipeParseTests.swift` (using `Cobble.parseAsRoot(Array(tokens.dropFirst()))`, matching `CommandRouteDomainPinningTests.swift:60`) that scans **both** fenced ` ```bash ` blocks and inline code spans starting with `` `cobble messages `` across `skills/messages/SKILL.md` and `skills/messages/references/*.md`, tokenizes shell quotes, strips the leading `cobble`, and asserts `Cobble.parseAsRoot` succeeds. Add `--direct`, `--no-direct`, `--view`, `--max-turn-messages`, `--lines`, `--limit`, `--all`, `tapback`, `Conversation GUID`, `mime`, and standalone `label` (outside `buttons[].label`) to the retired-token deny list. Note that `parseAsRoot` validates command syntax and flags, while JSON output-field drift is guarded by the retired-token deny list and CLI contract tests.

### 7. ADR and Glossary Updates (PR 1 & PR 2)
- `docs/adr/0012-slim-single-json-output-contract.md` (PR 1):
  - **Amend Decision 4 (and title/prose) directly** to replace "unified `--view` on every command" with the **per-domain `--view` rule**: keep `--view summary|full` only on domains where `full` returns genuinely heavy extra fields (bodies, extended contact records, diagnostic entitlements, or extra store fetches yielding material payload reduction), and drop `--view` where one fixed shape covers normal reads (`messages`, `screen capture`). List all non-Messages domains keeping `--view` (`calendar`, `contacts`, `maps`, `notes`, `photos`, `reminders`, `calls`, `voicemail`, `memos`, `screen windows`, `transcribe`, `doctor`).
  - **Amend Decision 5 directly** to document that line-1 `warnings` carries read coverage gaps and informational filter notices (specifically `owe`'s skipped-automated-sender count, while `unread`/`recent`/`who` remain unfiltered).
  - Add the dated changelog entry recording all Messages output and flag changes.
- `GLOSSARY.md` (PR 1): Add **Member Preview** (`memberPreview`), **Owed Conversation**, and **Automated Sender** (exact deterministic patterns), and clarify **Conversation ID** under Messages.
- `docs/adr/0006-install-and-skill-delivery.md`, `AGENTS.md`, `README.md`, and `skills/phone/SKILL.md` (PR 2): Update `skills/texting/` references to `skills/messages/`.

## Alternatives Considered

### Alternative A: Keep `--view summary|full` on `cobble messages`
* **Pros**: Keeps one identical flag name across every `cobble` domain without amending ADR 0012 Decision 4.
* **Cons**: Attachment `path` already moved into `summary` on 2026-12-08, empty `links`/`buttons` cost zero bytes, and `thread` already returns complete data. Retaining `--view` on 6 read verbs adds 6 `--help` option blocks, `OutputView` branching across 5 Swift files, `MessageAttachmentItem.summarized()`, and skill prose for only `participants` and `mime`.
* **Reason for Rejection**: The code, flag, and skill-token cost outweighs keeping a detail toggle when `thread` and `who` can always include `participants` and `unread`/`recent`/`owe`/`search` omit it.

### Alternative B: Retire `--view` across every Cobblesmith domain in ADR 0012
* **Pros**: Eliminates `--view` globally so no domain has a detail toggle.
* **Cons**: Other domains (`notes`, `contacts`, `photos`, `doctor`) carry heavy `full` payloads (note bodies, extended contact records, entitlements, bundled skills) where `summary` avoids extra store fetches and achieves the cross-domain 30–65% default payload reduction recorded in ADR 0012.
* **Reason for Rejection**: Removing `--view` globally would regress context-window size on domains with heavy `full` fields; amending ADR 0012 Decision 4 to a per-domain rule preserves savings where they are material while simplifying domains with one natural shape.

### Alternative C: Split `CobbleOptions` into two visible/hidden structs for `--direct`
* **Pros**: Keeps `--direct` visible in `--help` on the 6 opt-in domains while hiding it on the 5 host-only domains.
* **Cons**: Agents do not pass `--direct` on any domain (it is a developer and `swift test` escape hatch). Splitting `CobbleOptions` touches `CobbleCommand` conformance across all 11 domains while still cluttering `--help` for agents on 6 domains.
* **Reason for Rejection**: Setting `help: .hidden` on `CobbleOptions.direct` is a 1-line change that keeps `--direct` parseable for tests/devs and exit `4` on host-only domains while cleaning `--help` across the entire CLI.

### Alternative D: Silent skip or a new `skippedAutomated` JSON key for `owe`
* **Pros**: Silent skip keeps `warnings` strictly for coverage failures; a typed `skippedAutomated: Int?` key on `MessagesOutcomeExtras` separates filter counts from coverage warnings cleanly in JSON.
* **Cons**: Silent skip gives callers zero runtime visibility when automated **Conversations** are excluded; a new `skippedAutomated` key expands the line-1 JSON contract and ADR 0012 schema for a single verb (`owe`).
* **Reason for Rejection**: Emitting the skipped count in line-1 `warnings` (with ADR 0012 Decision 5 amended explicitly and `recent`/`unread` documented as unfiltered fallbacks) surfaces the skip to agents immediately without adding a single-verb JSON key.

### Alternative E: Keep the JSON key `label` on every group Conversation
* **Pros**: Avoids renaming an existing JSON field on `ConversationReadItem` and `WhoConversationItem`.
* **Cons**: Today `label` appears only on untitled groups (implying absence of a title), `GLOSSARY.md` marks `label` as a word to avoid, **Messages** already have `buttons[].label`, and agents can pass a displayed `label` as a command target (exiting `3`).
* **Reason for Rejection**: Renaming to `memberPreview` removes the Glossary conflict, eliminates ambiguity with `buttons[].label`, and makes it clear that the string is display-only rather than a valid target.

### Alternative F: Keep `--lines`, `--max-turn-messages`, and `--all` on `thread` (or keep hidden `--limit` alias)
* **Pros**: Preserves exact **Message**-count reads (`thread <target> --lines 1` for one **Message**, `--lines 20` for 20) and avoids updating `thread` lookahead and pagination tests.
* **Cons**: Carries four overlapping sizing flags on `thread` (`--lines`, hidden `--limit`, `--max-turn-messages`, `--all`) plus `--max-turn-messages` on `unread`/`recent`/`owe` for a 50-**Message** safety limit that callers rarely override.
* **Reason for Rejection**: Consolidating onto `--turns <n>` (with `thread <id> --turns 1` replacing `--lines 1` for reading the latest exchange, while `unread`/`recent`/`owe` already return `latestMessageId`), making the existing 50-**Message** cap fixed, and paging `--since`/`--before` windows removes four flags and all flag-interaction edge cases.

### Alternative G: Thin under-80-line router `SKILL.md` pushing routine commands into `references/`
* **Pros**: Minimizes upfront tokens loaded on skill activation.
* **Cons**: Forces 1–2 extra file reads (or `--help` calls) on every routine task before an agent can run its first `cobble messages` command, and faster models routinely skip secondary reference files and guess flags.
* **Reason for Rejection**: Keeping 80% runnable `bash` recipes and write-safety rules inline in a `<= 1,500`-word `SKILL.md` playbook eliminates extra round-trips on common tasks while still offloading rare branches (`watch` recovery, host/config) into `references/`.

### Alternative H: Keep backward-compatibility aliases for removed flags or `skills/texting/`
* **Pros**: Prevents any break for older local scripts still passing `--view`, `--lines`, or pointing at `skills/texting/`.
* **Cons**: Retains dead parser branches, duplicate skill tests, and stale symlinks, violating Cobblesmith's anti-overbuilding standards.
* **Reason for Rejection**: Clean cut with ADR updates and automated stale-symlink removal in `scripts/install-macos.sh` keeps the CLI parser and skill directory minimal and unambiguous.

### Alternative I: Ship as 1 combined PR or 3 micro-PRs
* **Pros**: 1 PR merges binary and full playbook rewrite together; 3 PRs isolate flag removals from default changes.
* **Cons**: 1 PR combines Swift read-engine pagination changes with a full skill rewrite and 6 test-file migrations in one diff; 3 PRs add review overhead across tightly coupled CLI edits.
* **Reason for Rejection**: A **2-PR split** (PR 1: Swift CLI, ADRs, Glossary, plus minimal truthfulness edits to `skills/texting/SKILL.md`; PR 2: `skills/messages/` rename, playbook, `references/`, installer stale-link cleanup, and parser drift test) keeps each diff focused without ever installing a broken skill between merges.

---

## Non-Functional Requirements

* **Security & Privacy (Public Repository):** Cobblesmith is public. All new skill recipes, fixtures, and parser-drift test commands must use invented phone numbers (`+15550101`), placeholder names (`Alex Rivera`), and generic **Conversation IDs** (`iMessage;+;chat123`). Zero personal handles, emails, or real message snippets may enter git.
* **Host Frame Cap & Context Budget:** Keeping the existing `50`-**Message** per-page cap fixed and enforcing it inside `hasHistoryLookahead` on windowed `--since` reads keeps every **Permission Host** JSON reply well below the `32 MiB` socket frame cap (`PermissionHostSocket.maxFrameBytes`) and bounds Beeper SDK hydration work. `skills/messages/SKILL.md` stays at `<= 1,500` words (~5–6 KB, down from 13.7 KB) to protect shared skill budgets across Claude Code, Codex (8,000-char description list cap), and Antigravity (20,000-token customization budget).
* **Rollout & Upgrade Safety:** PR 1 updates `skills/texting/SKILL.md` minimally so PR 1 builds green and installs cleanly before PR 2 merges. PR 2 renames `skills/texting/` -> `skills/messages/` and updates `scripts/install-macos.sh` to remove Cobblesmith-owned stale `~/.agents/skills/texting` and `~/.claude/skills/texting` symlinks while leaving any non-Cobblesmith paths untouched (`owns_skill_link`). No Apple database migration is required.

## Risks & Mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| **False-positive `owe` skip** on a non-standard human handle (for example a rare non-`@` handle string) | A human 1:1 **Conversation** is omitted from `owe` | Restrict skip strictly to 1:1 **Conversations** matching `urn:biz:`, 3–6 digit short codes, or ASCII-letter non-`@` IDs; emit the skipped count in line-1 `warnings`; keep `unread`, `recent`, and `who` 100% unfiltered as recovery reads. |
| **Broken skill window between PR 1 and PR 2** | Agents installed on PR 1 run removed flags (`--view`, `--lines`, `--all`, `--max-turn-messages`) and hit exit `2` | Include a minimal flag-truthfulness patch to `skills/texting/SKILL.md` and `MessagesDocsSkillAcceptanceTests.swift` inside PR 1 so PR 1 is green and accurate on its own. |
| **`warnings` semantics shift on `owe`** | Callers expecting `warnings` only on read failures see a warning on routine `owe` pages | Amend ADR 0012 Decision 5 directly to document informational filter notices alongside coverage gaps; verify `SearchHostSources+Messages.swift` uses `index-scan` (never `owe`) so **Semantic Index** Rule 7 fail-closed sync is unaffected. |
| **Clean-cut breaks for local scripts & sibling skills mentioning `--direct`** | Local scripts passing `--view`/`--lines` exit `2`; sibling skills mention `--direct` after it is hidden from `--help` | Accepted under clean-cut rule; `--direct` remains parseable and functional on the 6 opt-in domains so no sibling skill breaks before domains 2–12 are reviewed. |

### Additional Resources

* [GLOSSARY.md](../../GLOSSARY.md)
* [docs/architecture.md](../architecture.md)
* [docs/adr/0006-install-and-skill-delivery.md](../adr/0006-install-and-skill-delivery.md)
* [docs/adr/0012-slim-single-json-output-contract.md](../adr/0012-slim-single-json-output-contract.md)
* [Agent Skills Specification](https://agentskills.io/specification)

---

## Detailed Implementation Plan

All changes live in one unified sequence split cleanly across **PR 1 (CLI, Read Engine, Output Contract, ADRs, Glossary, Minimal Skill Truthfulness Patch)** and **PR 2 (`skills/messages/` Playbook, Installer Cleanup, Skill & Parser Drift Tests)**. Before branching PR 1, revert the half-renamed uncommitted edit on `skills/texting/SKILL.md` so PR 1 starts from clean `main`.

### Target Files to Create, Modify, or Delete

#### PR 1: Swift CLI, Read Engine, Output Contract, ADRs, Glossary & Minimal Skill Patch

1. **`Sources/cobble/CommandRoute.swift`** *(Modify)*
   - **Type / Scope**: Core CLI shared option groups
   - **Proposed Changes**: Set `help: .hidden` on `CobbleOptions.direct` (`@Flag(inversion: .prefixedNo, help: .hidden)`). Leave `CobbleViewOptions` untouched for all non-Messages domains that currently expose `--view` (`calendar`, `contacts`, `maps`, `notes`, `photos`, `reminders`, `calls`, `voicemail`, `memos`, `screen windows`, `transcribe`, `doctor`). Leave runtime routing in `CommandRoutingPolicy` and `DirectExecutionPolicy` untouched.

2. **`Sources/cobble/MessagesCommand.swift`** *(Modify)*
   - **Type / Scope**: Messages list read commands (`unread`, `recent`, `owe`)
   - **Proposed Changes**: Remove `@OptionGroup var viewOptions: CobbleViewOptions` and `defaultView` from `MessagesUnread`, `MessagesRecent`, and `MessagesOwe`. Remove `--max-turn-messages` and `MessagesPreviewOptions.validate` from `MessagesWindowOptions`. Update `MessagesOwe` abstract from `"10 by default"` to `"15 by default"`.

3. **`Sources/cobble/MessagesHistoryCommands.swift`** *(Modify)*
   - **Type / Scope**: Messages history read commands (`thread`, `search`, `who`)
   - **Proposed Changes**: Remove `@OptionGroup var viewOptions: CobbleViewOptions` and `defaultView` from `MessagesThread`, `Search`, and `Who`. On `MessagesThread`, delete `--lines`, hidden `--limit` (`limitAlias`), `--max-turn-messages`, and `--all`; add `@Option(help: "Number of recent Turns to return (default: 3).") var turns: Int?` validated `>= 1`.

4. **`Sources/cobble/MessagesWriteCommands.swift`** *(Modify)*
   - **Type / Scope**: Messages write command dispatch (`send`, `new`, `WriteInvocation`)
   - **Proposed Changes**: Keep `MessagesWriteFlags` (`--mark-read/--no-mark-read`) on `Send` and `New`. Confirm `WriteInvocation.execute` passes `markRead` only to `send`, `new`, `reply`, and `react`.

5. **`Sources/cobble/MessagesAdvancedWriteCommands.swift`** *(Modify)*
   - **Type / Scope**: Messages write commands (`reply`, `react`, `unreact`, `edit`, `undo-send`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`, `load-attachment`)
   - **Proposed Changes**: Keep `MessagesWriteFlags` on `Reply` and `React`. Remove `@OptionGroup var flags: MessagesWriteFlags` from `Unreact`, `Edit`, `UndoSend`, `MarkRead`, `MarkUnread`, `Mute`, `Unmute`, and `NotifyAnyway`, passing `markRead: nil` to `.messagesWrite(...)`. Update help text in `ConversationArgument` (`Conversation GUID` -> `Conversation ID`) and `ReactionArguments` (`tapback` -> `Reaction`).

6. **`Sources/cobble/MessagesWatchCommand.swift`** *(Modify)*
   - **Type / Scope**: Messages streaming watch command
   - **Proposed Changes**: Update discussion text (`thread --since --all` -> `thread --since` following `nextCursor`) and `--chat` help (`GUID` -> `Conversation ID`).

7. **`Sources/CobbleMessages/Reads/MessagesReadModels.swift`** *(Modify)*
   - **Type / Scope**: Messages read DTOs and options
   - **Proposed Changes**: Remove `view: OutputView` from `MessagesReadOptions`, `MessagesThreadOptions`, and `MessagesSearchOptions`. Remove `maxTurnMessages` from `MessagesReadOptions` and `MessagesThreadOptions`; replace `lines` and `all` on `MessagesThreadOptions` with `turns: Int?`. Remove `mime: String?` and `summarized()` from `MessageAttachmentItem`. Rename `label: String?` to `memberPreview: String?` on `ConversationReadItem` and `WhoConversationItem`.

8. **`Sources/CobbleMessages/Reads/MessagesReadRendering.swift`** *(Modify)*
   - **Type / Scope**: Messages read renderer
   - **Proposed Changes**: Remove `view: OutputView` property. Always pass `message.links` and `message.buttons` into `MessageItem` (omitted automatically when empty). Remove `mime` assignment and `.summarized()` call in `makeAttachment`. Emit `participants` via an explicit `includeParticipants: Bool` parameter (`true` on `thread` and `who`; `false` on `unread`, `recent`, `owe`, `search`). Rename `label(_:)` to `memberPreview(_:)`, remove the `nonEmptyTitle == nil` guard so every `type == "group"` emits `memberPreview`, and raise the cap from `3` to `8` other members + `, +N`.

9. **`Sources/CobbleMessages/Reads/MessagesReadEngine.swift`** *(Modify)*
   - **Type / Scope**: Internal read-engine request model (`MessageHistoryRequest`)
   - **Proposed Changes**: Replace `minLineCount` and `maxTurnMessages` on `MessageHistoryRequest` with `minTurnCount: Int?` and `maxMessages: Int` (default `50`).

10. **`Sources/CobbleMessages/Reads/LiveBeeperMessagesEngine+FastReads.swift`** *(Modify)*
    - **Type / Scope**: Beeper history pagination & lookahead
    - **Proposed Changes**: Update `hasHistoryLookahead` (`:218`), `previewCutoff` (`:178`), and `recoverHistoryChanges` (`:144`) to key off `request.minTurnCount` and `request.maxMessages` (`50`). Explicitly ensure `hasHistoryLookahead` stops backward page fetches once `request.maxMessages` displayable in-window **Messages** are gathered **even when `minTurnCount == nil`** (windowed `thread --since` without `--turns`), preventing full-window `hydrateAllParts` scans.

11. **`Sources/CobbleMessages/Reads/MessagesReadService.swift`** *(Modify)*
    - **Type / Scope**: Core read service (`thread`, `search`, `preview`)
    - **Proposed Changes**: Raise `defaultTurnCount` from `2` to `3` and add `static let defaultPageMessageCap = 50` (making the existing default fixed). Remove `turnLimit(_:)`. In `thread(_:)`, resolve `requestedTurns`: if `options.turns` is set, validate `>= 1` and use it; else if `window.since != nil || window.before != nil`, use `nil` (all **Turns** in window); else use `defaultTurnCount` (`3`). Pass `lines: Self.defaultPageMessageCap` and `turns: requestedTurns` to `preview(...)`, and render with `includeParticipants: true`. Render `search` with `includeParticipants: false`.

12. **`Sources/CobbleMessages/Reads/MessagesReadService+Conversations.swift`** *(Modify)*
    - **Type / Scope**: List read service (`unread`, `recent`, `owe`) and automated-sender predicate
    - **Proposed Changes**: Raise `ConversationRead.owe.defaultLimit` from `10` to `15`. Add pure `MessagesAutomatedHandle.isAutomated(_:)` checking `urn:biz:`, 3–6 digit short codes, and alphanumeric non-email SMS IDs. During `kind == .owe`, check `candidate.type != "group"`, `candidate.lastSpeakerIsSelf != true`, and `MessagesAutomatedHandle.isAutomated(...)` on the snapshot **before `loadCandidate`**; skip matching 1:1 threads without hydrating history; increment `skippedAutomatedCount` **only while `selected.count < limit`** (never during the post-limit `hasMore` probe past `nextCursor`). When `skippedAutomatedCount > 0`, append `"Skipped \(skippedAutomatedCount) automated 1:1 \(skippedAutomatedCount == 1 ? "Conversation" : "Conversations")."` to line-1 `warnings`. Render list previews with `defaultTurnCount` (`3`), `defaultPageMessageCap` (`50`), and `includeParticipants: false`.

13. **`Sources/CobbleMessages/Reads/MessagesReadService+Targets.swift`** *(Modify)*
    - **Type / Scope**: Target lookup (`who`)
    - **Proposed Changes**: Remove `view: OutputView` from `who(query:)`, always include `participants`, and populate `memberPreview`.

14. **`Sources/CobbleMessages/Watch/MessagesWatchFrames.swift`** and **`Sources/CobbleMessages/Writes/MessagesWriteShared.swift`** *(Modify)*
    - **Type / Scope**: Internal callers of `MessagesReadRendering`
    - **Proposed Changes**: Drop the removed `view: .full` argument in `MessagesWatchFrames.swift:208` and `MessagesWriteShared.swift:126` (and update doc comment at `MessagesWatchFrames.swift:206`).

15. **`GLOSSARY.md`** *(Modify)*
    - **Type / Scope**: Repository ubiquitous language
    - **Proposed Changes**: Add **Member Preview** (`memberPreview`), **Owed Conversation**, and **Automated Sender** (exact deterministic patterns), and clarify **Conversation ID** under Messages.

16. **`docs/adr/0012-slim-single-json-output-contract.md`** *(Modify)*
    - **Type / Scope**: Architecture Decision Record
    - **Proposed Changes**: Amend Decision 4 directly to adopt the per-domain `--view` rule with a measurable heavy-payload threshold and full list of non-Messages domains keeping `--view`; amend Decision 5 directly to document `owe`'s informational skip notice in line-1 `warnings` alongside unfiltered `unread`/`recent`/`who`; add the dated changelog entry recording all Messages flag and output changes.

17. **`skills/texting/SKILL.md`** *(Modify — minimal PR 1 truthfulness patch)*
    - **Type / Scope**: Keep installed Shipped Skill accurate between PR 1 and PR 2
    - **Proposed Changes**: Update only the retired flags and renamed fields (`--turns`, paged `--since`, `memberPreview`, 3 **Turns**, `owe` limit 15 + 1:1 automated skip, remove `--view`, `--lines`, `--max-turn-messages`, `--all`, `mime`). Full rename (`skills/messages/`) and workflow playbook rewrite happen in PR 2.

18. **PR 1 Test Files** *(Modify)*
    - `Tests/SmithCoreTests/CoreFoundationAcceptanceTests.swift`: Update `--help` test at `:191` to assert `--direct` is omitted from `--help` while explicit `--direct` parsing still works.
    - `Tests/CobbleMessagesTests/MessagesDocsSkillAcceptanceTests.swift`: Update `:37` so it no longer requires removed `--max-turn-messages` during PR 1.
    - `Tests/CobbleMessagesTests/CLIContractMessagesAcceptanceTests.swift`, `MessagesCoreReadsAcceptanceTests.swift`, `MessagesExtendedReadsAcceptanceTests.swift`, `MessagesExtendedReadsUnitTests.swift`, `MessagesInputAliasTests.swift`, `MessagesReadsContractAcceptanceTests.swift`, `MessagesSemanticScanTests.swift`, `MessagesSlice2LockedAcceptanceTests.swift`, `MessagesWatchAcceptanceTests.swift`: Update for hidden `--direct`, removed `--view`/`mime`/`--lines`/`--limit`/`--max-turn-messages`/`--all`/dead `--mark-read`, `--turns` + 3-**Turn** default + fixed 50-**Message** cap + bounded-hydration paged `--since` (including hydration-count test on a wide window), `memberPreview` (8 members on titled and untitled groups), `participants` on `who` and `thread`, and `owe` limit `15` + pre-load 1:1 automated skip + cursor-boundary non-double-counting `warnings` test.

#### PR 2: `skills/messages/` Playbook, Installer Stale-Link Cleanup & CI Drift Guard

19. **`skills/texting/SKILL.md`** *(Delete)* and **`skills/messages/SKILL.md`** *(Create)*
    - **Type / Scope**: Shipped Skill main playbook
    - **Proposed Changes**: Rename folder `skills/texting/` -> `skills/messages/`. Author an `agentskills.io`-compliant playbook (~95–130 lines, `<= 1,500` words) with `name: messages` + front-loaded `description` (including `text`, `iMessage`, `SMS` triggers and `"Not for..."` naming sibling domains; no `compatibility:` or `allowed-tools:`). Open with 3-line mental model + top write-confirmation boundary + unlocked-Mac precondition, followed by workflow-grouped runnable `bash` recipes with `#` comments and shell-quoted **Conversation IDs**, **Write Receipt** / **Uncertain Write** / `--expect-latest` / SIP-on / degraded-Contacts guardrails, `# Bad`/`# Good` pitfalls, compact exit-code table, and conditional links to `references/`.

20. **`skills/messages/references/watch-and-recovery.md`** *(Create)*
    - **Type / Scope**: Branch-only Shipped Skill reference
    - **Proposed Changes**: Live-only `watch` event frame shapes, 3-step gap catch-up using `recent --since` and paged `thread --since` (following `nextCursor`), gap limits, `watch_buffer_overflow` (`exit 5`), and `unkeyed_reaction_removal`.

21. **`skills/messages/references/host-and-config.md`** *(Create)*
    - **Type / Scope**: Branch-only Shipped Skill reference
    - **Proposed Changes**: `~/.config/cobble/config.json` keys (`hostIdleTimeout`, `messages.autoMarkRead`, `messages.secondaryIdleTimeout`), two-clock **Permission Host** / hidden secondary `Messages.app` lifecycle, pointer to `cobblesmith-setup` for `cobble stop-host` (`--force`, `--restart-messages`), full SIP-on refusal list, and Beeper multi-**Reaction** scoped readback caveat.

22. **`scripts/install-macos.sh`** *(Modify)*
    - **Type / Scope**: macOS installer and symlink manager
    - **Proposed Changes**: Change line 466 from `for retired in mail; do` to `for retired in mail texting; do` so upgrades clean dangling Cobblesmith-owned `texting` symlinks in `~/.agents/skills/` and `~/.claude/skills/`.

23. **Repository Docs & Sibling Skill References** *(Modify)*
    - `AGENTS.md`: Replace `skills/texting/` with `skills/messages/`.
    - `README.md`: Replace `texting` / `skills/texting` references with `messages` / `skills/messages`.
    - `skills/phone/SKILL.md`: Update line 3 reference from `skills/texting` to `messages`.
    - `docs/adr/0006-install-and-skill-delivery.md`: Add changelog note for the `skills/texting/` -> `skills/messages/` rename and retired-link cleanup.

24. **PR 2 Skill, Installer & Parser Drift Test Files** *(Modify / Create)*
    - The **6 test files** referencing `skills/texting`: `Tests/CobbleMessagesTests/MessagesDocsSkillAcceptanceTests.swift`, `MessagesSlice5LockedAcceptanceTests.swift`, `MessagesHardeningAcceptanceTests.swift`, `Tests/SmithCoreTests/UnifiedHostCutoverAndDocsAcceptanceTests.swift`, `Tests/SmithCoreTests/CLIContractFoundationAcceptanceTests.swift`, and `Tests/CobbleSemanticIndexTests/SemanticIndexV2ChunkingAndQueryTests.swift`: Update paths to `skills/messages` (`name: messages`), split inline vs. directory-wide content checks, enforce `<= 1,500` words on `SKILL.md`, and add retired tokens (`--direct`, `--no-direct`, `--view`, `--max-turn-messages`, `--lines`, `--limit`, `--all`, `tapback`, `Conversation GUID`, `mime`, standalone `label` outside `buttons[].label`, `compatibility:`) to the deny list.
    - `Tests/CobbleCalendarTests/Wave2SkillsAndDocsAcceptanceTests.swift`: Assert that running the installer's retired-link pass removes dangling Cobblesmith-owned `texting` symlinks while preserving non-Cobblesmith symlinks.
    - `Tests/CobbleSemanticIndexTests/MessagesSkillRecipeParseTests.swift` *(Create)*: Extract every `cobble messages ...` command from both fenced ` ```bash ` blocks and inline code spans across `skills/messages/SKILL.md` and `skills/messages/references/*.md`, tokenize shell quotes, strip the leading `cobble`, and verify every command parses cleanly through `Cobble.parseAsRoot(Array(tokens.dropFirst()))` (with negative tests proving `--view full` and `--lines 1` fail parsing and `--direct` fails the deny list).

---

## Numbered Acceptance Scenarios

1. **Global hidden `--direct` preserves runtime policy (PR 1):** `cobble --help`, `cobble messages unread --help`, and `cobble calendar agenda --help` omit `--direct` and `--no-direct`. Explicit `cobble messages unread --direct` still exits `4` (`direct_not_allowed`), and opt-in test domains (such as `cobble photos query --library <fixture> --direct`) still run directly.
2. **Removed flags fail fast, `--help` uses Glossary wording, and PR 1 stays install-safe (PR 1):** Passing `--view summary`, `--view full`, `--max-turn-messages 10`, `thread --lines 5`, `thread --limit 5`, `thread --all`, or `--mark-read` / `--no-mark-read` on any of the 8 no-op write verbs (`unreact`, `edit`, `undo-send`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`) exits `2`. `--mark-read` / `--no-mark-read` remain valid on `send`, `new`, `reply`, and `react`. Every Messages `--help` screen uses `Conversation ID` and `Reaction` with zero occurrences of `Conversation GUID` or `tapback`. `skills/texting/SKILL.md` and `MessagesDocsSkillAcceptanceTests` pass `swift test` in PR 1 with zero removed flags referenced.
3. **Unified Message shape and `memberPreview` across reads (PR 1):** `unread`, `recent`, `owe`, `thread`, `search`, and `watch` all emit non-empty `links` and `buttons` and omit `mime` on attachments. `participants` is present on `thread`, `who`, and `watch` `conversation.updated`, and absent on `unread`, `recent`, `owe`, and `search`. Every group **Conversation** (titled or untitled) emits `memberPreview` listing up to 8 other members plus `, +N`, while `title` remains populated only for real Apple Messages group titles and the JSON key `label` is absent on **Conversation** items.
4. **`thread --turns`, 3-Turn default, fixed 50-Message per-page budget, and bounded paged `--since` (PR 1):** `unread`, `recent`, `owe`, and default `thread` preview the latest **3 Turns** under the fixed shared **50-Message** per-page budget. On a 20-**Turn** normal **Conversation**, `thread <id> --turns 5` returns 5 **Turns** (`--turns 0` exits `2`). On an 80-**Message** newest burst **Turn**, `thread <id> --turns 5` returns that 1 clipped **Turn** (50 **Messages**) with `truncated: true` and `olderCursor` (same token as `nextCursor`) for paging back via `--cursor`. `thread <id> --since <time>` (without `--turns`) stops backward page fetches at `maxMessages = 50` (proven by bounded hydration-call unit test) and pages the full window via `nextCursor`; `thread <id> --since <time> --turns 2` composes both bounds cleanly.
5. **`owe` limit 15, pre-load 1:1 automated skip, and cursor-exact `warnings` count (PR 1):** Given 16 human owed **Conversations** plus 5 newer 1:1 automated **Conversations** (`22395`, `UBER`, `urn:biz:example`) before the 15th human item and 2 automated **Conversations** between the 15th and 16th human items, page 1 of `cobble messages owe` returns the first 15 human **Conversations** without calling `loadCandidate` on skipped automated threads and emits `"Skipped 5 automated 1:1 Conversations."` in line-1 `warnings` (never counting the 2 post-cursor threads). Page 2 (`--cursor <nextCursor>`) returns the 16th human **Conversation** and emits `"Skipped 2 automated 1:1 Conversations."`. Group **Conversations** are never skipped by `owe`, `unread` and `recent` include all automated senders unfiltered, and `index-scan` emits no automated-skip warning.
6. **Installer bundles `references/` and cleans stale `texting` symlinks (PR 2):** Running `scripts/install-macos.sh` copies `skills/messages/SKILL.md` and `skills/messages/references/*.md` into `Cobblesmith.app/Contents/Resources/skills/messages/`, links `messages`, removes pre-existing Cobblesmith-owned `~/.agents/skills/texting` and `~/.claude/skills/texting` symlinks, and leaves unrelated user-owned symlinks untouched.
7. **Playbook compliance and CI parser drift guard (PR 2):** `skills/messages/SKILL.md` has `name: messages`, omits `compatibility:` and `allowed-tools:`, stays within `<= 1,500` words, contains zero retired flags/terms (`--direct`, `--no-direct`, `--view`, `--max-turn-messages`, `--lines`, `--limit`, `--all`, `tapback`, `Conversation GUID`, `mime`, standalone `label`), and passes public-repo PII checks. `MessagesSkillRecipeParseTests` extracts every `cobble messages ...` command from both fenced `bash` blocks and inline code spans across `skills/messages/` and parses each via `Cobble.parseAsRoot(Array(tokens.dropFirst()))`, failing if a removed flag or denied token is introduced.

### Verification Plan

* **Compilation / Build:** `swift build --build-tests`
* **Unit & Acceptance Tests:** `swift test` (covering both PR 1 and PR 2 locked acceptance scenarios, including `MessagesSkillRecipeParseTests`, bounded-hydration `FastReads` tests, cursor-boundary `owe` tests, and `Wave2SkillsAndDocsAcceptanceTests`)
* **Static Analysis & Linting:** `swiftlint lint --strict`
* **Live Verification (PR 1 & PR 2):** Run installed `cobble messages --help`, `cobble messages unread`, `cobble messages owe`, `cobble messages who "<name>"`, and `cobble messages thread "<id>" --turns 2` against the signed **Permission Host** after `bash scripts/install-macos.sh`, plus inspect failure paths (`--direct` -> exit `4`, `--view full` -> exit `2`, `thread --turns 0` -> exit `2`).

---

*Drafted with EGM*
