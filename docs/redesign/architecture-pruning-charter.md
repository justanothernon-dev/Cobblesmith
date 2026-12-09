# Cobblesmith Architecture Pruning Charter

- **Author:** justanothernon-dev
- **Status:** Proposed
- **Date:** 2026-12-09

---

## Overview

A two-round architecture audit inspected six Cobblesmith areas at checkout `a4853c9efae2ac884a2bd736dac4f51ff0b2f356`: Reminders, Photos, Notes, Calendar/Phone/Core, Maps/Contacts/Screen/Mail, and `cobble-ml`. Each domain gets its own standalone redesign document and pull request in `docs/redesign/`. This charter records the shared pruning rules that apply across all domains so later domain designs stay consistent with earlier ones without blocking any single domain from shipping.

## Shared Pruning Rules

1. **Prune-biased, feature-retaining cut standard:** Delete dead code, superseded primitives, duplicate wrappers, test-only production hooks, and speculative abstractions whenever existing CLI commands and JSON behavior stay intact. Do not drop working user-facing commands unless explicitly decided out of scope.
2. **Treat internal Swift library modules as single-consumer (`cobble`) and allow schema/contract/ADR overrides for simplification:** `Cobble*` Swift targets exist to serve the `cobble` binary and test suite. Do not retain unused `public` Swift protocol methods or long memberwise `init(...)` constructors for hypothetical external Swift consumers. Breaking changes to Draft 2020-12 JSON schemas, output contracts, `cobble doctor` payloads, or prior ADRs are explicitly permitted whenever they simplify the architecture or remove drift, provided the schema descriptors, tests, **Shipped Skill**, and superseding ADR are updated in the same pull request.
3. **One read path per domain when Full Disk Access is standard:** Domains that read Apple app SQLite stores under Full Disk Access (Mail, Messages, Notes, Calls, Voicemail, Photos, and now Reminders) do not carry parallel degraded fallback readers that drop fields or silently turn unsupported filters into empty results.
4. **One write backend when it covers the full domain:** Do not keep a two-phase public-plus-private write split when basic writes already depend on private selectors and the private store natively handles every field in one commit. Shrink the secondary framework to minimal macOS TCC authorization checks where required.
5. **No production smoke-test reapers in shipped CLI commands:** Automated smoke cleanup helpers belong in test support rather than hidden destructive subcommands (`reap-smoke`) shipped in every release binary. *(Confirmed for both Reminders and Notes: both remove their shipped `reap-smoke` subcommands and migrate opt-in live suites to clean up their own created container IDs.)*
6. **One canonical JSON shape across reads and Write Receipts:** Read commands and **Write Receipts** emit identical field shapes and UTC (`Z`) ISO-8601 timestamps. Remove dual parsers and constant/dead `cobble doctor` booleans rather than encoding permanently false fields in the schema.
7. **Fail closed on partial Semantic Index scans:** Every domain adapter feeding the **Semantic Index** must withhold the authoritative active-ID list whenever a read is degraded or skips an unreadable store, matching the existing Photos and Calendar adapter pattern so partial reads never prune valid index entries.
8. **Skip code-expanding edge-case models unless a real failure requires them:** Fix verified bugs and data-safety hazards; do not add speculative multi-namespace ID types, batched partial-failure commit protocols, or extra schema fields for unused edge cases.
9. **Remove `--dry-run` preview plumbing on write commands:** Cut `--dry-run` flags, preview receipt branches (`status: "dry_run"`), and concurrent preview routing from write commands. Protect destructive container deletions with explicit `--force` guards and app-level recovery (Recently Deleted / Trash) rather than parallel dry-run code paths.
10. **Never close a pruning door from static reading or a single failed probe (Live Empirical Verification Mandate):** Treat every "native API cannot do X", "too risky to cut", or "must keep fallback" claim from audit notes or existing code as an unverified hypothesis until proven live on macOS 27.2.1. When a first native attempt fails, test alternative native selectors, parameter encodings, and call patterns before concluding a workaround must stay; when a test needs a quick manual GUI action in an Apple app, ask the owner to perform it and measure the live result instead of speculating. For any test whose result has a UI representation (Notes formatting, Reminders inspector, Photos crops/exports), leave the labelled `[TEST - ...]` creation open in the real Apple app as visual proof/reference for the build (unless asked to delete it), and capture screenshots with `cobble screen` to verify what the app actually renders rather than trusting SQLite/JSON readback alone. Run an explicit **Assumption Audit** before drafting to list every remaining "must keep" claim and prove each one live.
11. **Retire Scope Tokens (`COBBLE_SCOPE_TOKEN`) completely:** Scope tokens are a cooperative guardrail that any same-user process bypasses with `env -u COBBLE_SCOPE_TOKEN`. The Calendar/Phone/Core pass removes `ScopePolicy` and `COBBLE_SCOPE_TOKEN` across Cobblesmith; per-domain PRs add zero new scope-token plumbing and avoid coupling new behavior to scope checks. *(Note: Calendar/Phone/Core is also evaluating removing or shrinking `CobbleSchemas`; earlier domain PRs keep existing schema tests green against `main` until that Core PR lands.)*

