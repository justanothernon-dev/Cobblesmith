# Changelog

All notable changes to Cobblesmith are documented in this file.

## Unreleased — Maps cut to five commands

### Breaking Changes

- **`cobble maps` has five commands:** `search`, `get` (formerly `place`), `directions`, `departures`, and `look-around`. `geocode`, `reverse`, `transit`, `eta`, and `snapshot` are removed, as is `--view` on all of them.
- **`directions` defaults to transit** and always returns up to 3 routes. `--alternatives`, `--preference`, and `--modes` are removed. Walking, driving, and cycling results replace `expectedTravelSeconds` with `durationSeconds` and add `departureTime` and `arrivalTime`.
- **`search` takes `--radius` in miles** (0.1...100, default 3) and drops `--category`. `category` values lose Apple's `MKPOICategory` prefix (`public-transport`, `landmark`).
- **Smaller payloads:** `get` omits `shortAddress`, `cityName`, `regionName`, and `regionCode` when the full address and city line are present. `departures` incidents no longer carry `startDate`, `endDate`, `affectedLines`, or text past 240 characters.
- **`look-around` writes an 800x600 JPEG** and makes `--out` optional (default: a new file under `$TMPDIR/cobble-maps`). `--width`, `--height`, and `--format` are removed, and the receipt is `path`, `bytes`, and `center`.

### Added

- **`mapsUrl`** on `search`, `get`, and `directions` results opens the Place or route in Apple Maps.

### Fixed

- **`departures` finds stations from short names:** the station search looks at public transport places first, then retries with "station" added and then unfiltered, and lists each Place ID once. Names such as `Times Sq-42 St` no longer fail with `stop_not_found`.

## Unreleased — Core pruning, schema and Scope Token retirement, and hardened Permission Host

### Breaking Changes

- **`cobble schema` removed:** The command, the `CobbleSchemas` library target, and its contract tests are deleted; each command's Swift `Codable` output types are the only description of its JSON ([ADR 0018](docs/adr/0018-core-pruning-schema-scope-retirement-and-hardened-host.md)).
- **Scope Tokens removed:** `cobble scope setup|create|list|revoke`, `COBBLE_SCOPE_TOKEN`, `~/.config/cobble/scopes.json`, and `scope_denied` are gone, and every local caller runs as the owner. `screen.excludeApps`, `cobble search` domain and account filters, and Mail account filtering still apply. A cross-account Reminder restore fails with `cross_account_restore_unsupported`.
- **`--direct` fails closed by default:** `DomainDescriptor.allowDirect` defaults to `false`; only domains that opt in run in the caller's process, and `--direct` elsewhere exits `4` with `direct_not_allowed`.
- **Calendar pruning:** `--dry-run` and the `today`, `tomorrow`, `week`, `next`, and `past` subcommands are removed (use `cobble calendar events --from … --to …`). Every **Write Receipt** carries `id`, `title`, and optional `occurrenceDate`, all-day `end` and `endWeekday` use the exclusive next midnight everywhere, and `events` and `search` reject windows longer than four calendar years.
- **`cobble messages` flag and output cleanup:** `--view`, `--max-turn-messages`, and `thread`'s `--lines`, `--limit` and `--all` are removed; `thread --turns <n>` sizes a read, previews return the latest 3 **Turns** under a fixed 50-**Message** page budget, and `thread --since` pages its window through `nextCursor`. Every read emits one **Message** shape (`links` and `buttons` always, attachment `fileSize` without `mime`), `memberPreview` replaces `label` on every group, and `owe` defaults to 15 and skips automated 1:1 senders with the count in `warnings`. `--mark-read`/`--no-mark-read` remain only on `send`, `new`, `reply` and `react`, and `--direct` is hidden from `--help` ([ADR 0012](docs/adr/0012-slim-single-json-output-contract.md)).
- **Phone freshness key renamed:** `syncedAt` on `cobble calls` and `cobble voicemail` outcomes is now `storeModifiedAt` (still omitted when the store is fresh).

### Security

- **Hardened Runtime on local-certificate installs:** `scripts/install-macos.sh` signs `Cobblesmith.app` and `cobble` with `--options runtime` and `Packaging/Cobblesmith.entitlements`, and `cobble-ml` with `--options runtime` and no personal-data entitlements, on local-certificate and Developer ID installs alike.
- **Bounded Permission Host transport:** Frames over `32 MiB` are refused before allocation, the server's first read times out after `5,000 ms`, a connecting peer is never dropped by idle disposal mid-handshake, and the host starts through a bounded `NSWorkspace` launch.

