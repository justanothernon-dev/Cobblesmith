---
status: accepted
---

# Retire JSON Schemas and Scope Tokens, harden the Permission Host, and prune Calendar, Phone, and the shared core

Cobblesmith's shared core (`SmithCore`, `SmithIdentity`, `SmithSQLite`, `SmithSubprocess`) and the `CobbleCalendar` and `CobblePhone` domains carried two whole subsystems that nothing relied on, a **Permission Host** that was weaker on local-certificate installs than on Developer ID installs, and a set of verified correctness bugs. `cobble schema` hand-maintained JSON Schema copies of Swift `Codable` types that no runtime code read. **Scope Tokens** were an honour system that any shell caller could bypass by unsetting `COBBLE_SCOPE_TOKEN`. `DomainDescriptor` let a new domain run outside the **Permission Host** simply by omitting `allowDirect`.

This record removes both subsystems, makes the **Permission Host** fail closed and hardened on every install route, and fixes the core and domain bugs in one core-first change, so later domain pruning starts from the smaller core.

## Decision

- **Retire `cobble schema` and `CobbleSchemas`.** The command, the `CobbleSchemas` target, its contract test target, and the JSON Schema checker are deleted. Each domain's acceptance tests decode real JSON output instead, so the Swift `Codable` types stay the only description of an output shape.
- **Retire Scope Tokens.** `cobble scope`, `COBBLE_SCOPE_TOKEN`, `scopes.json`, and every cross-domain scope check are deleted; every local caller runs as the Mac's owner. Protections that never depended on a token stay: `screen.excludeApps`, `cobble search` domain and account filters, and per-account Mail filtering. A cross-account Reminder restore now fails with `cross_account_restore_unsupported` instead of `scope_denied`.
- **Fail closed on direct execution.** `DomainDescriptor.allowDirect` defaults to `false`. The seven domains that can run in the caller's process opt in explicitly, every parsed CLI route names its domain, and `--direct` on any other domain exits `4` with `direct_not_allowed`.
- **Harden the Unix-socket Permission Host.** Local-certificate installs now sign `Cobblesmith.app` and `cobble` with Hardened Runtime (`--options runtime`) and `Packaging/Cobblesmith.entitlements`, the same as Developer ID installs, and sign `cobble-ml` with Hardened Runtime and no personal-data entitlements. The socket transport stays; it gains a `32 MiB` frame cap checked before allocation, a `5,000 ms` initial server read timeout, handshake tracking that keeps idle disposal from dropping a connecting peer, and a bounded `NSWorkspace` launch in place of `/usr/bin/open -n`. Inside `Cobblesmith.app`, `resolvedLaunchArguments` strips LaunchServices `-psn_*` tokens and defaults zero-argument bundle launches to `serve-host` so sandboxed callers cold-start the host reliably when LaunchServices drops launch arguments.
- **One asynchronous authorization path.** `authorizePermissions` and `AuthorizeService.authorize` are native `async` across every domain, with no semaphore bridges.
- **Prune Calendar.** `--dry-run` and the `today`, `tomorrow`, `week`, `next`, and `past` shortcuts are removed. Writes run through one `CalendarMutationPlan`, every **Write Receipt** carries `id`, `title`, and an optional `occurrenceDate`, all-day `end` is the exclusive next midnight everywhere, and read windows are capped at four calendar years.
- **Prune Phone and fix Identity.** A unique **Contact Card** match filters **Calls** and **Voicemails** by that card's **Handles** alone. `syncedAt` becomes `storeModifiedAt`, and a **Voicemail** store without `ZISREAD` still opens. `SmithIdentity` drops its hand-rolled North American parser and area-code table and normalizes every phone **Handle** through one cached `PhoneNumberKit` utility, loaded through `SmithCore`'s single metadata bundle locator. A phone number whose country code differs from the default region's matches only on its exact E.164 form, so a foreign **Handle** and a domestic **Contact Card** that share their last 10 digits never match, in either direction.
- **Make the shared primitives truthful.** `SmithSQLiteDatabase.withSnapshot` retries a busy database only while it sets up the snapshot (open, `PRAGMA query_only`, `BEGIN DEFERRED` when transactional, and a `sqlite_master` read-lock probe) and runs the caller's closure at most once, so rows the caller has already seen are never replayed. `SmithSQLiteWALStore` reports a failed query as `store_query_failed` (exit `5`, not retry-safe) instead of "store not ready". `LiveSubprocessRunner` reports output past `16 MiB` as `SubprocessFailure.outputLimitExceeded`, which `cobble` surfaces as `ml_output_limit_exceeded` (exit `5`, not retry-safe) for `cobble-ml`.

## Considered Options

- **Delete the unused subsystems, fail closed, and fix the core in one core-first change (chosen):** Later domain changes stop maintaining schema and scope plumbing, and five independently compilable slices keep each part revertible.
- **Keep `cobble schema` and generate it from the `Codable` types:** Rejected because no runtime consumer or **Shipped Skill** reads the schemas, and generation would add a build step to keep an unused third copy of each output shape.
- **Keep Scope Tokens and move their secrets into the Keychain:** Rejected because the caller that holds the token is the same local user who can read or unset it, so the boundary stays advisory while Keychain reads risk modal prompts in unattended runs.
- **Replace the Unix-socket Permission Host with a Mach XPC service:** Rejected after live checks on macOS 27.2: `launchd` throttles respawns of a quickly exiting service for about 10 seconds by default, ad-hoc signatures differ between the `.app` and a standalone binary and break self-requirement pinning, and XPC adds no backpressure the socket lacks.
- **Keep the hand-rolled North American phone parser for speed:** Rejected because `PhoneNumberKit` measured about 0.03 ms per number after an 11.5 ms cold start, a small cost against the cold Contacts catalog load.

## Consequences

- **Every local caller is the owner.** Agents that relied on Scope Tokens to narrow one session lose that narrowing. Mail account filters, `screen.excludeApps`, and the macOS privacy grants still apply.
- **Visible contract changes.** All-day Calendar receipts move `end` and `endWeekday` one day later to match `get` and `events`; Phone outcomes rename `syncedAt` to `storeModifiedAt`; `cobble schema`, `cobble scope`, Calendar `--dry-run`, and the Calendar shortcut subcommands are gone.
- **A busy database can surface mid-read.** A read whose closure meets a busy lock after it started now fails with the domain's busy error instead of silently running twice. The pre-read probe and `sqlite3_busy_timeout` still absorb normal contention.
- **Edge-case phone formats follow `PhoneNumberKit 5.0.15`.** A number it cannot parse keeps its raw text as its key.
- **Reserved record numbers.** ADR `0016` is reserved for the Reminders pruning record and ADR `0017` for the `cobble-ml` pruning record; both land with their own changes, which is why this record is numbered `0018`.
- **Superseded clauses.** This record supersedes the schema and Scope Token clauses of [ADR 0004](0004-on-demand-permission-host-and-cli-contract.md), the Scope Token clauses of [ADR 0010](0010-cobblesmith-identity-and-permission-host-cutover.md), [ADR 0011](0011-split-mail-between-sqlite-reads-and-mail-app-writes.md), and [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md), and the `cobble schema` clauses of [ADR 0012](0012-slim-single-json-output-contract.md); it extends the signing route in [ADR 0006](0006-install-and-skill-delivery.md) and the module layout in [ADR 0001](0001-domain-routes-and-module-layout.md).

## Changelog

- 2026-12-09: Accepted.
- 2026-12-12: Recorded zero-argument in-bundle `serve-host` default (`resolvedLaunchArguments`) for sandboxed cold starts (PR `#69`).
