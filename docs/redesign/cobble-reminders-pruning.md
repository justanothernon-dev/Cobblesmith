# Reminders Single-Backend Write Cutover and Domain Pruning (`CobbleReminders`)

- **Author:** justanothernon-dev
- **Status:** Proposed (Round 3 Review Resolved)
- **Date:** 2026-12-09

---

## Overview

`CobbleReminders` and `CReminderKit` (`11,900` core production lines plus `1,204` CLI and schema lines at commit `a4853c9efae2`) currently spread Apple Reminders across three overlapping backends: read-only SQLite snapshots, public `EventKit` (fallback reads and Phase 1 writes), and private `ReminderKit` (`REMStore` / `REMSaveRequest` for Phase 2 writes and `deleted`). Using the domain terms in [GLOSSARY.md](../../GLOSSARY.md), this design cuts the domain down to **SQLite-only reads** under Full Disk Access (with `REMStore` retained for `deleted`) and **100% private `ReminderKit` writes** through one unified Objective-C mutation entry point (`applyReminderMutation:`), leaving `EventKit` only inside `RemindersDomainDescriptor.swift` for passive macOS permission checks and interactive `authorize` prompts.

### Concrete End Results and Improvements

- **Reconciled code cut (21 production files deleted, 1 folded, ~2,700–2,900 net production lines removed):** Deletes `2,961` lines across 21 retired files (20 Swift files + `CRKScheduleComparison.m`), folds `RemindersReadExecutor.swift` (`398` lines -> `~130` forwarding lines eliminated), and trims `~280` lines of request-struct `init` boilerplate, `~250` lines of `CReminderKit` dead methods/bitmasks/DTO factories, and `228` `--dry-run` references (`~3,620` gross lines removed), offset by `~700–900` lines of new Objective-C public-field mutation/readback code and re-homed Swift Prepare helpers directly on `RemindersWriteService`. All user-facing read and write commands stay intact (including custom **Smart List** and template writes, and safe app deep links via `--url`), except removed `--dry-run` previews, degraded Full-Disk-Access-less fallback reads, and EventKit's duplicate legacy plain `url` field.
- **One atomic save and one UUID per write:** `create`, `update`, `complete`, `uncomplete`, `delete`, same-account cross-list `move` (including parent + open/completed **Subtasks** + `--to-section`, and standalone **Subtask** promotion), and **Reminder List** CRUD each commit in one `REMSaveRequest` save with immediate fresh-store `REMStore` readback. That eliminates Phase 1 / Phase 2 split **Uncertain Writes** (an **Uncertain Write** remains possible only if `REMSaveRequest` commits and fresh readback fails), stops `EventKit` from wiping **Early Reminders** or When Messaging triggers (Apple Reminders alerts that fire when chatting with a person in Apple Messages) on date edits, and eliminates full-store scans on UUID and list-scoped write targets.
- **Data-safety and reliability fixes:**
  - `list-delete` and `group-delete --delete-lists` run through `REMListChangeItem.removeFromParent`, removing the risk of `EventKit` deleting Apple Calendar **Events** on mixed calendars.
  - `--url` drops `ReminderURLValidator.swift` (`getaddrinfo` DNS lookups and private-IP blocklists) in favor of syntax + scheme validation (`http`, `https`, plus the 31 existing `safeAppSchemes` such as `obsidian://`, `applenotes://`, `message://`) so offline, localhost, VPN/intranet, and app deep links all work.
  - `--remove-tag` and `--set-tags` replace-all diff existing `REMHashtag` objects (looked up by normalized name so real `REMHashtag` objects are passed to `removeHashtag:`) and call `removeHashtag:` only on removed tags instead of wiping and recreating untouched tags.
  - Missing Full Disk Access fails closed (`exit 4`) instead of returning an empty page with `exit 0` on flag, tag, or **Section** filters.
- **Consistent contracts and narrower failure blast radius:** Reads and **Write Receipts** share one UTC (`Z`) timestamp format and one `earlyReminders` JSON shape; `--account` matches case-insensitively everywhere; thrown error codes match [skills/reminders/SKILL.md](../../skills/reminders/SKILL.md); always-`false` `doctor` booleans (`remStoreInstantiated`, `saveCalled`) and hidden `reap-smoke` leave the shipped binary; and replacing Swift `preflightCapabilities` with call-time `CRKSend` selector checks keeps selector renames outside the Reminder record mapper (such as `templates`, `smart_lists`, or `groups`) from blocking ordinary writes.
- **Clean architecture baseline:** Completely supersedes [ADR 0008](../adr/0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md) with `docs/adr/0016-single-backend-reminderkit-writes-and-sqlite-only-reads.md` and establishes the first domain implementation under [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md).

## The Problem

A two-round architecture audit and live macOS 27.2.1 testing exposed four concrete problems in `CobbleReminders` and `CReminderKit`:

1. **Two write backends with none of the fallback resilience:** [ADR 0008](../adr/0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md) split writes into EventKit (Phase 1) and `ReminderKit` (Phase 2) so basic writes could stay on public APIs. In practice, every write already depends on private `ReminderKit`: a title-only `create` calls `nativeUUID(ofSavedEventKitReminder:)` and returns an **Uncertain Write** on failure, and every write by ID (`update`, `complete`, `delete`, `move`, `reorder`) calls `nativeIdentifiers` gated on `core_reads` (`71` bundled private selectors). The codebase pays for split identities, dual-save partial-commit receipts, and a trigger-restore workaround for private alarms dropped by `EventKit`, while gaining zero resilience. Live macOS 27.2.1 verification proved that one `REMSaveRequest` save natively handles due/start dates (timed and all-day), time/relative/location alarms, recurrence rules with end dates or counts, recurring completion (`setCloneCompletedRecurrentRemindersAtSave:`), **Early Reminders**, When Messaging handles, tags, rich URLs, PNG image attachments, flags, priorities, **Subtasks**, single-save same-account cross-list moves (parent + open/completed **Subtasks** + **Section**, and standalone **Subtask** promotion), and full **Reminder List** create/update/delete.
2. **Data hazards and inconsistent contracts:**
   - **Degraded fallback reads:** Without Full Disk Access, `LimitedEventKitReader.swift` drops non-UUID records and returns an empty page (`exit 0`, with `fidelity: "eventkit_limited"` and a warning) on flag, tag, or **Section** filters instead of failing closed.
   - **Mixed-calendar deletion risk:** `EventKit` `removeCalendar` deletes Apple Calendar **Events** too on mixed-entity calendars when the **Permission Host** holds both grants.
   - **Broken offline `--url` writes and drifted outputs:** `ReminderURLValidator` runs live `getaddrinfo` DNS lookups that fail offline or on VPNs; **Early Reminders** emit two different JSON shapes across reads and **Write Receipts**; timestamps emit UTC (`Z`) on reads but local offsets on **Write Receipts**; `update --account` is case-sensitive while other paths are case-insensitive; removing a tag wipes and recreates all tags; and [skills/reminders/SKILL.md](../../skills/reminders/SKILL.md) documents `section_not_found`, which the code never throws.
3. **Full-store scans on write-target lookup:** `lists()` fetches every **Reminder** (including completed ones) just to compute counts whenever a write resolves its target list, and `RemindersWriteTargets` takes a full `[ReminderRecord]` array.
4. **Accumulated dead code and pass-through layers:** Audits found dead Objective-C bridge methods and never-set fields, four superseded single-field list/group primitives called only by test fakes, EventKit-era alias helpers, unused capability bitmasks, a weaker duplicate Swift mutation verifier, one-to-one read forwarding (`RemindersReadExecutor`), split public/private write coordinators (`RemindersPublicWriteCoordinator` + its extension files, `RemindersThreePhaseCoordinator`, `RemindersContainerWriteCoordinator`, `RemindersMoveCoordinator`) plus `PrivateReminderMutationPlan`, duplicate SQLite row dictionary copying, two coding styles inside `REMPrivateOperations.m`, ~280 lines of manual request-struct initializers, 228 `--dry-run` references, test-only hooks compiled into release builds, always-`false` `doctor` booleans, and hidden `reap-smoke` shipped in production `cobble`.

## Goals

- **Single-backend private `ReminderKit` writes:** Run every **Reminder**, **Reminder List**, **List Group**, **Section**, **Subtask**, custom **Smart List**, template, and Recently Deleted write through `CReminderKit` (`REMSaveRequest`) in one commit with immediate fresh-store `REMStore` readback and one canonical uppercase UUID. Keep `EventKit` solely inside `RemindersDomainDescriptor.swift` for TCC status and `authorize`.
- **Single-path passive SQLite reads:** Serve all standard read commands exclusively through read-only `SmithSQLite` snapshots (with `deleted` reading via a thin `REMStore` closure), deleting `LimitedEventKitReader.swift` and failing closed (`exit 4`) when Full Disk Access is absent.
- **Full user-facing command retention (minus `--dry-run`, FDA-less fallback, and legacy plain `url`):** Keep every working `cobble reminders` read and write verb, including custom **Smart List** (`smart-list`) and template (`template`) writes, manual ordering, rich links (including safe app deep links), image attachments, When Messaging triggers, **Early Reminders**, **Sections**, **Subtasks**, **List Groups**, and Recently Deleted recovery.
- **Minimal, collapsed pipeline:** Rename and extend `applyPrivateMutation:` -> `applyReminderMutation:` (plus `deleteReminderUUID:`, lightweight `reorderReminderUUID:`, candidate fetch, and container CRUD), drop Swift `preflightCapabilities` and `CRKCapabilityMask` in favor of call-time `CRKSend` selector checks, collapse Swift write coordinators directly into `RemindersWriteService`, replace `PrivateReminderMutationPlan` / `PublicReminderWriteSpec` / `PublicReminderUpdateSpec` with one `ReminderMutationSpec`, and resolve write targets via `REMStore` (writes require Reminders Full Access only, never Full Disk Access).
- **Verified bug fixes and unified contracts:** Fix mixed-calendar deletion, offline/local/app-link `--url` acceptance, tag diffing via `removeHashtag:`, unified UTC (`Z`) timestamps and `earlyReminders` JSON, case-insensitive `--account`, aligned error codes, and removal of `reap-smoke`, `--dry-run`, always-`false` `doctor` booleans, and release-built test hooks.
- **Supersede ADR 0008 and update docs in one PR:** Mark [ADR 0008](../adr/0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md) as `superseded`, create `docs/adr/0016-single-backend-reminderkit-writes-and-sqlite-only-reads.md`, and update `docs/adr/0001-domain-routes-and-module-layout.md`, `docs/designs/cli-contract.md`, `UPSTREAM_DONORS.md`, [skills/reminders/SKILL.md](../../skills/reminders/SKILL.md), JSON schemas, and cross-domain tests in the same cohesive PR.

## Non-Goals

- **No public EventKit write fallback:** If a future macOS release renames a core private `ReminderKit` selector, Reminders writes fail closed with `capability_unavailable` (`exit 5`) until the bridge is updated rather than carrying a second write backend.
- **No multi-provider non-UUID ID model:** Exchange and third-party CalDAV accounts with non-UUID identifiers are out of scope; `CobbleReminders` targets canonical `REMObjectID` UUIDs (iCloud / local Apple Reminders stores).
- **No feature removals on Smart Lists or templates:** Custom **Smart List** and template read/write commands remain supported.
- **No speculative fidelity schema expansion:** Do not add separate floating wall-clock vs. zoned date types, multi-rule recurrence arrays (`weeksOfTheYear` / `daysOfTheYear`), `proximity: none` / fractional alarm offsets / multi-candidate geocode prompts, raw `0–9` public priority integers, separate plain-text `location` fields, or batched `commit: false` saves.
- **No AppIntents, AppleScript, or private Swift ABI integration:** Leave `authorize`'s CLI semaphore wait unchanged.
- **No read-side SQLite filter pushdown or Semantic Index changes in this PR:** Warm SQLite reads already measure 32–45 ms, and cross-domain `SmithSQLite` tuning plus `SearchHostSources` / **Semantic Index** freshness (`page.warnings` guard and `ZLASTMODIFIEDDATE` exposure) are parked in the Charter's end-of-charter cross-domain pass.
- **No changes to other Cobblesmith domains:** Other audited domains (`Photos`, `Notes`, `Calendar/Phone/Core`, `Maps/Contacts/Screen/Mail`, `cobble-ml`) get separate redesign docs (except updating the single `CobbleNotes` test assertion that checks `RemindersSmokeReaper.swift` and the one-line path in `Tests/CobbleMLBoundaryTests/MapsSlice1AcceptanceTests.swift`).

## Critical User Journeys (CUJs)

### CUJ 1: Single-Save Rich Reminder Creation and Update
- **Given:** `Cobblesmith.app` holds Reminders Full Access (Full Disk Access is not required for writes), and the caller invokes `cobble reminders create` or `update` with any mix of public and private fields (title, notes, timed or all-day due/start dates, priority, time/relative/location alarms, recurrence rule with end date, **Early Reminder**, flag, urgent state, tags, **Section**, **Subtasks**, When Messaging handle, offline/local/app-link `--url`, and PNG image attachment).
- **When:** The command runs through **Prepare** (outside actor) and **Commit** (inside `RemindersSerialActor`).
- **Then:** `CReminderKit` validates every invoked selector at call time via `CRKSend` before committing, writes every change in one `REMSaveRequest` save, verifies both public and private fields from a freshly opened `REMStore`, resolves `listTitle`/`account` (from the single owning list) and optional `parentTitle` (from the single owning parent **Reminder**), and returns a **Write Receipt** with the canonical uppercase UUID, UTC (`Z`) timestamps, and unified `earlyReminders` JSON shape matching `cobble reminders get`.