### Fixed

- **Foreign phone numbers no longer match domestic Contact Cards:** `SmithIdentity` normalizes every phone **Handle** through `PhoneNumberKit 5.0.15` (replacing a hand-rolled North American parser) and matches a number whose country code differs from the default region's only on its exact E.164 form, so a foreign **Handle** and a domestic **Contact Card** that share their last 10 digits no longer resolve to each other in either direction.
- **`cobble calls list --contact` no longer returns unrelated callers:** A unique **Contact Card** match filters by that card's **Handles** only, and a **Voicemail** store without `ZISREAD` opens and serves unfiltered reads.
- **SQLite snapshot reads never run twice:** `SmithSQLiteDatabase.withSnapshot` retries a busy database only while setting up the snapshot and runs the caller's closure at most once, including when the closing commit fails.
- **Store query failures are reported truthfully:** A failed query on a WAL-backed Apple store now returns `store_query_failed` (exit `5`, not retry-safe) instead of a "store not ready" error.
- **Oversized subprocess output is reported truthfully:** Output past `16 MiB` on stdout or stderr raises `SubprocessFailure.outputLimitExceeded` instead of a launch failure, and `cobble` reports it from `cobble-ml` as `ml_output_limit_exceeded` (exit `5`, not retry-safe).
- **Text truncation respects its limit:** `SmithTextTruncation` returns at most `maxCharacters` grapheme clusters, including the ellipsis.

## Unreleased — Opt-in ML runtime outside the Permission Host

### Breaking Changes

- **`cobble transcribe`'s default engine runs in `cobble-ml`:** Parakeet Ultra and Nemotron 3 diarization moved out of `cobble` into the sibling `cobble-ml` executable ([ADR 0013](docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md)), so `cobble` and `Cobblesmith.app` link no ML code. `scripts/install-macos.sh` installs both by default. A build made with `swift build --product cobble` alone, or an install made with `--no-ml`, returns `capability_not_built` (exit `2`) for `--engine fluid`; `--engine apple`, `cobble memos`, and `cobble schema` need no `cobble-ml`. A `cobble-ml` built from a different commit is refused with `ml_version_mismatch`.
- **`CobbleTranscription` library product removed:** It is split into `SmithMLContract` (shared transcription types and exporters), `CobbleVoiceMemos` (Voice Memos and Apple Speech), and `CobbleAudioRuntime` (`FluidAudio`, linked only by `cobble-ml`).
- **`cobble transcribe --memo` with the default engine reports the staged copy:** The Permission Host copies the recording into an owner-only temporary directory for `cobble-ml`, and `cobble` removes it afterwards, so `file` names that temporary copy instead of the path inside the Voice Memos library. `memoId` and `title` still identify the recording. A recording that is not downloaded fails with `voice_memo_icloud_only`.
- **Notes write and read contracts:** Reinstall the opt-in Notes helper for Shortcut v2. Notes writes use the Write Lane and dispatch directly. Use plain text or Markdown for Note content. Note revisions now include the sum of live attachment versions, so read fresh revision tokens before using `--if-revision`.

- **Maps transit uses Apple Maps.** `maps departures` replaces MTA arrivals and alerts, and `maps transit` replaces Google Routes with free, keyless transit. Remove `GOOGLE_ROUTES_API_KEY` from caller configuration. Transit accepts `rail` and `ferry`, drops the `train` alias and `--view`, and omits the former `provider` key.
- **Contacts writes run directly.** `create`, `update`, and `delete` drop `--dry-run`. A successful delete includes a readable pre-delete `card` snapshot. `get --view summary` uses the compact search projection.
- **Screen capture output is simpler.** Video-only recording and buffering drop `--audio` and the `audio` response key. Window metadata and screenshot receipts drop `displayId`. `--view` is available on `screen windows` and drops from `screen capture`.

### Added