## End-of-Charter Cross-Domain Pass

Cross-domain optimizations that touch shared infrastructure stay out of per-domain pruning PRs and land in one focused pass after all six domains finish pruning:

- **Shared `SmithSQLite` cleanup and read-query tuning:** Audit `Sources/SmithSQLite/` and all pruned domain SQLite readers together — fold `NotesImmutableConnection` (~100 lines in `NotesStoreLocator.swift`) onto a shared `SmithSQLite` `immutable: Bool` URI opener, and push read filters down into SQL only where real latency measurements show a bottleneck (Reminders warm reads already measure 32–45 ms).
- **Semantic Index ingestion & freshness audit (`cobble-ml` / `SearchHostSources`):** Verify every domain adapter follows Rule 7 (including updating the Reminders adapter in `Sources/cobble/SearchHostSources+Domains.swift` to withhold `activeSourceIDs` when `page.warnings` is non-empty and emit `ZLASTMODIFIEDDATE` onto `ReminderRecord.lastModifiedDate` / `reminderRecordSchema` so unchanged **Reminders** are not re-embedded, plus verifying Photos re-edit freshness).

## Domain Audit Tracker

| Domain Bucket | Design Doc | Status | Key Shared-Rule Touchpoints |
| --- | --- | --- | --- |
| **Reminders** (`CobbleReminders`, `CReminderKit`) | [cobble-reminders-pruning.md](./cobble-reminders-pruning.md) | Round 3 cross-model review resolved (ready for Plannotator / implementation) | Rules 1–10; supersedes ADR 0008 via ADR 0016 |
| **Photos** (`CobblePhotos`) | [cobble-photos-pruning.md](./cobble-photos-pruning.md) | Draft ready for Goldfish review | Rules 1, 2, 6, 7, 8, 9, 10; updates ADR 0007 and `GLOSSARY.md` (**Face Cluster**); cuts `people --export-crops`, `duplicates`, `libraries` `mdfind`/`--search-root` (`SmithSubprocess`), and `--dry-run`; fixes local export `downloadedFromCloud` and 4 Semantic Index bugs (`adjustmentTimestamp`) |
| **Notes** (`CobbleNotes`) | [cobble-notes-pruning.md](./cobble-notes-pruning.md) | Review resolved (ready for Round 2 verification or Plannotator review) | Rules 1, 2, 5 (`notes reap-smoke`), 6, 8, 9, 10; updates ADR 0014 in place; deletes `append-html`, `NotesHiddenAppLauncher`, and `prepare-write`; owns single-pass `SmithVision` barcode extraction; `NotesImmutableConnection` deferred to end-of-charter `SmithSQLite` pass |
| **Calendar, Phone & Core** | TBD | Not started | Rules 1, 2, 6, 7, 8, 9, 10 |
| **Maps, Contacts, Screen & Mail** | TBD | Not started | Rules 1, 2, 6, 7, 9, 10; `CobbleMail` definitively slated for full removal (replaced externally by Gmail CLI/plugin) |
| **Local ML Runtime** (`cobble-ml`) | [cobble-ml-pruning.md](./cobble-ml-pruning.md) | Draft ready for Goldfish review | Rules 1, 2, 6, 7, 8, 10; supersedes HTTP/target clauses of ADR 0013 via ADR 0017; replaces HTTP (`Hummingbird`/`MultipartKit`/`SwiftNIO`) with Mach XPC (`SecCodeCopyDesignatedRequirement` + FD passing); adds Tier 1 zero-download Apple core (`AVSpeechSynthesizer`, `FoundationModels`, `SpeechTranscriber` `--language`/`--vocab`/direct asset); adds Schema v4 keyed contentless FTS5 + RRF + `NLTokenizer` + `AsyncThrowingChannel` + Reminders `page.warnings`/`ZLASTMODIFIEDDATE`; collapses ML targets into `CobbleMLRuntime` |

---

*Drafted with EGM*