### CUJ 2: Recurring Reminder Completion Without EventKit
- **Given:** An active daily or weekly recurring **Reminder** (timed or all-day) exists in an iCloud **Reminder List**.
- **When:** The caller runs `cobble reminders complete <id>`.
- **Then:** `CReminderKit` commits completion through `REMSaveRequest` with `setCloneCompletedRecurrentRemindersAtSave:YES`, preserves the completed occurrence record, verifies on fresh readback that either the open recurring **Reminder** kept its UUID and advanced its due/start date OR (for the final occurrence of a bounded recurrence) the same UUID is now completed, and returns a verified **Write Receipt**.

### CUJ 3: Single-Save In-Place Cross-List Moves (With Subtasks and Sections)
- **Given:** A **Reminder** (with or without open and completed **Subtasks**) or a standalone **Subtask** sits in an iCloud **Reminder List**.
- **When:** The caller runs `cobble reminders move <id> --to-list <dst> [--to-section <sec>]`.
- **Then:** `CReminderKit` reparents the **Reminder** (and every open/completed **Subtask**) in place into `<dst>` and optional `<sec>` in one `REMSaveRequest` commit with identical canonical UUIDs (or detaches and promotes a standalone **Subtask** into `<dst>` in one save). Cross-account moves reject pre-commit with `cross_account_move_unsupported` (`exit 2`), unsupported shared-list moves reject pre-commit via `supportsMoveAcrossSharedLists` with `shared_list_move_unsupported` (`exit 2`), and any remaining boundary rejected by `remindd` (Apple's macOS Reminders daemon) fails closed with the underlying `ReminderKit` error domain/code.

### CUJ 4: Fail-Closed Reads Without Full Disk Access
- **Given:** A host lacks Full Disk Access (even if Reminders Full Access is granted).
- **When:** The caller runs any SQLite-backed `cobble reminders` read command (`list`, `today`, `get`, `search`, `lists`, etc.).
- **Then:** `cobble` exits `4` (`full_disk_access_required`) with Full Disk Access remediation guidance instead of returning a degraded `eventkit_limited` page. `cobble reminders deleted` continues reading via `REMStore` under Reminders Full Access.

### CUJ 5: Tag Diff Removal and List/Group Metadata Edits
- **Given:** A **Reminder** has multiple native tags, and a **Reminder List** sits inside a **List Group**.
- **When:** The caller removes a tag (`--remove-tag`), replaces tags (`--set-tags`), updates **Reminder List** title/appearance/group membership, or deletes a **Reminder List** / **List Group** (`--delete-lists`).
- **Then:** Tag updates diff against existing `REMHashtag` objects and call `removeHashtag:` only on removed tags (preserving identity of remaining tags), and list/group edits and deletes commit through `CReminderKit` (`createListNamed`, `updateListMetadata`, `updateGroupMetadata`, `removeFromParent`) without touching Apple Calendar **Events**.

## Technical Plan (Architecture)

### High-Level Data Flow

`CobbleReminders` reduces to passive SQLite reads (under Full Disk Access), `REMStore` for `deleted` and serialized writes (under Reminders Full Access only), and `EventKit` confined to `RemindersDomainDescriptor.swift` for TCC status/prompt:

```text
                        cobble reminders <subcommand>
                                      │
                       Permission Host (Cobblesmith.app)
             ┌────────────────────────┼────────────────────────┐
             │                        │                        │
     Passive SQLite Reads      REMStore `deleted`       Write Commands
 (Full Disk Access required;  (Reminders Full Access  (Reminders Full Access
   fails closed exit 4)        closure; serialized)     only; Write Lane)
             │                        │                        │
             ▼                        │                        ▼
    RemindersReadService              │          Prepare (outside actor, zero writes)
  • Read-only SmithSQLite rows        │          • Permission check via injected closure
    (no second dictionary copy)       │          • Date, recurrence & Subtask parsing
  • Direct extensions (no             │          • URL syntax + http/https/safeAppSchemes
    RemindersReadExecutor)            │          • Bounded MapKit geocoding
                                      │          • Contact Resolution (messaging)
                                      │          • Case-insensitive account & list policy
                                      │                        │
                                      │                        ▼
  TCC Auth (RemindersDomainDescriptor)│          Commit (inside RemindersSerialActor)
  • EKEventStore status (doctor)      └────────► • Target lookup via REMStore:
  • requestFullAccess (authorize)                  UUID -> direct fetch; --title/prefix ->
                                                   lightweight candidate fetch (no N+1 XPC)
                                                 • Single REMSaveRequest commit:
                                                   - applyReminderMutation: (create/update/
                                                     complete/move/reparent + section)
                                                   - deleteReminderUUID: / reorderReminderUUID:
                                                   - List/Group/Section/SmartList/Template CRUD
                                                 • Call-time CRKSend selector validation
                                                   + once-per-bridge readback probe check
                                                 • Fresh REMStore public+private readback
                                                               │
                                                               ▼
                                                        Write Receipt
                                                 (Before/after DTO diff, listTitle/account
                                                  joined, canonical UUID, UTC `Z`,
                                                  unified earlyReminders JSON)
```

### 1. Read Path Consolidation (SQLite-Only + `REMStore` `deleted` Closure)

- **Remove `LimitedEventKitReader.swift`:** All SQLite-backed read verbs (`today`, `tomorrow`, `week`, `upcoming`, `overdue`, `now`, `due`, `list`, `get`, `search`, `lists`, `groups`, `sections`, `tags`, `smart-lists`, `templates`, `sharees`, `export`) read exclusively from `~/Library/Group Containers/group.com.apple.reminders/Container_v1/Stores/Data-*.sqlite` via `SmithSQLite`. Without Full Disk Access, `RemindersReadService` exits `4` (`full_disk_access_required`) with a clear remediation hint.
- **Decouple `deleted` via a closure (read-route compatible):** `cobble reminders deleted` stays on the standard read command route (`reminders:r`, concurrent host lane) so read-scoped tokens keep working, while its `REMStore` call serializes inside `RemindersSerialActor`. Inject `deleted: (@Sendable () throws -> [DeletedReminderRecord])? = nil` into `RemindersReadService.init` (defaulting to `{ try LiveCRKRemindersStore().deletedReminders() }` inside `RemindersSerialActor`) rather than coupling reads to the full 31-method `RemindersStore`. Delete `RemindersDeletedReading`, `LiveDeletedRemindersReader`, and `RemindersEventKitFallbackReading`.
- **Fold `RemindersReadExecutor` into `RemindersReadService`:** Remove the one-to-one read forwarding layer in `RemindersService.swift` by moving query execution directly onto extensions of `RemindersReadService`.
- **Direct `SmithSQLite` row access:** Remove the intermediate dictionary copy and scalar enum in `RemindersSQLiteDatabase.swift`, keeping only Reminders-specific typed accessors (UUID, JSON filter, flags, text-or-blob) over `SmithSQLite`'s row type.

### 2. Single-Backend Private Write Path (`CReminderKit` / `REMSaveRequest`)

- **Retire `EventKit` writes and split coordinators:** Delete the `Writes/Public/` EventKit stack, `RemindersPublicWriteStore.swift`, `RemindersThreePhaseCoordinator.swift`, `RemindersSplitIdentityIndex.swift`, `ReminderListExtras.swift`, `ReminderMutationVerification.swift`, `ReminderReadbackMatching.swift`, `ReminderPrivatePlan.swift`, `ReminderURLValidator.swift`, `RemindersContainerWriteCoordinator.swift`, `RemindersMoveCoordinator.swift`, `RemindersSmokeReaper.swift`, and `CRKScheduleComparison.m`. Keep `RecurrenceBuilder.swift` (pure Swift `--repeat` parser, zero EventKit) and strip `import EventKit`, `eventKitDay(in:)`, and `tokens(from:)` (`EKRecurrenceRule` parameter) from `RecurrenceWeekday.swift`. Keep `EventKit` solely inside `RemindersDomainDescriptor.swift` for TCC status/prompt.
- **Flat `Writes/` layout directly on `RemindersWriteService`:** Collapse all write coordinators directly into `RemindersWriteService` extensions inside a flat `Sources/CobbleReminders/Writes/` directory. Retain `RemindersStore` as the single store test seam (`LiveCRKRemindersStore` in production; fakes in unit tests), and inject `permissions: (@Sendable () -> RemindersAccessStatus)? = nil` (defaulting to `CobbleRemindersDomain.authorizationStatus`, with one shared `requireAccess()` helper throwing `reminders_permission_required`).
- **Prepare (outside actor) -> Commit (inside `RemindersSerialActor`):**
  - **Prepare:** Checks Reminders Full Access via `requireAccess()`; parses dates (`RemindersDateParser`), recurrence specs (`RecurrenceBuilder`), and **Subtask** drafts; validates `--url` in `RemindersPreWriteValidation.swift` using URL syntax plus scheme allowlist (`http`, `https`, and the 31 existing `safeAppSchemes` such as `obsidian`, `applenotes`, `message`, `things`, `mailto`, `shortcuts`, `x-apple-reminderkit` — zero DNS lookup, zero private-IP/localhost blocklist, accepting that Apple Reminders may fetch link previews for attached `http`/`https` URLs); runs bounded MapKit geocoding (`LocationTriggerResolver`) and `SmithIdentity` **Contact Resolution** (`--messaging-contact`); enforces case-insensitive `--account`, explicit rejection of empty list IDs (`list_not_found`, `exit 3`), `--force` on non-empty `list-delete`, and unconditional `--force` on `group-delete --delete-lists` (preserving the existing guard even when all child lists are empty). All `--dry-run` flags and `status: "dry_run"` preview branches are deleted.
  - **Commit (`REMStore` target resolution & `--force` counts — Reminders Full Access only):**
    - Create destination precedence preserves existing behavior: explicit `--list` -> configured `reminders.defaultList` (+ `--account`) -> parent **Reminder**'s owning list (when `--parent` is set) -> `REMStore.fetchDefaultListWithError:`, enforcing restricted/excluded list access policy at each step.
    - `--force` non-empty check on `list-delete` uses `REMList.fetchRemindersCountWithError:` (one lightweight native count call per target list — no full-store scan); `group-delete --delete-lists` requires `--force` unconditionally regardless of child-list reminder counts.
    - Target resolution uses three exact tiers so UUID and list-scoped writes never scan the store, and `--title`/prefix writes avoid N+1 XPC hydration (ID prefixes always include BOTH open and completed candidates so a prefix shared by open and completed items still reports ambiguity; completion filtering applies to `--title` matching only):

| Target Input | Lookup Path | Full Hydration |
| --- | --- | --- |
| Full UUID or `x-apple-reminderkit://` deep link | `store.reminder(id:listId:)` (`fetchReminderByUUID:`) | Single matched **Reminder** only |
| `--list` given + `--title` or 8+ hex prefix | `store.reminderCandidates(inListId:includeCompleted:)` (`includeCompleted: true` for all ID prefixes and for `uncomplete --title`; `false` for other `--title` verbs) | Hydrate full DTO via `store.reminder(id:listId:)` only for matched target(s) |
| `--title` or 8+ hex prefix *without* `--list` | Iterate policy-visible lists via `store.reminderCandidates(inListId:includeCompleted:)` (`includeCompleted: true` for all ID prefixes and for `uncomplete --title`) | Hydrate full DTO only for matched target(s) |

  - **Typed not-found codes:** Resolve every named target entity (**Reminder**, **Reminder List**, **Section**, **List Group**, account) in Swift during lookup and throw the exact domain code (`reminder_not_found`, `list_not_found`, `section_not_found`, `group_not_found`, `account_not_found`); leave bridge `CRKErrorObjectNotFound` only as a concurrent-deletion race fallback.
  - **One spec-driven bridge mutation (`applyReminderMutation:`):** Renames `applyPrivateMutation:` -> `applyReminderMutation:` and extends `CRKReminderMutationSpec` with nullable `reminderUUID` (`nil` => create; non-nil => update/complete/move/reparent), public fields (`title`, `notes`, `clearNotes`, `dueDateComponents`, `clearDueDate`, `startDateComponents`, `clearStartDate`, `priority`, `completedState`, selective alarm edits `replaceDateAlarms`/`replaceLocationAlarm`/`clearAlarms`/`clearLocation`, `recurrenceRuleToSet` including `setPositions`, `clearRecurrence`), and existing private fields (`reparentToListUUID` already exists on the spec). On `create`, section membership (`CRKSectionMembership`) and sibling ordering target `spec.listUUID` and the newly allocated **Reminder**'s UUID; on update/move they target `spec.reparentToListUUID ?: old.listUUID` and `old.uuid`. Selective alarm updates preserve untouched alarm kinds (`--clear-location` keeps time/relative alarms; `--alarm` keeps geofences and relative offsets). Retains the 14-line `reorderReminderUUID:` wrapper over shared `CRKOrder`/`CRKPosition` so `reorder` returns `[String]` without bloating `CRKReminderDTO`.
  - **Rich links only (no legacy plain `url`):** `--url` writes Apple Reminders rich link attachments (`richLinks`) only and stops duplicating the URL onto EventKit's legacy plain `url` (`ZICSURL`) field.
  - **Live-verified primitives vs. existing bridge coverage:**
    - *Live-verified on macOS 27.2.1 (this audit):* single-save create/update/clear (title, notes with empty-string-to-`nil` normalization, timed/all-day start & due dates with UTC `startDateComponents` timezone conversion on readback, priority, `REMAlarmDateTrigger`, `REMAlarmTimeIntervalTrigger`, `REMAlarmLocationTrigger`, recurrence with end date/count, **Early Reminders**, When Messaging handles, tags + single-tag `removeHashtag:` diffing preserving untouched tag `objectID`, rich URLs, PNG image attachments, flag, inline **Subtasks**), all-day recurring completion cloning, `removeFromList` delete, single-save `list-create`/`list-update` (`REMListStorage.setName:` + color + emblem + group)/`list-delete` (`removeFromParent` moving contained **Reminders** into Recently Deleted), single-save same-account parent + open/completed **Subtasks** + `--to-section` move, and single-save standalone **Subtask** promote + move.
    - *Existing verified bridge primitives retained unchanged:* `urgentAlarmContext`, `sections` CRUD/reorder, `groups` create/reorder/delete (`group-delete --delete-lists` deletes child **Reminder Lists** through `REMListChangeItem.removeFromParent`, zero EventKit), `smart-lists`, `templates`, `assignments`, `manual_ordering`, and `recently_deleted` restore.
  - **Tag diffing (local replacement in `CRKMutateTags`):** Inside `CRKMutateTags` (`REMPrivateOperations.m`), build a dictionary mapping lowercased tag name -> native `REMHashtag` object from the live reminder's `hashtagContext.hashtags` before replacing the `removeAllHashtags` + re-add block: call `removeHashtag:` with each dropped `REMHashtag` object and `addHashtagWithType:name:` for each added tag; call `removeAllHashtags` only when `clearAllTags` is set.
  - **Receipts, fresh-store verification & error classification:**
    - `CRKSend` preserves native `NSError` (`NSUnderlyingErrorKey` carrying original `domain` and `code`) on failure. `CRKCommitVerified` attaches `mutationId` (which Swift maps to an **Uncertain Write**) **only after** `saveSynchronouslyWithError:` returns `YES` and the post-save readback fails; a clean `NO` rejection from `remindd` returns a normal write error carrying the underlying `ReminderKit` domain/code without marking the write uncertain.
    - `CRKCommitVerified` opens a fresh `REMStore` after acknowledgement (failing cleanly with a verification error if the fresh store cannot open) and passes that fresh `REMStore` into every reminder and container verifier closure so no verifier reuses the pre-save store.
    - Extend `CRKApply`'s fresh readback with `CRKExpect` checks for title, notes, due/start components, priority, completed state, alarms by value (including preserved untouched alarm kinds), recurrence rule (including `setPositions`), and recurring completion (accepting EITHER rollover — same UUID still open with due/start advanced — OR valid terminal completion of a bounded recurrence — same UUID completed).
    - In `LiveCRKRemindersStore`, enrich `ReminderRecord` with `listTitle` and `account` via a targeted single-list fetch (`fetchListByUUID:`) and optional `parentTitle` via a targeted single-parent fetch (`fetchReminderByUUID:`) rather than enumerating `store.lists()` on every UUID write, then enforce `excludeLists` and build **Write Receipts** by diffing before/after `ReminderRecord` DTOs in `ReminderChanges.swift`.

#### Cross-List Move Routing Truth Table (Same-Account Moves Live-Verified; Shared-List Boundary Pre-Checked)

| Target Shape | Destination Scope | Action | Verification Status & Result |
| --- | --- | --- | --- |
| Single **Reminder** (no **Subtasks**) | Same account, unshared (optional `--to-section`) | `[dstListChange addReminderChangeItem:remChange]` (+ `CRKSectionMembership` on `dstList`) in 1 save | **Live-verified:** Moved in place; identical UUID |
| Parent **Reminder** + open/completed **Subtasks** | Same account, unshared (optional `--to-section`) | `[dstListChange addReminderChangeItem:parentChange]` + `[parentChange.subtaskContext addReminderChangeItem:childChange]` for every child (+ `CRKSectionMembership`) in 1 save | **Live-verified:** Whole tree moved in place; identical UUIDs & completion states |
| Standalone **Subtask** (`parentId != nil`) | Same account, unshared (optional `--to-section`) | `[remChange removeFromParentReminder]` + `[dstListChange addReminderChangeItem:remChange]` (+ optional `CRKSectionMembership`) in 1 save | **Live-verified:** Promoted to top-level & moved in place; identical UUID |
| Any **Reminder** | Different account | Pre-commit Swift check rejects before `REMSaveRequest` | Rejects `cross_account_move_unsupported` (`exit 2`), zero mutation |
| Any **Reminder** | Source or destination list is shared & `!supportsMoveAcrossSharedLists` | Pre-commit Swift check using `supportsMoveAcrossSharedLists` (carried from `CRKListDTO` onto `ReminderListRecord` / internal store metadata) rejects before `REMSaveRequest` | **Not live-verified** (no shared lists on test account): fails closed pre-commit with `shared_list_move_unsupported` (`exit 2`), zero mutation |
| Any **Reminder** | Shared-list boundary still rejected by `remindd` | `REMSaveRequest` fails; no clone fallback | **Not live-verified:** fails closed with normal write error carrying underlying `ReminderKit` domain/code |

Delete `--allow-copy`, `allow_copy_required`, `cloneReminderTree`, `CRKCloneResultDTO`, `CRKScheduleComparison.m`, `previousId`, `subtaskIdMap`, and `moveMethod: "clone_delete"`.

### 3. `CReminderKit` Bridge Simplification & Call-Time Selector Validation

- **Drop Swift `preflightCapabilities` and `CRKCapabilityMask`:** Migrate the remaining direct typed sends in `REMPrivateOperations.m` (including `saveSynchronouslyWithError:`, section operations, and readback helpers) onto `CRKSend` so `CRKSend` -> `CRKSignature` validates every selector and Objective-C type encoding at call time before `save` runs. Retain the `CRKErrorSelectorUnavailable` / `CRKErrorSignatureMismatch` -> `capability_unavailable` (`exit 5`) mapping in `RemindersRuntimeSupport.swift`. Delete `preflightCapabilities:error:`, `CRKCapabilityMask`/`ReminderKitCapabilities`, `supportedCapabilities`, and the `caps` argument on `CRKOperation` (keep per-probe `capabilityName` strings in `probes[]` so `cobble doctor` still reports `capabilities` and missing selectors). Tag the enumerated Reminder readback probes (`mutation_readback` — covering the ~28–30 selectors touched by `CRKRecordFromNativeReminder` including sections, attachments, hashtags, alarms, recurrence, dates, and subtasks) and verify that set once per bridge instance before any save so a readback rename fails pre-save instead of producing an **Uncertain Write**. *(Trade-offs: Prepare-stage geocoding/Contact Resolution runs before call-time selector checks; a selector rename inside `mutation_readback` blocks all Reminder mutations with `exit 5`, while renames in `templates`, `smart_lists`, or `groups` do not affect ordinary Reminder writes.)*
- **Single Objective-C bridge style & DTO cleanup:** Standardize all new and existing `REMPrivateOperations.m` calls (including **Section** operations) on `CRKSend` and `CRKOperation`. Replace repeated DTO `initWith…` declarations/implementations with internal factory helpers. Remove three unread fields (`externalIdentifier`, section `creationDate`, clone `sourceUUID` — keeping `supportsMoveAcrossSharedLists` per move pre-check) and always-`false` `remStoreInstantiated` / `saveCalled`.
- **Delete all dead and EventKit-era bridge symbols:** Remove `+orderedIDs:moving:before:after:first:last:error:`, `fetchReminderOrderInListUUID:`, `imagePathsToAdd`, `cloneReminderTreeUUID:…`, `CRKClone`, `CRKVerifyCopy`, `CRKEqual`, `CRKReminderBridge (CRKScheduleComparison)`, `CRKScheduleMatches`, `updateListUUID:title:appearance:error:`, `renameGroupUUID:title:error:`, `setParentGroupUUID:forListUUID:error:`, `reorderChildListUUIDs:inGroupUUID:error:`, `nativeUUIDOfSavedEventKitReminder:`, `identityForPublicReminderUUID:`, `nativeUUIDsInListUUIDs:`, `CRKIndexNativeReminder`, `daCalendarItemUniqueIdentifier`, `restoreEarlyReminderDeltas`, and the public `earlyReminderDeltasForReminder:inStore:` wrapper (repointing `REMPrivateOperations.m`'s internal call directly to static `CRKEarlyReminderDeltas(item, store)`). Remove the 4 dead probes (`daCalendarItemUniqueIdentifier`, `externalIdentifier`, `creationDate`, `fetchReminderWithDACalendarItemUniqueIdentifier:`) and add probes for the newly introduced verified selectors below.
- **Release-safe `#if DEBUG` test hooks:** Delete `RemindersSerialActor.checkQueueIsolation()` completely (only caller was one test). Declare `verifySelectorNamed:…` and `simulateExceptionNamed:…` unconditionally in a `CRKReminderBridge (CRKTestHooks)` category in `CReminderKitBridge.h`, and wrap only their `@implementation` (returning `NO` with precondition error in release or excluded cleanly in `CReminderKitBridge.m`), their Swift wrappers in `RemindersRuntimeSupport.swift`, and the exact individual `@Test` functions that call them in `#if DEBUG` (zero `Package.swift` changes; keeps non-hook tests in `RemindersRuntimeBridge*Tests.swift` active in all builds).

### 4. Contract Consistency, Request Boilerplate & CLI Cleanup

- **Unified `earlyReminders` & UTC timestamps:** Share one `ReminderEarlyAlertRecord.fromDelta(unit:count:)` helper in `RemindersCoreModels.swift` across both SQLite reads and `CRKRecordMapping` so signed native deltas emit identical `{unit: "minute"|"hour"|"day"|"week"|"month", value: Int(abs(count)), label: "<N> <unit>(s) before" | "<N> <unit>(s) after" | "at due time"}` JSON (preserving before/after/zero sign semantics) alongside UTC (`Z`) ISO-8601 timestamps. Delete the dual-format restore parser in `CRKRecordMapping.swift`.
- **Request boilerplate & CLI cleanup:** Replace ~260 lines of manual `self.x = x` initializers on public request structs (`ReminderCreateRequest`, `ReminderUpdateRequest`, etc.) with `public var` fields + defaults and a minimal cross-module `public init(...)` (or `public init() {}` where all fields default) so the separate `cobble` executable target continues constructing them cleanly. Deduplicate CLI location option groups, schema verb lists, `SmartListFilterCodec` filter guards, and one shared priority-band helper in `RemindersCoreModels.swift`; delete unused `RemindersWriteTargets.list`.
- **`CommandRoute` compatibility while other domains keep `--dry-run`:** Remove `@Flag var dryRun` from all Reminders CLI commands, drop the `dryRun:` parameter from `remindersWrite` in `Sources/cobble/RemindersCommand.swift`, and pass `dryRun: false` to `CommandRoute.write(to: CobbleRemindersDomain.descriptor, dryRun: false)` inside that helper. Remove `reap-smoke` from CLI, schema, and `docs/designs/cli-contract.md`.

## Open Questions

None open for same-account Reminder, List, Group, Section, Subtask, Smart List, and Template operations. Shared-list moves remain unverified live because the local test account has no shared lists and are guarded pre-commit by `supportsMoveAcrossSharedLists` (see Risks).

## Alternatives Considered

### Alternative A: Keep Two-Phase EventKit + ReminderKit Writes (ADR 0008)
- **Pros:** Basic writes could theoretically survive a future macOS private-selector rename if decoupled from `core_reads`.
- **Cons:** Retains ~1,000+ lines of EventKit write adapters, split-identity translation, trigger-restore logic for private alarms dropped by `EventKit`, dual-save **Uncertain Write** handling, and mixed-calendar **Event**-deletion risks, while today's code already broke every write on private selector renames.
- **Reason for Rejection:** Live macOS 27.2.1 verification proved single-backend `REMSaveRequest` covers all write features in one commit; maintaining two write backends pays permanent complexity without practical resilience.

### Alternative B: Keep `LimitedEventKitReader.swift` or Add a `REMStore` Read Fallback
- **Pros:** Supports reads on hosts without Full Disk Access.
- **Cons:** `LimitedEventKitReader` drops non-UUID identifiers and returns empty pages (`exit 0`) on flag, tag, or **Section** filters; a `REMStore` read fallback adds a third projection pipeline and N+1 XPC calls. Every other SQLite-backed Cobblesmith domain already requires Full Disk Access.
- **Reason for Rejection:** Standardizing on Full Disk Access SQLite reads matches the rest of Cobblesmith and removes degraded silent-empty behavior.

### Alternative C: Drop Custom Smart List and Template Write Commands
- **Pros:** Cuts an additional ~450–500 production lines.
- **Cons:** Removes working user-facing CLI commands (`smart-list` and `template` writes) that are actively used and isolated in self-contained files with zero drag on ordinary **Reminder** reads or writes.
- **Reason for Rejection:** Under Charter Rule 1, pruning removes dead and duplicate infrastructure while preserving active user-facing features.

### Alternative D: Expand Schemas for Multi-Namespace IDs, Floating Dates, Multi-Rule Recurrence, Extra Alarm/Priority Fields, and Batched EventKit Commits
- **Pros:** Covers non-UUID Exchange/CalDAV servers and unused scheduling permutations.
- **Cons:** Adds model, serialization, and recovery complexity for edge cases unused in iCloud / Apple Reminders UI, and batched `EventKit` commits are obsolete once `EventKit` writes are removed.
- **Reason for Rejection:** Charter Rule 8 fixes verified bugs without adding speculative complexity for unused edge cases.

### Alternative E: Replace Private `ReminderKit` with `AppIntents` or AppleScript (`Reminders.sdef`)
- **Pros:** Uses documented macOS automation interfaces.
- **Cons:** `RemindersAppIntents.framework` has no public CLI invocation API; `Reminders.sdef` requires separate Automation consent, wakes `Reminders.app`, and cannot manage **Sections**, **Subtasks**, tags, **Early Reminders**, rich URLs, image attachments, manual ordering, custom **Smart Lists**, templates, or Recently Deleted.
- **Reason for Rejection:** Cannot preserve Cobblesmith's Reminders feature set.

### Alternative F: Keep `reap-smoke`, Test-Only Bridge Hooks, or `--dry-run` in Production
- **Pros:** Keeps preview receipts and a hidden cleanup command inside release binaries.
- **Cons:** Ships a hidden destructive container-delete subcommand, test-only exception hooks, and 228 preview branches across commands, coordinators, receipts, and schemas.
- **Reason for Rejection:** Smoke cleanup and test hooks belong strictly in test support; `--dry-run` is removed under Charter Rule 9 while `--force` guards and Recently Deleted protect destructive deletes.

## Risks & Mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Future macOS release renames a private `ReminderKit` selector | Affected writes fail; a rename inside `mutation_readback` blocks all Reminder mutations | Call-time `CRKSend` checks and the once-per-bridge `mutation_readback` check fail closed with `capability_unavailable` (`exit 5`) before `save`; `cobble doctor` probes report the exact broken selector; renames in `templates`, `smart_lists`, or `groups` never affect ordinary Reminder writes. |
| Shared-list or assigned-Reminder cross-list move (not live-verified) | Unsupported move could fail at `remindd` | Keep `CRKListDTO.supportsMoveAcrossSharedLists` pre-commit guard rejecting unsupported shared-list moves with `shared_list_move_unsupported` (`exit 2`) before touching `REMSaveRequest`; any `remindd`-rejected move fails closed with the underlying error domain/code. |
| Host lacks Full Disk Access | SQLite-backed read commands fail | Commands exit `4` (`full_disk_access_required`) with explicit System Settings remediation; writes and `deleted` continue working with Reminders Full Access alone. |
| Removal of `--dry-run` on destructive commands | No preview receipt before delete | Non-empty `list-delete` enforces `--force` via `REMList.fetchRemindersCountWithError:`; `group-delete --delete-lists` enforces `--force` unconditionally even when child lists are empty; deleted **Reminders** remain recoverable in Recently Deleted (`cobble reminders deleted` / `restore`). |
| `list-delete` via `REMListChangeItem.removeFromParent` | List container is permanently removed | Live macOS 27.2.1 testing confirmed contained **Reminders** move to Apple's Recently Deleted (`foundInDeleted=1`) and remain restorable via `cobble reminders restore`; `--force` guards non-empty list deletes. |
| Regression discovered after install | Broken Reminders CLI on local host | Roll back via `git revert` of the single cohesive PR and reinstall via `scripts/install-macos.sh --no-link-skills --with-tts` (using the installer's default signer or the operator's configured `--sign-identity`). |

## Non-Functional Requirements

- **Security & Privacy:** All Reminders writes stay serialized inside the signed `Cobblesmith.app` **Permission Host** under the Reminders **Write Lane** and `RemindersSerialActor`, while `cobble reminders deleted` stays on the read route (`reminders:r`) and serializes its `REMStore` call inside `RemindersSerialActor`, honoring `COBBLE_SCOPE_TOKEN` bounds. Removing `EventKit` list deletion eliminates mixed-calendar **Event** deletion; removing `getaddrinfo` stops unintended outbound DNS queries during writes. Allowing `http`/`https` syntax validation without a local/private-IP blocklist explicitly accepts that Apple Reminders may fetch link previews for attached `http`/`https` URLs on synced devices.
- **Performance & Latency:** Direct UUID fetches (`fetchReminderByUUID:`), lightweight candidate fetches (`fetchReminderCandidatesInListUUID:`), and native list counts (`fetchRemindersCountWithError:`) eliminate full-store scans and N+1 XPC hydration during writes. Warm SQLite reads measured `32.1 ms` (`lists`) / `44.8 ms` (`list`) on macOS 27.2.1; [skills/reminders/SKILL.md](../../skills/reminders/SKILL.md) drops the unverified `<5 ms` claim.
- **macOS Compatibility:** `CReminderKit` retains lazy `dlopen` loading behind `-fobjc-arc-exceptions` `@try/@catch` and call-time `NSMethodSignature` validation in `CRKSend`.
- **Intentional Contract Changes (Charter Rules 2 & 9 — all updated in the same PR):**

| # | Contract Area | Before | After |
| --- | --- | --- | --- |
| 1 | Reads without Full Disk Access | `eventkit_limited` fallback (`exit 0`, dropped fields) | Fail closed `full_disk_access_required` (`exit 4`) |
| 2 | `fidelity` schema enum | Includes `"eventkit_limited"` | Removes `"eventkit_limited"` |
| 3 | Write Receipt timestamps | Local timezone offset | UTC (`Z`) ISO-8601 matching reads |
| 4 | Write Receipt `earlyReminders` | `{unit: "m", value: -15, label: "15m"}` | Shared `fromDelta` shape `{unit: "minute", value: 15, label: "15 minutes before" \| "after" \| "at due time"}` matching reads |
| 5 | `--dry-run` flags & receipts | Accepted on write verbs; `status: "dry_run"` | Removed across all Reminders write verbs and receipt schema (`--force` retained) |
| 6 | `move` flags & clone fields | `--allow-copy`, `allow_copy_required`, `previousId`, `subtaskIdMap`, `moveMethod: "clone_delete"` | Removed; same-account moves happen in place with identical UUIDs; unsupported shared-list moves reject pre-commit with `shared_list_move_unsupported` (`exit 2`) |
| 7 | `cobble doctor` `remindersRuntimeHealth` | Always-`false` `remStoreInstantiated`, `saveCalled` | Fields removed from DTO, `RemindersCoreModels`, `doctor`, and schema |
| 8 | `cobble reminders reap-smoke` | Hidden shipped CLI subcommand + schema target | Removed from shipped CLI, schema, and `cli-contract.md` |
| 9 | `--url` validation | `getaddrinfo` DNS + private-IP/localhost blocklist + 31 `safeAppSchemes` | Syntax check + `http`/`https` + 31 `safeAppSchemes` (no DNS, no private-IP/localhost blocklist) |
| 10 | `--url` storage field | Wrote both `richLinks` attachment and legacy EventKit plain `url` (`ZICSURL`) | Writes `richLinks` attachment only (drops legacy plain `url` duplication) |
| 11 | `--account` matching | Case-sensitive on `update`, case-insensitive elsewhere | Case-insensitive everywhere |
| 12 | Empty list ID (`""`) | Silently mapped to default list | Rejected explicitly with `list_not_found` (`exit 3`) |
| 13 | Not-found error codes | Inconsistent across reads/writes (`section_not_found` documented in `SKILL.md` but unthrown) | Aligned (`reminder_not_found`, `list_not_found`, `section_not_found`, `group_not_found`, `account_not_found`) thrown during Swift lookup, matching `SKILL.md` |

## Additional Resources

- [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md)
- [GLOSSARY.md](../../GLOSSARY.md)
- [ADR 0008 (superseded by ADR 0016)](../adr/0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md)
- [skills/reminders/SKILL.md](../../skills/reminders/SKILL.md)

## Future Improvements

- **Shared `SmithSQLite` cleanup & read-query filter pushdown:** Deferred to the Charter's end-of-charter cross-domain pass once all six domains finish pruning; only tune SQL `WHERE` pushdown if real latency measurements justify it (warm reads are currently 32–45 ms).
- **Semantic Index partial-read guard & `lastModifiedDate`:** Deferred to the Charter's `cobble-ml` / end-of-charter Semantic Index pass (`SearchHostSources+Domains.swift` checking `page.warnings`, plus exposing `ZLASTMODIFIEDDATE` on `ReminderRecord` and `reminderRecordSchema`).
- **SQLite STI column stability monitoring:** `ZREMCDOBJECT` uses Core Data single-table inheritance (STI) columns `ZREMINDER`…`ZREMINDER5` on macOS 27.2.1 (covered by `ZREMINDER`…`ZREMINDER9`); re-verify STI layout on future major macOS releases.

---

## Numbered Acceptance Scenarios

These scenarios define the checkable behavioral contract for automated unit/acceptance tests and live macOS verification:

1. **Single-save Reminder creation across public and private fields:** Running `cobble reminders create` with title, notes, timed or all-day due/start dates, priority, time/relative/location alarms, recurrence rule (with end date or count), **Early Reminder**, flag, urgent state, tags, **Section**, When Messaging handle, offline/local/app-link `--url`, PNG image attachment, and inline **Subtask** commits all fields in one `REMSaveRequest` save, returns one canonical uppercase UUID, joins `listTitle`/`account`, and verifies persisted public and private fields via fresh `REMStore` readback.
2. **Single-save Reminder updates and field clears:** Running `cobble reminders update` modifies or clears notes (empty `notesAsString` normalized to `nil`), start/due dates (UTC-normalized `startDateComponents` converted via its time zone on readback), priority, alarms, recurrence rules, flags, tags, **Sections**, and rich links in one `REMSaveRequest` save with zero `EventKit` write calls.
3. **Tag diff removal and replacement preserve untouched tag identity:** Automated tests assert `--remove-tag` and `--set-tags` replace-all pass the exact tag diff on `ReminderMutationSpec` (only `--clear-tags` sets `clearAllTags`); live macOS verification confirms `CRKMutateTags` looks up native `REMHashtag` objects by normalized name, calls `removeHashtag:` only on removed objects, and preserves untouched tags' native `objectID`.
4. **Completion, uncompletion, and recurring completion:** Automated tests assert `completed` sets/clears completion on `ReminderMutationSpec` and receipts reflect before/after state; live macOS verification confirms recurring completion commits with `setCloneCompletedRecurrentRemindersAtSave:YES`, preserves the completed occurrence, and verifies either rollover (same UUID open with advanced due/start date) or terminal completion (same UUID completed on the final bounded occurrence).
5. **Reminder deletion and Reminder List / List Group CRUD without EventKit:** `delete` removes a **Reminder** via `removeFromList` and verifies absence on fresh readback. `list-create`, `list-update` (title, color, emblem, emoji, **List Group** in one save), `list-pin`/`list-unpin`, `list-delete` (`removeFromParent`, enforcing `--force` on non-empty lists via `REMList.fetchRemindersCountWithError:`), and `group-delete --delete-lists` (`removeFromParent`, enforcing `--force` unconditionally even when child lists are empty) execute purely through `CReminderKit` and never touch Apple Calendar **Events**.
6. **Cross-list move behavior (in-place for single Reminders, Subtask trees, and standalone Subtasks):** Moving a top-level **Reminder** (with or without open and completed **Subtasks**, and with or without `--to-section`) between same-account unshared lists reparents the parent and all child **Subtasks** in place in one `REMSaveRequest` commit with identical canonical UUIDs. Moving a standalone **Subtask** detaches it (`removeFromParentReminder`) and moves it into the destination list in one commit with its identical UUID. Cross-account moves exit `2` (`cross_account_move_unsupported`); unsupported shared-list moves reject pre-commit via `supportsMoveAcrossSharedLists` (`shared_list_move_unsupported`, `exit 2`); any other boundary rejected by `remindd` fails closed with the underlying `ReminderKit` error domain/code (not classified as an **Uncertain Write**).
7. **Fail-closed SQLite-only reads without Full Disk Access; Reminders-only writes & target lookup:** Without Full Disk Access (even with Reminders Full Access), every SQLite-backed read command exits `4` (`full_disk_access_required`) with remediation guidance; no `eventkit_limited` fallback exists. Both `deleted` (on read scope `reminders:r` inside `RemindersSerialActor`) and all write commands succeed with Reminders Full Access alone (via injected `permissions:`/`deleted:` seams in tests), resolving UUID and list-scoped targets without full-store scans, including both open and completed items for 8+ hex ID prefixes so ambiguity never targets the wrong **Reminder**, and preserving full create list-selection precedence.
8. **Offline, local, VPN, and safe app-link `--url` acceptance:** Passing an offline, localhost, private-network `http://`/`https://` URL (`https://intranet.local/doc`, `http://localhost:3000/task`) or any of the 31 safe app-link schemes (`obsidian://open?vault=x`, `applenotes://note/123`, `message://...`) to `--url` succeeds via syntax + scheme validation without DNS (`getaddrinfo`) lookups; disallowed schemes (`javascript:`, `file:`, malformed URIs) exit `2` (`invalid_url`).
9. **Unified JSON shapes, timestamps, account matching, and error codes:** Both SQLite reads and **Write Receipts** emit UTC (`Z`) ISO-8601 timestamps and identical signed `earlyReminders` JSON (`before`/`after`/`at due time`). `--account` matches case-insensitively on every read and write command; empty list IDs exit `3` (`list_not_found`); not-found errors emit exact domain codes (`reminder_not_found`, `list_not_found`, `section_not_found`, `group_not_found`, `account_not_found`) matching [skills/reminders/SKILL.md](../../skills/reminders/SKILL.md).
10. **Call-time selector validation (narrow failure blast radius):** `preflightCapabilities` and `CRKCapabilityMask` no longer exist on bridge or store; `CRKErrorSelectorUnavailable` / `CRKErrorSignatureMismatch` map to `capability_unavailable` (`exit 5`); `#if DEBUG` `verifySelectorNamed:…` fails on a missing selector; and because `CRKSend` checks only invoked selectors (plus the once-per-bridge `mutation_readback` set), selector renames outside the Reminder record mapper (`templates`, `smart_lists`, `groups`) do not block basic `create`/`update`/`complete`/`delete` writes.
11. **Clean production surface (`doctor`, `reap-smoke`, `--dry-run`, `#if DEBUG` test hooks):** `cobble doctor` omits `remStoreInstantiated` and `saveCalled`; `cobble reminders reap-smoke` and its schema target do not exist; `--dry-run` flags, `--allow-copy`, and `status: "dry_run"` receipts are removed across Reminders write commands while `--force` guards remain enforced; `swift build -c release` succeeds with test-only bridge hooks gated behind `#if DEBUG`; custom **Smart List** and template read/write commands remain intact.

---

## Detailed Implementation Plan

This work lands as **one cohesive PR** with **one final build, lint, and test gate** (`swift build && swift build -c release && swift test && swiftlint lint --strict`). Slices 1–4 define the authoring order inside that branch so no throwaway compatibility shims are written.

### Interface Contracts

#### Verified macOS 27.2.1 `ReminderKit` Selector & Type-Encoding Table

All selectors below were live-introspected from `/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit` on macOS 27.2.1 (`B` = `BOOL`, `q` = `NSInteger`, `Q` = `NSUInteger`, `d` = `double`, `@` = `id`, `^` / `^@` = `NSError **`, `v` = `void`). **`CRKSignature` / `CRKSend` uses compact tokens** (return char + argument chars, omitting implicit `self`/`_cmd` offsets — e.g. `v@` for `v24@0:8@16`, `@d` for `@24@0:8d16`, `vd` for `v24@0:8d16`, `d` for `d16@0:8`), and **Slice 1 must add `case 'd':` (`double`) to both the argument switch and the return switch in `CRKSend`** (and exercise a `double` argument and return through `CRKSend` in tests). Note that `REMReminder` / `REMReminderChangeItem` forward `startDateComponents`, `priority`, `alarms`, `recurrenceRules`, `isCompleted`, and `completionDate` to `REMReminderStorage`, and `REMListChangeItem` forwards `setName:` to `REMListStorage` — probe and dispatch against the storage class where marked below. Add every new selector below to `probes[]` in `CReminderKitBridge.m` so `cobble doctor` reports exact broken selectors.

| Receiver Class | Kind | Selector | Native ABI / `CRKSend` Token | Purpose |
| --- | --- | --- | --- | --- |
| `REMStore` | `-` | `fetchDefaultListWithError:` | `@24@0:8^@16` / `@^` | Default **Reminder List** lookup |
| `REMList` | `-` | `fetchRemindersAndSubtasksWithError:` | `@24@0:8^@16` / `@^` | Candidate list fetch (open + completed + subtasks) |
| `REMList` | `-` | `fetchRemindersCountWithError:` | `@24@0:8^@16` / `@^` | Lightweight `--force` non-empty list count (`NSNumber *`) |
| `REMSaveRequest` | `-` | `addReminderWithTitle:toListChangeItem:` | `@32@0:8@16@24` / `@@@` | Top-level **Reminder** create |
| `REMSaveRequest` | `-` | `setCloneCompletedRecurrentRemindersAtSave:` | `v20@0:8B16` / `vB` | Enable native recurring completion cloning |
| `REMSaveRequest` | `-` | `saveSynchronouslyWithError:` | `B24@0:8^@16` / `B^` | Atomic commit (migrated to `CRKSend`) |
| `REMReminderChangeItem` | `-` | `setTitleAsString:` | `v24@0:8@16` / `v@` | Set title |
| `REMReminderChangeItem` | `-` | `setNotesAsString:` | `v24@0:8@16` / `v@` | Set or clear (`nil`) notes |
| `REMReminderChangeItem` | `-` | `setDueDateComponents:` | `v24@0:8@16` / `v@` | Set or clear (`nil`) due `NSDateComponents` (no hour/min => all-day) |
| `REMReminderStorage` | `-` | `setStartDateComponents:` | `v24@0:8@16` / `v@` | Set or clear (`nil`) start `NSDateComponents` |
| `REMReminderStorage` | `-` | `setPriority:` | `v24@0:8Q16` / `vQ` | Set `NSUInteger` priority (`0` none, `1` high, `5` medium, `9` low) |
| `REMReminderChangeItem` | `-` | `setCompleted:` | `v20@0:8B16` / `vB` | Complete (`YES`) / uncomplete (`NO`) |
| `REMReminderChangeItem` | `-` | `addAlarmWithTrigger:` | `@24@0:8@16` / `@@` | Attach date, relative, or location alarm |
| `REMReminderChangeItem` | `-` | `removeAllAlarms` | `v16@0:8` / `v` | Clear/replace alarms (selective update re-adds preserved kinds) |
| `REMReminderChangeItem` | `-` | `addRecurrenceRuleWithFrequency:interval:daysOfTheWeek:daysOfTheMonth:monthsOfTheYear:weeksOfTheYear:daysOfTheYear:setPositions:end:` | `@88@0:8q16q24@32@40@48@56@64@72@80` / `@qq@@@@@@@` | Add recurrence rule (including `setPositions`) |
| `REMReminderChangeItem` | `-` | `removeAllRecurrenceRules` | `v16@0:8` / `v` | Clear/replace recurrence rules |
| `REMReminderChangeItem` | `-` | `removeFromList` | `v16@0:8` / `v` | Delete **Reminder** |
| `REMReminderChangeItem` | `-` | `removeFromParentReminder` | `v16@0:8` / `v` | Detach standalone **Subtask** before top-level move |
| `REMReminderSubtaskContextChangeItem` | `-` | `addReminderChangeItem:` | `v24@0:8@16` / `v@` | Keep child **Subtasks** attached during cross-list reparent |
| `REMListChangeItem` | `-` | `addReminderChangeItem:` | `v24@0:8@16` / `v@` | Move **Reminder** into destination list |
| `REMListChangeItem` | `-` | `removeFromParent` | `v16@0:8` / `v` | Delete **Reminder List** (contained **Reminders** -> Recently Deleted) |
| `REMListStorage` | `-` | `setName:` | `v24@0:8@16` / `v@` | Rename **Reminder List** inside `updateListMetadata:` |
| `REMAlarmDateTrigger` | `-` | `initWithDateComponents:` / `dateComponents` | `@24@0:8@16` (`@@`) / `@16@0:8` (`@`) | Absolute date alarm trigger |
| `REMAlarmTimeIntervalTrigger` | `-` | `initWithTimeInterval:` / `timeInterval` | `@24@0:8d16` (`@d`) / `d16@0:8` (`d`) | Relative-offset alarm trigger (seconds, `double`) |
| `REMAlarmLocationTrigger` | `-` | `initWithStructuredLocation:proximity:` / `structuredLocation` / `proximity` | `@32@0:8@16q24` (`@@q`) / `@` / `q` | Geofence alarm trigger (`1` arriving, `2` leaving) |
| `REMStructuredLocation` | `-` | `initWithTitle:` / `setLatitude:` / `setLongitude:` / `setRadius:` | `@@` / `vd` (`d` getters) | Geofence location fields + readback getters (`title`, `latitude`, `longitude`, `radius`) |
| `REMRecurrenceDayOfWeek` | `+` | `dayOfWeek:weekNumber:` | `@32@0:8q16q24` / `@qq` | Recurrence weekday + ordinal (`1` Sun..`7` Sat) |
| `REMRecurrenceEnd` | `+` | `recurrenceEndWithEndDate:` / `recurrenceEndWithOccurrenceCount:` | `@@` / `@Q` | Recurrence end date or occurrence count |
| `REMReminderStorage` | `-` | `dueDateComponents` / `startDateComponents` / `priority` / `isCompleted` / `completionDate` / `alarms` / `recurrenceRules` / `allDay` | `@` / `Q` / `B` | Public-field readback getters |
| `REMAlarm` / `REMRecurrenceRule` | `-` | `trigger` / `frequency` / `interval` / `daysOfTheWeek` / `daysOfTheMonth` / `monthsOfTheYear` / `setPositions` / `recurrenceEnd` | `@` / `q` | Alarm & recurrence readback getters (including `setPositions`) |

#### Objective-C Bridge Surface (`Sources/CReminderKit/include/CReminderKitBridge.h`)

```objc
// Lightweight candidate DTO for --title/prefix target lookup (no N+1 XPC hydration)
NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKReminderCandidate)
@interface CRKReminderCandidateDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *listUUID;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, assign, readonly) BOOL isCompleted;
@property (nonatomic, copy, readonly, nullable) NSString *parentReminderUUID;
@end

// Extended single mutation spec (reminderUUID == nil => create; non-nil => update/complete/move/reparent)
NS_SWIFT_NAME(CRKReminderMutation)
@interface CRKReminderMutationSpec : NSObject
@property (nonatomic, copy, nullable) NSString *reminderUUID;          // nil for create
@property (nonatomic, copy) NSString *listUUID;                        // destination list for create, current list for update
@property (nonatomic, copy, nullable) NSString *reparentToListUUID;    // existing field: non-nil => single-save in-place cross-list move
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *notes;
@property (nonatomic, assign) BOOL clearNotes;
@property (nonatomic, copy, nullable) NSDateComponents *dueDateComponents;
@property (nonatomic, assign) BOOL clearDueDate;
@property (nonatomic, copy, nullable) NSDateComponents *startDateComponents;
@property (nonatomic, assign) BOOL clearStartDate;
@property (nonatomic, strong, nullable) NSNumber *priority;            // NSUInteger 0..9
@property (nonatomic, strong, nullable) NSNumber *completedState;      // @(YES)/@(NO); sets clone-on-save for recurring
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *replaceDateAlarms;   // nil => preserve existing date/relative alarms
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *replaceLocationAlarm;           // nil => preserve existing geofence alarm
@property (nonatomic, assign) BOOL clearAlarms;                                                     // clears date/relative alarms (preserves geofence unless clearLocation is also set)
@property (nonatomic, assign) BOOL clearLocation;                                                   // clears geofence alarms only (preserves date/relative alarms)
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *recurrenceRuleToSet;
@property (nonatomic, assign) BOOL clearRecurrence;
// Retained private fields: flaggedState, urgentState, earlyReminderToken, clearEarlyReminder,
// targetSectionUUID, clearSection, targetParentReminderUUID, promoteToTopLevel, subtasksToCreate,
// replaceAllTags, tagsToAdd, tagsToRemove, clearAllTags, richURLsToAdd, richURLsToReplaceAll,
// clearAllRichURLs, images, assignShareeUUID, assignOriginatorShareeUUID, clearAssignment,
// messagingPhones, messagingEmails, clearMessagingContact, beforeUUID, afterUUID, moveFirst, moveLast.
@end

// Dictionary key schemas shared by alarm fields / CRKReminderDTO.alarms and recurrenceRuleToSet / CRKReminderDTO.recurrenceRules:
// - Alarm dict:
//     kind: "absolute" | "relative" | "location"
//     dateComponents: NSDateComponents        (when kind == "absolute")
//     relativeOffsetSeconds: NSNumber(Double) (when kind == "relative")
//     locationTitle: NSString, latitude: NSNumber(Double), longitude: NSNumber(Double),
//     radius: NSNumber(Double), proximity: "arriving" | "leaving" (when kind == "location")
// - Recurrence dict:
//     frequency: "daily" | "weekly" | "monthly" | "yearly"
//     interval: NSNumber(Int)
//     daysOfTheWeek: NSArray<NSDictionary> (@{@"dayOfWeek": @(1..7), @"weekNumber": @(Int)})
//     daysOfTheMonth: NSArray<NSNumber>, monthsOfTheYear: NSArray<NSNumber>,
//     setPositions: NSArray<NSNumber> (e.g. @[@(-1)] for last workday)
//     endDate: NSDate (optional), occurrenceCount: NSNumber(UInt) (optional)

// CRKReminderDTO readback fields added: dueDateComponents, startDateComponents, allDay, alarms, recurrenceRules.
// Removed from CRKReminderDTO: daCalendarItemUniqueIdentifier.
// Removed from CRKRuntimeHealthDTO: supportedCapabilities, remStoreInstantiated, saveCalled.
// Removed from CRKListDTO / CRKSectionDTO: externalIdentifier, creationDate (supportsMoveAcrossSharedLists RETAINED).
// Removed types & methods: CRKCapabilityMask, CRKCloneResultDTO, preflightCapabilities:error:, orderedIDs:…,
// cloneReminderTreeUUID:…, CRKReminderBridge (CRKScheduleComparison).

// Core bridge operations (CRKReminderBridge (REMPrivateOperations)):
- (nullable CRKListDTO *)fetchDefaultListWithError:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)fetchListByUUID:(NSString *)listUUID
                                   error:(NSError * _Nullable * _Nullable)error;
- (nullable NSNumber *)fetchReminderCountInListUUID:(NSString *)listUUID
                                              error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKReminderCandidateDTO *> *)fetchReminderCandidatesInListUUID:(NSString *)listUUID
                                                                  includeCompleted:(BOOL)includeCompleted
                                                                             error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKReminderDTO *)applyReminderMutation:(CRKReminderMutationSpec *)spec
                                             error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteReminderUUID:(NSString *)reminderUUID
                inListUUID:(NSString *)listUUID
                     error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<NSString *> *)reorderReminderUUID:(NSString *)reminderUUID
                                           inListUUID:(NSString *)listUUID
                                   beforeReminderUUID:(nullable NSString *)beforeUUID
                                    afterReminderUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)createListNamed:(NSString *)title
                           inAccountUUID:(nullable NSString *)accountUUID
                         parentGroupUUID:(nullable NSString *)parentGroupUUID
                              appearance:(nullable CRKListAppearanceSpec *)appearance
                                   error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)updateListMetadata:(NSString *)uuid
                                      title:(nullable NSString *)title
                                      group:(nullable NSString *)group
                                 clearGroup:(BOOL)clear
                                 appearance:(nullable CRKListAppearanceSpec *)appearance
                                      error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteListUUID:(NSString *)listUUID
                 error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteGroupUUID:(NSString *)groupUUID
   deleteContainedLists:(BOOL)deleteContainedLists
                  error:(NSError * _Nullable * _Nullable)error;
// Retained: fetchListsWithError:, fetchGroupsWithError:, fetchSectionsInListUUID:error:,
// fetchSmartListsWithError:, fetchTemplatesWithError:, fetchDeletedRemindersWithError:,
// shareesInListUUID:error:, createSection/renameSection/deleteSection/reorderSection,
// setListPinned:…, createGroupNamed:…, updateGroupMetadata:…, reorderGroupUUID:…,
// createSmartList/updateSmartList/deleteSmartList/setSmartListPinned,
// createTemplate/applyTemplate/deleteTemplate, restoreDeletedReminderUUID:toListUUID:error:.

// Declared unconditionally in header; @implementation body guarded with #if DEBUG in CReminderKitBridge.m
@interface CRKReminderBridge (CRKTestHooks)
+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedReturnPrefix:(nullable NSString *)expectedReturnPrefix
      expectedArgumentCount:(NSInteger)expectedArgumentCount
                      error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)simulateExceptionNamed:(NSString *)exceptionName
                        reason:(NSString *)reason
                         error:(NSError * _Nullable * _Nullable)error;
@end
```

#### Unified Swift Store, Mutation Spec, Read Service & Write Service (`Sources/CobbleReminders/`)

```swift
// In Sources/CobbleReminders/RemindersStore.swift
// Replaces and deletes PrivateReminderMutationPlan, PublicReminderWriteSpec, and PublicReminderUpdateSpec.
// ReminderImageInput is made `public struct ReminderImageInput: Sendable, Equatable` to match `public var images`.
public struct ReminderCandidate: Sendable, Equatable {
    public var id: String
    public var listId: String
    public var title: String
    public var completed: Bool
    public var parentId: String?
}

public struct ReminderMutationSpec: Sendable, Equatable {
    public var reminderId: String? = nil        // nil => create; non-nil => update/complete/move/reparent
    public var listId: String
    public var reparentToListId: String? = nil
    public var title: String? = nil
    public var notes: String? = nil
    public var clearNotes: Bool = false
    public var due: ParsedReminderDate? = nil
    public var clearDue: Bool = false
    public var start: ParsedReminderDate? = nil
    public var clearStart: Bool = false
    public var priority: String? = nil
    public var completed: Bool? = nil
    public var replaceDateAlarms: [ReminderAlarmRecord]? = nil
    public var replaceLocationAlarm: ReminderAlarmRecord? = nil
    public var clearAlarms: Bool = false
    public var clearLocation: Bool = false
    public var recurrence: ReminderRecurrenceRecord? = nil
    public var clearRecurrence: Bool = false
    public var flagged: Bool? = nil
    public var urgent: Bool? = nil
    public var earlyReminder: String? = nil
    public var clearEarlyReminder: Bool = false
    public var sectionId: String? = nil
    public var clearSection: Bool = false
    public var parentId: String? = nil
    public var promoteToTopLevel: Bool = false
    public var subtasks: [ReminderSubtaskDraft] = []
    public var childDueComponents: [DateComponents?] = []
    public var addTags: [String] = []
    public var replaceTags: [String]? = nil
    public var removeTags: [String] = []
    public var clearTags: Bool = false
    public var addURLs: [String] = []
    public var replaceURLs: [String]? = nil
    public var clearURLs: Bool = false
    public var images: [ReminderImageInput] = []
    public var assignShareeId: String? = nil
    public var assignOriginatorId: String? = nil
    public var clearAssignment: Bool = false
    public var messagingPhones: [String] = []
    public var messagingEmails: [String] = []
    public var clearMessagingContact: Bool = false
    public var placement: ReminderPlacementSpec? = nil
}

/// Single Reminders write store seam confined inside RemindersSerialActor.
/// Note: ReminderListRecord carries an internal (non-encoded) `supportsMoveAcrossSharedLists: Bool`
/// populated from `CRKListDTO` (and configurable on fakes) so the pre-save shared-list guard can inspect it.
public protocol RemindersStore: Sendable {
    func lists() throws -> [ReminderListRecord]
    func list(id: String) throws -> ReminderListRecord?
    func defaultList() throws -> ReminderListRecord
    func reminderCount(inListId: String) throws -> Int
    func reminder(id: String, listId: String?) throws -> ReminderRecord?
    func reminderCandidates(inListId: String, includeCompleted: Bool) throws -> [ReminderCandidate]
    func applyReminderMutation(_ spec: ReminderMutationSpec) throws -> ReminderRecord
    func deleteReminder(id: String, listId: String) throws
    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String]
    func sharees(listId: String) throws -> [ReminderShareeRecord]

    func createList(title: String, account: String?, groupId: String?, appearance: ReminderListAppearanceInput?) throws -> ReminderListRecord
    func updateListMetadata(id: String, title: String?, groupId: String?, clearGroup: Bool, appearance: ReminderListAppearanceInput?) throws -> ReminderListRecord
    func setListPinned(id: String, pinned: Bool) throws
    func deleteList(id: String) throws

    func sections(listId: String) throws -> [ReminderSectionSummary]
    func createSection(title: String, listId: String) throws -> ReminderSectionSummary
    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary
    func deleteSection(id: String, listId: String) throws
    func reorderSection(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [ReminderSectionSummary]

    func groups() throws -> [ReminderGroupRecord]
    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord
    func updateGroupMetadata(id: String, title: String?, orderedListIds: [String]?) throws -> ReminderGroupRecord
    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws -> [ReminderGroupRecord]
    func deleteGroup(id: String, deleteLists: Bool) throws

    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)]
    func createSmartList(title: String, account: String?, filterData: Data, appearance: ReminderListAppearanceInput?) throws -> ReminderSmartListRecord
    func updateSmartList(id: String, title: String?, filterData: Data?, appearance: ReminderListAppearanceInput?) throws -> ReminderSmartListRecord
    func deleteSmartList(id: String) throws
    func setSmartListPinned(id: String, pinned: Bool) throws

    func templates() throws -> [ReminderTemplateRecord]
    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord
    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord
    func deleteTemplate(id: String) throws

    func deletedReminders() throws -> [DeletedReminderRecord]
    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord
}

// Post-change service initializers (Sources/CobbleReminders/RemindersService.swift):
public struct RemindersReadService: Sendable {
    public init(
        actor: RemindersSerialActor = RemindersSerialActor(),
        storesDirectory: URL? = nil,
        config: CobbleRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        permissions: (@Sendable () -> (fullDiskAccess: TCCGrantState, reminders: RemindersAccessStatus))? = nil,
        deleted: (@Sendable () throws -> [DeletedReminderRecord])? = nil
    )
}

public struct RemindersWriteService: Sendable {
    public init(
        actor: RemindersSerialActor = RemindersSerialActor(),
        store: (any RemindersStore)? = nil,
        permissions: (@Sendable () -> RemindersAccessStatus)? = nil,
        geocoder: (any RemindersGeocoder)? = nil,
        contactResolver: ContactResolver? = nil,
        config: CobbleRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    )
}
```

### Slice 1 — ADR Supersession, `CReminderKit` Unified Mutation Surface & Bridge Pruning

#### 1. `docs/adr/0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md` & `docs/adr/0001-domain-routes-and-module-layout.md` (Modify)
- **Proposed Changes:** Mark ADR 0008 `status: superseded` with a top changelog pointer to ADR 0016; update ADR 0001's Reminders summary line to reflect SQLite-only reads and single-backend `ReminderKit` writes.

#### 2. `docs/adr/0016-single-backend-reminderkit-writes-and-sqlite-only-reads.md` (Create)
- **Proposed Changes:** Record the cutover from two-phase `EventKit` + `ReminderKit` writes and `EventKit` fallback reads to SQLite-only reads and single-backend `CReminderKit` (`REMSaveRequest`) writes, referencing the live-verified macOS 27.2.1 selector table, Charter Rules 2 and 9 overrides, and call-time `CRKSend` selector validation.

#### 3. `Sources/CReminderKit/include/CReminderKitBridge.h` & `Sources/CReminderKit/Internal/REMPrivateDeclarations.h` (Modify)
- **Proposed Changes:**
  - Apply the exact Objective-C interface contract above (`CRKReminderCandidateDTO`, extended `CRKReminderMutationSpec`, `applyReminderMutation:` renamed from `applyPrivateMutation:`, `fetchDefaultListWithError:`, `fetchReminderCountInListUUID:error:`, `fetchReminderCandidatesInListUUID:includeCompleted:error:`, `deleteReminderUUID:inListUUID:error:`, `deleteListUUID:error:`, `updateListMetadata:` with nullable `title`, retained `reorderReminderUUID:` and `supportsMoveAcrossSharedLists`).
  - Delete `CRKCapabilityMask`, `supportedCapabilities`, `preflightCapabilities:error:`, `+orderedIDs:…`, `CRKCloneResultDTO`, `cloneReminderTreeUUID:…`, `CRKReminderBridge (CRKScheduleComparison)`, `CRKScheduleMatches`, `fetchReminderOrderInListUUID:`, `imagePathsToAdd`, `restoreEarlyReminderDeltas`, `earlyReminderDeltasForReminder:inStore:`, `nativeUUIDOfSavedEventKitReminder:`, `identityForPublicReminderUUID:`, `nativeUUIDsInListUUIDs:`, `daCalendarItemUniqueIdentifier`, four superseded list/group methods, unread snapshot fields (`externalIdentifier`, section `creationDate`), and `remStoreInstantiated`/`saveCalled`.
  - Internalize verbose DTO `initWith…` declarations; declare `verifySelectorNamed:…` and `simulateExceptionNamed:…` in `CRKReminderBridge (CRKTestHooks)`.
  - Declare all verified selectors from the table above in `REMPrivateDeclarations.h`.

#### 4. `Sources/CReminderKit/CReminderKitBridge.m` (Modify)
- **Proposed Changes:**
  - Update `probes[]`: remove the 4 dead probes (`daCalendarItemUniqueIdentifier`, `externalIdentifier`, `creationDate`, `fetchReminderWithDACalendarItemUniqueIdentifier:`), keep `supportsMoveAcrossSharedLists`, add probes for the newly introduced verified selectors, and tag the ~28–30 `CRKRecordFromNativeReminder` readback selectors as `mutation_readback` (verified once per bridge instance before any save). Remove `preflightCapabilities:error:` and `CRKCapabilityMask` bit-masking (keep `capabilityName` strings on probe rows for `cobble doctor`).
  - Replace repeated DTO `initWith…` implementations with concise internal factories; drop `supportedCapabilities`, `remStoreInstantiated`, `saveCalled`, `externalIdentifier`, and section `creationDate`.
  - Guard the `@implementation CRKReminderBridge (CRKTestHooks)` body behind `#if DEBUG` (returning `NO` + precondition error in release builds).

#### 5. `Sources/CReminderKit/REMPrivateOperations.m` (Modify)
- **Proposed Changes:**
  - Add `case 'd':` (`double`) to both the argument and return switches in `CRKSend`; preserve native `NSError` (`NSUnderlyingErrorKey`) on `CRKSend` failure; migrate all remaining direct typed sends (`saveSynchronouslyWithError:`, section ops, readback helpers) onto `CRKSend` and remove the `caps` parameter from `CRKOperation`.
  - Update `CRKCommitVerified` so it attaches `mutationId` (triggering **Uncertain Write** in Swift) **only after** `saveSynchronouslyWithError:` returns `YES` and fresh-store readback fails (a clean `NO` rejection from `remindd` returns a normal error with `NSUnderlyingErrorKey`), and so it opens a fresh `REMStore` after acknowledgement (failing cleanly if opening fails) and passes that fresh `REMStore` into every reminder and container verifier closure.
  - Rename `applyPrivateMutation:` -> `applyReminderMutation:` handling create (`reminderUUID == nil`) and update/complete/reparent/move-to-section (`reminderUUID != nil`) in one `REMSaveRequest`:
    - Public fields: title, notes (empty `notesAsString` normalized to `nil`), timed/all-day start & due `NSDateComponents`, `NSUInteger` priority on `REMReminderStorage`, selective alarms (`replaceDateAlarms` / `replaceLocationAlarm` / `clearAlarms` / `clearLocation` preserving untouched alarm kinds), recurrence rules + `setPositions` + end date/count, `removeAllRecurrenceRules`, `setCompleted:` + `setCloneCompletedRecurrentRemindersAtSave:YES` for recurring **Reminders**.
    - Private fields: flag, urgent state, **Early Reminders**, When Messaging handles, `CRKMutateTags` local replacement (map lowercased tag name -> live `REMHashtag` object from `hashtagContext.hashtags`, call `removeHashtag:` with each dropped `REMHashtag` object and `addHashtagWithType:name:` for added tags; `removeAllHashtags` only on `clearAllTags`), rich URLs, decoded images, **Section** membership and sibling ordering (targeting `spec.listUUID` and the newly created UUID on `create`, or `spec.reparentToListUUID ?: old.listUUID` and `old.uuid` on update/move), inline **Subtask** creation, and in-place cross-list reparenting (`addReminderChangeItem:` + `subtaskContext.addReminderChangeItem:` for every open/completed child **Subtask**, or `removeFromParentReminder` + `addReminderChangeItem:` for a standalone **Subtask**).
    - Extend `CRKCommitVerified` readback (`CRKApply`) with `CRKExpect` checks for title, notes, due/start components, priority, completed state, alarms by value (including preserved untouched kinds), recurrence rule (including `setPositions`), and recurring completion (accepting either rollover — same UUID open with due/start advanced — or terminal completion — same UUID completed on the final bounded occurrence).
  - Repoint `CRKRecordFromNativeReminder`'s Early Reminder fetch directly to static `CRKEarlyReminderDeltas(item, store)` (dropping the public `earlyReminderDeltasForReminder:inStore:` wrapper).
  - Implement `fetchDefaultListWithError:`, `fetchListByUUID:error:`, `fetchReminderCountInListUUID:error:`, `fetchReminderCandidatesInListUUID:includeCompleted:error:`, `deleteReminderUUID:inListUUID:error:` (`removeFromList` + absence readback), and `deleteListUUID:error:` (`removeFromParent` + absence readback).
  - Extend `updateListMetadata:…` with nullable `title` (setting `REMListStorage.setName:`), confirm `deleteGroupUUID:deleteContainedLists:error:` removes child **Reminder Lists** via `REMListChangeItem.removeFromParent`, and keep the 14-line `reorderReminderUUID:` wrapper.
  - Delete dead and EventKit-era helpers (`+orderedIDs:…`, `CRKIndexNativeReminder`, `CRKClone`, `CRKVerifyCopy`, `CRKEqual`, `fetchReminderOrderInListUUID:`, `imagePathsToAdd`, `restoreEarlyReminderDeltas`, `earlyReminderDeltasForReminder:inStore:`, `nativeUUIDOfSavedEventKitReminder:`, `identityForPublicReminderUUID:`, `nativeUUIDsInListUUIDs:`, `cloneReminderTreeUUID:…`, and the four superseded list/group primitives).

#### 6. `Sources/CReminderKit/CRKScheduleComparison.m` (Delete)
- **Proposed Changes:** Delete completely (`191` lines).

### Slice 2 — Retire EventKit Writes, Flatten `Writes/`, and Collapse into `RemindersWriteService`

#### 7. Deleted Swift Production Files (Delete — 20 Swift files; 21 total with `CRKScheduleComparison.m`)
1. `Sources/CobbleReminders/Reads/LimitedEventKitReader.swift`
2. `Sources/CobbleReminders/RemindersPublicWriteStore.swift`
3. `Sources/CobbleReminders/Writes/Public/LiveEventKitRemindersStore.swift`
4. `Sources/CobbleReminders/Writes/Public/LiveEventKitRemindersStore+Verification.swift`
5. `Sources/CobbleReminders/Writes/Public/EventKitReminderMapping.swift`
6. `Sources/CobbleReminders/Writes/Public/EventKitRecurrenceMapping.swift`
7. `Sources/CobbleReminders/Writes/Public/ReminderAlarmMutation.swift`
8. `Sources/CobbleReminders/Writes/Public/ReminderReadbackMatching.swift`
9. `Sources/CobbleReminders/Writes/Public/RemindersPublicWriteCoordinator.swift`
10. `Sources/CobbleReminders/Writes/Public/RemindersPublicWriteCoordinator+Batches.swift`
11. `Sources/CobbleReminders/Writes/Public/RemindersPublicWriteCoordinator+Lists.swift`
12. `Sources/CobbleReminders/Writes/Private/RemindersThreePhaseCoordinator.swift`
13. `Sources/CobbleReminders/Writes/Private/RemindersSplitIdentityIndex.swift`
14. `Sources/CobbleReminders/Writes/Private/ReminderListExtras.swift`
15. `Sources/CobbleReminders/Writes/Private/ReminderMutationVerification.swift`
16. `Sources/CobbleReminders/Writes/Private/ReminderPrivatePlan.swift`
17. `Sources/CobbleReminders/Writes/Private/ReminderURLValidator.swift`
18. `Sources/CobbleReminders/Writes/Private/RemindersContainerWriteCoordinator.swift`
19. `Sources/CobbleReminders/Writes/Private/RemindersMoveCoordinator.swift`
20. `Sources/CobbleReminders/Writes/RemindersSmokeReaper.swift`

#### Symbols Relocated Out of Deleted Files Before Deletion

| Symbol(s) | Current Deleted File | Destination (or Disposition) |
| --- | --- | --- |
| `ParsedReminderDate` | `RemindersPublicWriteStore.swift` | `Writes/RemindersDateParser.swift` |
| Shared date/priority/color mapping helpers | `Writes/Public/EventKitReminderMapping.swift` | `RemindersDateParser.swift` & `RemindersCoreModels.swift` |
| `NativeUncertainWrite`, `ContainerReceipt`, `container(_:)`, `section`, `ReminderFieldChange.order` | `Writes/Private/RemindersContainerWriteCoordinator.swift` | `Writes/RemindersWriteSupport.swift` (internal helpers on `RemindersWriteService`, without `capability:`/`dryRun:`) |
| `ReminderImageInput`, tag/Early Reminder/conflict validation, `validateHierarchy`, sharee resolution, `messagingHandles`, `match` | `Writes/Private/ReminderPrivatePlan.swift` | `RemindersStore.swift` (`public struct ReminderImageInput`) & `Writes/RemindersPreWriteValidation.swift` |
| `ReminderBatchRequest` | `Writes/Public/RemindersPublicWriteCoordinator+Batches.swift` | `RemindersRequests.swift` |
| `scopedList`, `uncertain`, `ReminderPlacementSpec.resolving`/`.validate`, `ReminderRecord.merging` | `Writes/Private/RemindersThreePhaseCoordinator.swift` | `Writes/RemindersWriteSupport.swift` |
| `requireAccess`, `resolveLocation`, `listIds` | `Writes/Public/RemindersPublicWriteCoordinator.swift` | `Writes/RemindersWriteSupport.swift` (using injected `permissions:` closure) |
| `PublicReminderWriteSpec`, `PublicReminderUpdateSpec`, `PrivateReminderMutationPlan`, `listExtras`, `commitList` | `RemindersPublicWriteStore.swift`, `RemindersPrivateWriteStore.swift`, `ReminderListExtras.swift` | Deleted (replaced by `ReminderMutationSpec` and single-save `createList`/`updateListMetadata`) |

#### 8. Flat `Sources/CobbleReminders/Writes/` File Renames, Moves & New Verb Files (`old -> new`)
- `Sources/CobbleReminders/RemindersPrivateWriteStore.swift` -> `Sources/CobbleReminders/RemindersStore.swift`
- `Sources/CobbleReminders/Writes/Private/LiveCRKRemindersPrivateStore.swift` -> `Sources/CobbleReminders/Writes/LiveCRKRemindersStore.swift`
- `Sources/CobbleReminders/Writes/Private/CRKRecordMapping.swift` -> `Sources/CobbleReminders/Writes/CRKRecordMapping.swift`
- `Sources/CobbleReminders/Writes/Private/ReminderAppearanceCatalog.swift` -> `Sources/CobbleReminders/Writes/ReminderAppearanceCatalog.swift`
- `Sources/CobbleReminders/Writes/Private/ReminderSubtaskDraft+Parsing.swift` -> `Sources/CobbleReminders/Writes/ReminderSubtaskDraft+Parsing.swift`
- `Sources/CobbleReminders/Writes/Private/SmartListFilterCodec.swift` -> `Sources/CobbleReminders/Writes/SmartListFilterCodec.swift`
- `Sources/CobbleReminders/Writes/Private/RemindersWriteService+Groups.swift` -> `Sources/CobbleReminders/Writes/RemindersWriteService+Groups.swift` *(Modify)*
- `Sources/CobbleReminders/Writes/Private/RemindersWriteService+Lists.swift` -> `Sources/CobbleReminders/Writes/RemindersWriteService+Lists.swift` *(Modify — owns list create/update/delete/pin; Section verbs move to `+Sections.swift`)*
- `Sources/CobbleReminders/Writes/Private/RemindersWriteService+SmartLists.swift` -> `Sources/CobbleReminders/Writes/RemindersWriteService+SmartLists.swift` *(Modify)*
- `Sources/CobbleReminders/Writes/Private/RemindersWriteService+Templates.swift` -> `Sources/CobbleReminders/Writes/RemindersWriteService+Templates.swift` *(Modify — `restore` moves to `+Sections.swift`)*
- `Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift` -> `Sources/CobbleReminders/Writes/LocationTriggerResolver.swift`
- `Sources/CobbleReminders/Writes/Public/RecurrenceBuilder.swift` -> `Sources/CobbleReminders/Writes/RecurrenceBuilder.swift` *(kept — pure Swift `--repeat` parser)*
- `Sources/CobbleReminders/Writes/Public/ReminderChanges.swift` -> `Sources/CobbleReminders/Writes/ReminderChanges.swift`
- `Sources/CobbleReminders/Writes/Public/RemindersDateParser.swift` -> `Sources/CobbleReminders/Writes/RemindersDateParser.swift`
- `Sources/CobbleReminders/Writes/Public/RemindersPublicPreWriteValidation.swift` -> `Sources/CobbleReminders/Writes/RemindersPreWriteValidation.swift`
- `Sources/CobbleReminders/Writes/Public/RemindersWriteTargets.swift` -> `Sources/CobbleReminders/Writes/RemindersWriteTargets.swift`
- New direct `RemindersWriteService` extension files: `Writes/RemindersWriteSupport.swift` (re-homed helpers), `Writes/RemindersWriteService+Reminders.swift` (create/update/complete/delete + case-insensitive `--account` target lookup), `Writes/RemindersWriteService+MoveAndOrder.swift` (move/reorder), and `Writes/RemindersWriteService+Sections.swift` (sections moved from `+Lists.swift` + `restore` moved from `+Templates.swift`).

#### 9. `RemindersDomainDescriptor.swift`, `RemindersRuntimeSupport.swift`, `RecurrenceWeekday.swift` (Modify)
- **Proposed Changes:**
  - `RemindersDomainDescriptor.swift`: Retain existing ~20-line `EKEventStore` TCC status and `requestFullAccessToReminders` methods as the sole `EventKit` dependency in the module.
  - `RemindersRuntimeSupport.swift`: Retain `CRKErrorSelectorUnavailable` / `CRKErrorSignatureMismatch` -> `capability_unavailable` (`exit 5`); delete `RemindersEventKitFallbackReading`, `RemindersSerialActor.checkQueueIsolation()`, and `remStoreInstantiated`/`saveCalled` projection; wrap bridge test-hook wrappers in `#if DEBUG`; align not-found error helpers.
  - `RecurrenceWeekday.swift`: Strip `import EventKit`, `eventKitDay(in:)`, and `tokens(from:)` (`EKRecurrenceRule` parameter).

#### 10. `RemindersStore.swift`, `LiveCRKRemindersStore.swift`, `CRKRecordMapping.swift`, `RemindersPreWriteValidation.swift`, `RemindersWriteTargets.swift`, `ReminderChanges.swift`, `SmartListFilterCodec.swift`, and `RemindersWriteService+{Groups,Lists,SmartLists,Templates}.swift` (Modify)
- **Proposed Changes:**
  - `RemindersStore.swift` & `LiveCRKRemindersStore.swift`: Implement exact `RemindersStore` contract above (including `list(id:)` and `public struct ReminderImageInput`); delete `preflightCapabilities`, `resolveCanonicalAndAliasIds`, `nativeIdentifiers`, `cloneReminderTree`, `reminderDetails`, `listDetails`, `checkedDetails`, `updateListAppearance`, and the four superseded list/group methods; enrich returned `ReminderRecord`s with `listTitle`/`account` via targeted `fetchListByUUID:` and optional `parentTitle` via targeted `fetchReminderByUUID:` (no full `store.lists()` scan on UUID writes); carry `supportsMoveAcrossSharedLists` from `CRKListDTO` onto `ReminderListRecord` (internal non-encoded property) so the pre-save guard inspects it cleanly.
  - `CRKRecordMapping.swift`: Map all public + private readback fields from `CRKReminderDTO` (converting UTC-normalized `startDateComponents` using its time zone, normalizing empty `notesAsString` to `nil`, emitting UTC `Z` timestamps and shared signed `ReminderEarlyAlertRecord.fromDelta(unit:count:)` JSON, mapping `setPositions` on recurrence rules, and mapping `supportsMoveAcrossSharedLists` onto `ReminderListRecord`). Delete dual-format restore parser and EventKit alias mapping. Reuse shared priority-band helper in `RemindersCoreModels.swift`.
  - `RemindersPreWriteValidation.swift`: Consolidate pre-write validation; validate `--url` with URL syntax plus scheme allowlist (`http`, `https`, and the 31 `safeAppSchemes` as one `Set<String>` literal — no DNS, no IP/localhost blocklist).
  - `RemindersWriteTargets.swift`: Delete unused `RemindersWriteTargets.list`; resolve targets using the 3-tier `REMStore` lookup table above (`reminder(id:listId:)` and `reminderCandidates(inListId:includeCompleted:)`, always including both open and completed candidates for 8+ hex ID prefixes so ambiguity never targets the wrong **Reminder**), preserve create list-selection precedence (`--list` -> configured `defaultList` -> parent's owning list -> `defaultList()`), throw typed not-found codes (`reminder_not_found`, `list_not_found`, `section_not_found`, `group_not_found`, `account_not_found`), and reject empty list IDs with `list_not_found` (`exit 3`).
  - `ReminderChanges.swift`: Diff before/after `ReminderRecord` DTOs directly (removing `PublicReminderWriteSpec` / `PublicReminderUpdateSpec` / `PrivateReminderMutationPlan` and `dryRun` branches).
  - `RemindersWriteService+{Groups,Lists,SmartLists,Templates}.swift`: Drop all `publicWrites.*`, `capability:`, and `dryRun:` calls; call `store` and `RemindersWriteSupport` helpers directly; move list create/update/delete (`--force` via `store.reminderCount(inListId:)`) into `+Lists.swift`, keep unconditional `--force` on `group-delete --delete-lists` in `+Groups.swift`, and move Section verbs + `restore` into `+Sections.swift`.
  - `SmartListFilterCodec.swift`: Deduplicate shared Smart List filter guard helpers.

#### 11. `RemindersRequests.swift`, `RemindersCoreModels.swift`, `RemindersModels.swift`, `RemindersReceipts.swift` (Modify)
- **Proposed Changes:** Replace ~260 lines of manual `self.x = x` boilerplate on public request structs with `public var` fields + defaults and minimal cross-module `public init`s (`public init() {}` or required-arg `public init`s) so the separate `cobble` target constructs `ReminderCreateRequest` / `ReminderUpdateRequest` cleanly; delete `dryRun` fields from request structs and `ReminderWriteReceipt` (removing `"dry_run"` receipt status); remove `--allow-copy` / `previousId` / `subtaskIdMap` / `moveMethod` clone fields; remove `remStoreInstantiated` and `saveCalled` from `RemindersRuntimeHealth` (`RemindersCoreModels.swift`); add shared priority-band helper and `ReminderEarlyAlertRecord.fromDelta(unit:count:)` to `RemindersCoreModels.swift`; add internal non-encoded `supportsMoveAcrossSharedLists` to `ReminderListRecord`; drop `eventkit_limited` from fidelity enum.

### Slice 3 — SQLite-Only Reads, CLI, Schemas & Docs Cleanup

#### 12. `Sources/CobbleReminders/RemindersService.swift` & `Sources/CobbleReminders/Reads/RemindersReadExecutor.swift` (Fold & Delete `RemindersReadExecutor.swift`)
- **Proposed Changes:** Fold `RemindersReadExecutor` directly into `RemindersReadService` extensions; delete `RemindersReadExecutor.swift`. Update `RemindersReadService.init` to the exact signature above (dropping `fallbackReader`/`deletedReader` and accepting `deleted:` closure). Fail closed (`full_disk_access_required`, `exit 4`) when Full Disk Access is absent. Update `RemindersWriteService.init` to the exact signature above (accepting `store:` and `permissions:`, removing `publicWrites` and `reapSmokeOrphans`).

#### 13. `Sources/CobbleReminders/Reads/RemindersSQLiteDatabase.swift`, `RemindersSQLiteReader.swift`, `RemindersAccessPolicy.swift` (Modify)
- **Proposed Changes:**
  - `RemindersSQLiteDatabase.swift`: Use `SmithSQLite` typed rows directly (remove duplicate row dictionary and scalar enum copy) while retaining Reminders-specific UUID/JSON/flag/text-or-blob accessors.
  - `RemindersSQLiteReader.swift`: Reuse shared priority-band helper from `RemindersCoreModels.swift`.
  - `RemindersAccessPolicy.swift`: Emit exact `list_not_found` / `section_not_found` / `account_not_found` error codes (case-insensitive `--account` matching is already present here; write-side case-insensitive matching moves to `RemindersWriteService+Reminders.swift`).

#### 14. `Sources/cobble/RemindersCommand.swift`, `RemindersWriteCommands.swift`, `RemindersAdvancedWriteCommands.swift`, `RemindersContainerWriteCommands.swift`, `RemindersReadCommands.swift` (Modify)
- **Proposed Changes:** Remove `ReapSmoke` subcommand; remove `@Flag var dryRun` across every Reminders write command; drop `dryRun:` from `remindersWrite` in `RemindersCommand.swift` and pass `dryRun: false` to `CommandRoute.write(to: CobbleRemindersDomain.descriptor, dryRun: false)` inside it; remove `--allow-copy` from `move`; extract one shared `ArgumentParser` `@OptionGroup` for overlapping location flags across `RemindersWriteCommands.swift` and `RemindersAdvancedWriteCommands.swift`.

#### 15. `Sources/CobbleSchemas/SchemaDescriptors+Apps.swift`, `skills/reminders/SKILL.md`, `docs/designs/cli-contract.md`, `UPSTREAM_DONORS.md`, `README.md` (Modify)
- **Proposed Changes:**
  - `SchemaDescriptors+Apps.swift`: Consolidate repeated verb lists, remove `"reap-smoke"` target and `reminderReapSmokeSchema`, remove `"eventkit_limited"` from `fidelity`, remove `"dry_run"` / `dryRun` / clone move fields from `reminderWriteReceiptSchema`, remove `remStoreInstantiated` and `saveCalled` from `doctor`'s `remindersRuntimeHealth` schema, and confirm unified `earlyReminders` schema.
  - `skills/reminders/SKILL.md`: Document SQLite-only Full Disk Access reads, Reminders-Full-Access-only single-save `ReminderKit` writes, removal of `--dry-run` (retaining `--force` on non-empty `list-delete` and unconditional `--force` on `group-delete --delete-lists`), single-save in-place moves (no `--allow-copy`; `shared_list_move_unsupported`), supported `--url` schemes (`http`/`https` + safe app deep links), exact aligned error codes, and remove the unverified `<5 ms` latency claim.
  - `docs/designs/cli-contract.md`: Update subcommand counts (`126` leaf, `2` hidden, `reminders` `29`), update S-06 Reminders read fallback requirement to fail-closed `exit 4`, and remove references to deleted Reminders file paths.
  - `UPSTREAM_DONORS.md`: Update donor file paths for moved/deleted Reminders files and point ADR 0008 -> ADR 0016.
  - `README.md`: Update Reminders passages describing two-phase EventKit writes, the EventKit fallback reader, and `--dry-run` examples. *(Leave `CODING_STANDARDS.md` untouched; its `--dry-run` line is the cross-domain Write Lane rule still valid for other domains.)*

### Slice 4 — Exact Test Suite Deletions, Updates & Scenario Mapping

#### 16. Deleted Test Files (Delete — 6 files)
1. `Tests/CobbleRemindersTests/RemindersSmokeReaperTests.swift`
2. `Tests/CobbleRemindersTests/RemindersSplitIdentityEdgeTests.swift`
3. `Tests/CobbleRemindersTests/RemindersClonedScheduleTests.swift`
4. `Tests/CobbleRemindersTests/RemindersUnreadableScheduleTests.swift`
5. `Tests/CobbleRemindersTests/RemindersMoveRecoveryTests.swift`
6. `Tests/CobbleRemindersTests/RemindersScheduleFixtures.swift`

#### 17. Per-File Modified Test Disposition & Scenario Mapping

| Test File | Disposition & Exact Changes | Scenarios Covered |
| --- | --- | --- |
| `RemindersWriteTestDoubles.swift`, `RemindersEdgeCaseTestDoubles.swift` | **Rewrite fakes:** Replace EventKit/split/dry-run/reaper doubles (`StubDeletedRemindersReader`, `SplitIdentityPrivateStore`, `UnverifiedUpdatePublicStore`) with unified `FakeRemindersStore` conforming to `RemindersStore` (including `reminderCount`, `reminderCandidates`, `applyReminderMutation`). | All write scenarios |
| `RemindersPublicWritesUnitTests.swift` | **Modify:** Delete EventKit mapping, `ReminderAlarmMutation`, `dryRun: true`, and "private-only fields refused" tests; port date parser, `--repeat` validation, `permissions:` denied gate, geocoder label, `uncomplete --title`, and mixed-alarm preservation (`--clear-location` keeping time alarms, `--alarm` keeping geofences) tests onto `FakeRemindersStore` + `RemindersWriteService`. | 1, 2, 7 |
| `RemindersPublicWritesAcceptanceTests.swift` | **Modify:** Delete inline `FakePublicRemindersStore`; assert single `applyReminderMutation` call for create/update/complete, create destination precedence (`--list` -> config `defaultList` -> parent list -> system default), `deleteReminder`, single-save `list-create`/`list-update`/`list-delete` (`--force` on non-empty list via `reminderCount`), and targeted `listTitle`/`account`/`parentTitle` joins (exercising a child whose parent and list titles differ). | 1, 2, 5, 9 |
| `RemindersPrivateWritesUnitTests.swift`, `RemindersPrivateWritesAcceptanceTests.swift` | **Modify:** Migrate inline fakes to `FakeRemindersStore`; update `ReminderURLValidator.validate` tests to `RemindersPreWriteValidation` covering `http://localhost:3000`, `https://intranet.local/doc`, safe app links (`obsidian://`, `applenotes://`, `message://`), and disallowed schemes (`javascript:`, `file:`); assert tag diff specs (`--remove-tag`, `--set-tags`, `--clear-tags`), single-save same-account moves (single, parent+subtasks+section, standalone subtask), `cross_account_move_unsupported`, both `supportsMoveAcrossSharedLists == true` and `false` (`shared_list_move_unsupported`), unconditional `--force` on `group-delete --delete-lists` (even with empty child lists), and Smart List / Template writes. | 1, 3, 5, 6, 8, 11 |
| `RemindersRecurrenceRoundTripTests.swift` | **Rewrite (remove EventKit):** Replace `EventKitReminderMapping` round-trip calls with `RecurrenceBuilder` -> `recurrenceRuleToSet` dictionary (including `setPositions: [-1]` last-workday case) -> `CRKRecordMapping` round-trip tests. | 1, 2 |
| `RemindersWriteReadbackEdgeTests.swift` | **Rewrite:** Delete 15 tests calling deleted `ReminderReadbackMatching`; add tests for notes `""` -> `nil` normalization, UTC `startDateComponents` timezone conversion, unified UTC `Z` + signed `earlyReminders` receipt parity, and clean `NO` save rejection retaining native domain/code without becoming an **Uncertain Write**. | 2, 6, 9 |
| `RemindersRecurringCompletionEdgeTests.swift` | **Rewrite:** Replace 4 `LiveEventKitRemindersStore` verifier tests with `RemindersWriteService.setCompleted` tests asserting `ReminderMutationSpec.completed` and before/after receipt diffing (both rollover and terminal bounded-recurrence completion verified in Verification Plan). | 4 |
| `RemindersLazyAlertEdgeTests.swift` | **Rewrite:** Replace 4 deleted `earlyReminderDeltas(for:in:)` / `nativeUUID(ofSavedEventKitReminder:)` cases with unified signed `earlyReminders` JSON parity assertions (negative/before, positive/after, zero/at due time) across SQLite read and `CRKRecordMapping`. | 9 |
| `RemindersListExclusionEdgeTests.swift` | **Modify:** Delete `reapSmokeOrphans()` tests; migrate `deletedReader:` injection tests to `RemindersReadService(deleted:)` closure; assert `excludeLists` enforcement using targeted `listTitle` join. | 7, 9 |
| `RemindersPermissionsAcceptanceTests.swift`, `RemindersPermissionsUnitTests.swift`, `RemindersReadsAcceptanceTests.swift`, `RemindersReadAndPreviewEdgeTests.swift`, `RemindersTargetedGetTests.swift`, `CLIContractRemindersAcceptanceTests.swift` | **Modify:** Remove `CountingFallbackReader`/`CountingDeletedReader`, `LiveEventKitRemindersStore`, and dry-run preview tests; invert `eventkit_limited` exit-0 assertions to fail-closed `exit 4` (`full_disk_access_required`); remove `remStoreInstantiated`/`saveCalled` assertions; add `deleted:` closure (read scope `reminders:r`) and store-wide `--title`/prefix candidate-fetch tests (including open+completed prefix ambiguity check); assert case-insensitive `--account`, empty list ID (`list_not_found`, `exit 3`), and aligned not-found codes. | 7, 9, 11 |
| `RemindersRuntimeBridgeUnitTests.swift`, `RemindersRuntimeBridgeAcceptanceTests.swift` | **Modify:** Delete `checkQueueIsolation()` test and `remStoreInstantiated`/`saveCalled` assertions; keep `!health.capabilities.isEmpty`; wrap only individual `@Test`s calling `verifySelectorNamed:` / `simulateExceptionNamed:` in `#if DEBUG`; assert `CRKErrorSelectorUnavailable`/`SignatureMismatch` -> `capability_unavailable` (`exit 5`) and exercise a `double` argument/return through `CRKSend`. | 10, 11 |
| `RemindersShippedSkillAndDocsAcceptanceTests.swift` | **Modify:** Flip `--dry-run` presence check to assert `--dry-run` and `reap-smoke` are absent from `skills/reminders/SKILL.md` while `--force`, safe app links, and aligned error codes are documented. | 8, 9, 11 |
| `Tests/CobbleMLBoundaryTests/MapsSlice1AcceptanceTests.swift` | **Modify (1 line):** Update `LocationTriggerResolver.swift` path from `Writes/Public/LocationTriggerResolver.swift` to `Writes/LocationTriggerResolver.swift`. | Build/boundary gate |
| `Tests/CobbleNotesTests/NotesDomainRegistrationTests.swift` | **Modify:** Remove assertion checking `Sources/CobbleReminders/Writes/RemindersSmokeReaper.swift` (leave Notes reaper assertion until Notes PR lands). | 11 |
| `Tests/CobbleSchemaContractTests/SchemaContractTests.swift`, `SchemaContractTests+Cases.swift`, `OutputTokenBudgetTests.swift`, `ReviewerVerifierFixesAcceptanceTests.swift` | **Modify:** Remove `reap-smoke`, `eventkit_limited`, `dry_run`, clone-move, and `remStoreInstantiated`/`saveCalled` schema fixture expectations. | 11 |

### Verification Plan

- **Compilation, Release Build & Linting:** `swift build && swift build -c release && swift test && swiftlint lint --strict` (zero errors, zero warnings), covering `CobbleRemindersTests`, `CobbleSchemaContractTests`, `CobbleNotesTests`, `CobblePhotosTests`, `CobbleMLBoundaryTests`, and `SmithCoreTests`.
- **Signed Host Install:** `scripts/install-macos.sh --no-link-skills --with-tts` (using the installer's default signer or the operator's configured `--sign-identity`) and verify `cobble doctor` (`healthy: true`, no `remStoreInstantiated`/`saveCalled`, all new selector probes green).
- **Live macOS Verification (disposable `[TEST - ...]` lists on real iCloud Reminders; clean up when ready via `cobble reminders list-delete <id> --force`):** Exercise single-save create/update/clear (including `http://localhost:3000`, `obsidian://` app link, PNG image, When Messaging, **Early Reminder**, mixed time+geofence alarms + selective `--clear-location`, recurrence with `setPositions` / end date, **Subtask**), `--remove-tag` and `--set-tags` diffing (preserving untouched tag `objectID`), recurring completion (both rollover and final bounded occurrence), single-save parent + **Subtasks** + `--to-section` move, standalone **Subtask** promote + move, `list-create`/`list-update`/`list-delete` (confirming `--force` guard + Recently Deleted recovery), `group-delete --delete-lists` (unconditional `--force`), `cobble reminders list`/`get` readback parity, and `cobble screen` visual check.

---

*Drafted with EGM*