- **Socket-activated Model Listener (`cobble ml listener install|uninstall|status`):** Loopback-only (`127.0.0.1:30000`) `Hummingbird 2` HTTP server inside `cobble-ml` with `launchd` socket activation, `Host`/`Origin` `403` enforcement, 15-minute idle exit to 0 MB RAM, `POST /v1/embeddings` (>512-token sliding-window pooling), `POST /v1/audio/speech` (`wav` and `.caf` Opus), `POST /v1/audio/transcriptions` (100 MB cap), `GET /health`, and `GET /v1/models`.
- **Model cache management & new ML commands:** `cobble ml warm|prune`, opt-in `cobble speak` (`Phonon 31m` and `Kokoro` v3 under `--traits MLAudioTTS`), read-only GPU `SigLIP 2` `cobble photos score` (plus `--max-size` on `cobble photos export --variant preview`), and dynamic-bucket `Decision 3.0 mini` `cobble classify`.
- **Zero-plaintext cross-domain Semantic Index (`cobble search`):** Owner-only (`0600`, backup-excluded) 3-table SQLite vector store (`CobbleSemanticIndex` + shared `SmithSQLiteWritableDatabase`) covering `mail`, `messages`, `memos`, and opt-in `photos` (plus opt-in `--include-media` GPU audio/vision embeddings), enforcing `ScopePolicy` domain/account filters in SQL and hydrating live items over one warm Permission Host connection.
- **`ml` object on `cobble doctor`:** Passively reports `cobble-ml` path, commit parity, traits, licenses, cached models, `launchctl` listener status (probing `/health` only when already running), and Semantic Index metadata without waking a dormant socket or downloading models.
- **Native Maps and transit (`cobble maps`).** `CobbleMaps` runs locally with no macOS privacy grant. Public commands use Apple `MapKit`. The read-only `CGeoServices` bridge powers live `departures` with active incidents and addressable `otherStations`, plus free door-to-door `transit` with optional fare text. Use `--wrap-untrusted` to fence incident text. `cobble doctor` passively reports `maps.transitBridge` health. See [ADR 0019](docs/adr/0019-native-maps-transit-and-domain-pruning.md) and the [maps Shipped Skill](skills/maps/SKILL.md).
- **Window capture, recording, and replay (`cobble screen`).** `CobbleScreen` runs in the Permission Host. `windows --include-offscreen` discovers background windows. `capture`, `record`, and `buffer start` capture them without changing focus. Screenshots support optional `--extract-document` and `--wrap-untrusted`. Screenshots use hardware sizing for single windows and crops, and video streams share the sizing helper. Uncropped child-inclusive snapshots use native bounds before enforcing the image cap. `screen.excludeApps` applies to both visible and offscreen windows and is checked again at replay export. An active Replay Buffer keeps the Permission Host alive until it stops or expires. See the [screen Shipped Skill](skills/screen/SKILL.md).
- **Shared `SmithCore` helpers:** `SmithContentFence` (the untrusted-content fence used by Maps and Screen) and `SmithProtobufWireReader` (a bounded protobuf wire reader).
- **Installer flags:** `--no-ml` skips `cobble-ml`, `--with-tts` builds it with the opt-in `MLAudioTTS` trait, and `--install-listener` runs `cobble ml listener install`.

## 0.1.0 — Slim Single-JSON Output Contract Cutover

### Breaking Changes

- **One-item-per-line single-JSON responses:** List, lookup, and write commands now render through `SmithRenderer` as one valid JSON document on `stdout` with non-default outcome and domain keys in alphabetical order before `"results":[` on line 1, one minified JSON item per line, and `]}` on the final line (empty results collapse to `{"results":[]}` when no line-1 keys apply). `stderr` stays empty on normal and coverage-gap runs.
- **Flat platform singletons:** `cobble doctor`, `cobble authorize`, `cobble stop-host`, and `cobble mail index status|sync|rebuild` now emit flat minified JSON objects without a `{"meta":...,"results":[...]}` wrapper.
- **Simplified `cobble authorize` shape:** Emits flat `{manualSteps?, newlyGranted?, ok, permissions, prompted?}` preserving all nine distinct macOS TCC states (`granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, `unknown`).
- **Unified `--view summary|full` detail axis (global `--full` removed):** Passing `--full` now fails with usage exit `2`. `cobble doctor` defaults to `--view summary` (omitting `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, and `bundledSkills` until `--view full`).
- **Build identity moved to diagnostics and fatal errors:** Successful list, lookup, and write responses omit `command`, `version`, and `commit`; `cobble doctor`, `cobble --version`, and fatal top-level `{"error":{...}}` payloads include `version` and `commit`.
- **Unified exit-code split:** Read coverage gaps exit `0` with `warnings` and domain coverage keys on line 1; batch partial failures and **Uncertain Writes** exit `5` with per-item **Write Receipts** or inline errors inside `results`.
- **View-aware `cobble schema`:** `cobble schema <target>` now accepts `--view summary|full` and `cobble schema --list` renders through `SmithRenderer`.
