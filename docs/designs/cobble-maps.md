# Native Maps and NYC Transit (`CobbleMaps`: `cobble maps`)

* **Author:** justanothernon-dev
* **Status:** Superseded by docs/architecture.md and PR #64 (retired external transit APIs and protobuf readers in favor of native CGeoServices).
* **Date:** 2026-12-07

--------------------------------------------------------------------------------

## Overview

`CobbleMaps` adds native place search, geocoding, walking/driving/cycling directions, transit ETAs, headless map and street-level imagery, keyless NYC MTA live arrivals and service alerts (Subway, LIRR, and Metro-North), and opt-in Google Routes API v2 door-to-door transit itineraries to `cobble` under `cobble maps`. The design adds one pure-Apple-framework library target (`CobbleMaps`, depending only on `SmithCore` with no external SwiftPM packages, no `SmithIdentity` or `PhoneNumberKit`, and no `CoreML.framework` or `Metal.framework` linkage), migrates `CobbleReminders`' deprecated `CLGeocoder` seam onto macOS 26+ `MKGeocodingRequest`, and adds ADR 0015 (`docs/adr/0015-outbound-network-and-env-keys-for-maps.md`, created in Slice 2) documenting Cobblesmith's outbound HTTPS allowlist and caller-environment API key policy.

Every `cobble maps` subcommand executes in the caller's CLI process (`CommandRoute.local`) without crossing the **Permission Host** socket or requiring macOS Transparency, Consent, and Control (TCC) grants. Registering a `maps` `DomainDescriptor` (`allowDirect: true`, `requiresScopedAccounts: false`, `writeLane: nil`) allows `CommandScope.authorizeCaller` to enforce **Scope Tokens** (`COBBLE_SCOPE_TOKEN`, with owner terminals omitting the variable receiving full access per [ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)) before command execution. Slice 1 registers `capabilityLevels: ["r"]`; Slice 2 extends the ladder to `["r", "paid"]`, gating free Apple `MapKit` and keyless NYC MTA **Transit Feeds** under `maps:r` and opt-in Google Routes API v2 **Transit Itineraries** under `maps:paid`. Callers supply `GOOGLE_ROUTES_API_KEY` directly in the caller process environment (billing limits enforced by Google Cloud Console API restrictions and daily/monthly quotas), and pass explicit coordinates, reloadable Apple Maps **Place IDs**, or addresses on `--origin`, `--destination`, `--center`, `--near`, and `--at`.

![CobbleMaps architecture: three outbound lanes from the caller's process](../diagrams/cobble-maps-architecture.svg)

### Terminology and Platform Conventions

This design uses existing terms from [GLOSSARY.md](../../GLOSSARY.md) (**Permission Host**, **Scope Token**, **Shipped Skill**, **Reminder**) and adds a `## Maps & Transit` section to `GLOSSARY.md` in Slice 1 (matching `GLOSSARY.md`'s `_Avoid_:` entry format when committed there):

* **Place**: A named point of interest or postal location returned by Apple `MapKit` (`MKMapItem`), carrying coordinates, compact address strings, and an optional reloadable **Place ID**. (*Avoid*: POI, venue)
* **Place ID**: A reloadable Apple Maps identifier (`MKMapItem.Identifier.rawValue`, optionally prefixed with `place:` on location flags) that reloads one **Place** through `MKMapItemRequest`. (*Avoid*: Map ID, MUID, UUID)
* **Directions Result**: A calculated walking, driving, or cycling itinerary between an explicit `--origin` and `--destination` returned by `MapKit` `MKDirections`, carrying resolved endpoints, distance, expected travel time, and turn-by-turn steps. (*Avoid*: Path, trip, route)
* **Transit Itinerary**: A door-to-door public transit journey combining walking steps and scheduled transit legs (line, headsign, departure and arrival stops, times, and stop count), computed by opt-in Google Routes API v2 under `maps:paid`. (*Avoid*: Transit path, schedule)
* **Transit Feed**: A keyless NYC MTA General Transit Feed Specification Realtime (GTFS-RT) protobuf feed (`api-endpoint.mta.info`) carrying live Subway, LIRR, or Metro-North arrivals or service alerts, resolved against cached static GTFS stop and station-complex data. (*Avoid*: Subway API, live stream, timetable)

Platform terms referenced from `SmithCore` and [ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md) / [ADR 0012](../adr/0012-slim-single-json-output-contract.md):

* **`DomainDescriptor` fields:** `allowDirect` permits in-process execution outside the **Permission Host**; `requiresScopedAccounts` indicates whether **Scope Tokens** must name account aliases; `writeLane` names a serial mutation queue inside the **Permission Host** (`nil` for read-only domains).
* **Output and exit contract:** List and lookup commands return a `SmithPage` rendered by `SmithRenderer` as one valid JSON document on `stdout` (empty `stderr`), placing optional run-level keys (`warnings`, `feedTimestamp`, `cacheAgeSeconds`, `provider`) on line 1 before `"results":[` and emitting one item per line. Fatal errors emit `{"error":{"code":...,"message":...,"retrySafe":...}}` (`retrySafe` indicates whether retrying the same call is safe). Standard exit codes: `0` success, `2` usage or validation error, `3` target not found, `4` scope, credential, or path-guard refusal, `5` transient upstream or runtime failure, `10` ambiguous target (`candidates` populated).
* **Target linkage boundaries:** Per [ADR 0001](../adr/0001-domain-routes-and-module-layout.md) and [ADR 0013](../adr/0013-opt-in-ml-runtime-outside-permission-host.md), domain modules that do not resolve Apple Contacts omit `SmithIdentity` and `PhoneNumberKit`, and the `cobble` binary (which also backs `Cobblesmith.app`) links no `CoreML.framework`, `Metal.framework`, `FluidAudio`, `Hummingbird`, or `SwiftNIO`.

## The Problem

People and coding agents using `cobble` on macOS have no command for place lookup, geocoding, turn-by-turn directions, static map or street-level imagery, or NYC transit data:

1. **Mac-local `CLLocationManager` fails mobile workflows and triggers consent prompts.** Core Location on macOS reports only the stationary Mac's location rather than a user's mobile position, triggers Location Services TCC dialogs, and conflicts with `--from` (which already means start date or sender across Calendar, Photos, Reminders, and Messages).
2. **Apple `MapKit` cannot compute step-by-step transit itineraries.** `MKDirections.calculate()` with `.transit` fails on macOS with `MKErrorDomain` code `5` (`directionsNotFound`), while `MKDirections.calculateETA()` returns only total travel time and distance.
3. **Caller environment secrets do not cross the Permission Host socket.** `PermissionHostWireRequest` transmits `kind`, `lane`, `buildCommit`, `callerCwd`, `callerInteractiveTTY`, `arguments`, and `scopeToken`, while `PermissionHostLauncher` spawns `Cobblesmith.app` with only `HOME` and `COBBLE_BUILD_COMMIT`. Storing an external API key in macOS Keychain risks modal Keychain ACL dialogs during unattended agent runs.
4. **`CobbleReminders` still calls deprecated `CLGeocoder`.** `Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift` relies on `CLGeocoder` (deprecated in macOS 26.0 in favor of `MKGeocodingRequest`) to enforce street-level geofences on location-based **Reminders**.

## Goals

* **Zero-TCC `.local` execution with Scope Token enforcement:** Run every `cobble maps` command in the caller process (`CommandRoute.local`) under a registered `maps` `DomainDescriptor` so `CommandScope.authorizeCaller` gates Slice 1 and MTA commands behind `maps:r` and Google Routes behind `maps:paid`, with no **Permission Host** spawn, no TCC grants, and no Keychain lookups.
* **Explicit location inputs and echoed endpoints:** Accept coordinates (`lat,lon`), reloadable Apple Maps **Place IDs** (`place:<id>`), or address/place queries via `--origin`, `--destination`, `--center`, `--near`, and `--at`, and echo the resolved origin and destination on every **Directions Result**, ETA, and **Transit Itinerary**.
* **Slice 1 — Native `MapKit` surface, headless imagery, and `CobbleReminders` geocoding migration:**
  * Ship `cobble maps search`, `place`, `geocode`, `reverse`, `directions` (`walk|drive|cycle`), `eta` (`walk|drive|cycle|transit`), `snapshot`, and `look-around` (publishing images atomically via `SmithPathSafety` / `SmithPublishedFile` once the standalone `SmithCore` publish-helper PR merges).
  * Move `AsyncTimeout` from `CobbleReminders` into `SmithCore` (`public`) and migrate `Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift` from `CLGeocoder` to `MKGeocodingRequest` with a pure, unit-tested street-level predicate.
  * Ship Draft 2020-12 `cobble schema` definitions and contract tests for all eight Slice 1 commands.
* **Slice 2 — Outbound network ADR 0015, keyless NYC MTA Transit Feeds (Subway, LIRR, Metro-North), opt-in Google Routes API v2 `TRANSIT`, and Shipped Skill:**
  * Publish ADR 0015 (`docs/adr/0015-outbound-network-and-env-keys-for-maps.md`) and update changelogs on ADRs 0001, 0004, and 0006.
  * Add shared `SmithProtobufWire` and `SmithContentFence` (extracted from `MailBody.fenced`) to `SmithCore` if not already landed by a sibling spec, keeping one owner per helper.
  * Ship `cobble maps mta arrivals` and `cobble maps mta alerts` (supporting `--wrap-untrusted`) across Subway, LIRR, and Metro-North with allowlisted HTTPS downloads, streaming `Compression` (`libcompression`) static GTFS ZIP indexing (`stops.txt`, `routes.txt`, `trips.txt`, `transfers.txt`, streaming `stop_times.txt`), station-complex-to-line resolution, and exact-ID offline resilience.
  * Ship `cobble maps transit` (`maps:paid`, Essentials SKU only) using caller env `GOOGLE_ROUTES_API_KEY`, allowlisted HTTPS with zero redirects, structured fixed-message error mapping (no raw error echo), `skills/maps/SKILL.md`, and full schema and boundary tests.
* **No new SwiftPM dependencies and verified binary boundaries:** Keep `CobbleMaps` at `dependencies: ["SmithCore"]` (enforced in `TargetGraphBoundaryTests` and `DomainIdentityMigrationAcceptanceTests`) and preserve zero `CoreML.framework` and zero `Metal.framework` load commands on `cobble` (`BinaryFrameworkLinkageTests`).

## Non-Goals

* **Background device-location lookup (`CLLocationManager`, Find My, or iCloud device queries):** Excluded; callers always pass explicit locations.
* **Runtime macOS Keychain storage or local billing-counter files for `GOOGLE_ROUTES_API_KEY`:** Excluded; billing caps belong in Google Cloud Console per-day/per-month quotas and API key restrictions, while `maps:paid` prevents unauthorized agents from calling the paid command.
* **MTA Bus Time SIRI API (keyed) or non-NYC GTFS-RT agency adapters:** Excluded; global door-to-door transit routing is covered by opt-in Google Routes API v2.
* **Google Routes Pro or Enterprise SKU features (traffic-aware routing, tolls, eco-routing, polylines beyond Essentials):** Excluded so every `cobble maps transit` request stays inside `Routes: Compute Routes Essentials` (10,000 free calls/month).
* **`GeoToolbox.PlaceDescriptor` (`--descriptor`) reload and two-point snapshot route framing:** Deferred until a concrete user journey requires them; **Place ID** reload and `--center` snapshots cover all current journeys.
* **Semantic indexing (`CobbleSemanticIndex`), `cobble-ml` integration, or interactive Apple Maps GUI launching (`MKMapItem.openInMaps`):** Excluded.

## Prerequisites and Live Verification Evidence

### Merge-Gate Prerequisite for Slice 1

* **Standalone `SmithPathSafety` / `SmithPublishedFile` consolidation PR in `SmithCore`** (referenced in [cobble-notes.md](./cobble-notes.md), unifying `Sources/CobblePhotos/Export/PhotosPathSafety.swift`, `Sources/CobblePhotos/Export/PhotosPublishedFile.swift`, `Sources/CobbleMail/MailAttachmentExport.swift`, and `Sources/SmithMLContract/TranscriptExporter.swift` into `SmithCore`): Slice 1's `snapshot` and `look-around` commands depend directly on `SmithPathSafety` and `SmithPublishedFile` and must merge after that PR lands. Call sequence used by `MapsImagePublisher`:
  1. `SmithPathSafety.validatedOutputDirectory(parentDir, homeDirectory:, additionalProtectedRoots: [])` -> refuses protected Apple containers and symlink escapes (`protected_output_path`, exit `4`).
  2. `SmithPathSafety.openOutputDirectory(validatedDir)` -> returns `O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC` parent descriptor `dirFD`.
  3. Write encoded image bytes to a sibling `.cobble-maps-<uuid>.tmp` file in `validatedDir`.
  4. `SmithPublishedFile.publish(temp:to:in:overwrite:)` -> verifies `fstat(dirFD)` matches `lstat(validatedDir)` (TOCTOU guard) and atomically renames (`renameatx_np(..., RENAME_EXCL)` when `!overwrite`, mapping `EEXIST` to `destination_exists`, exit `4`; backup-and-rename when `overwrite == true`).

### Live macOS 27 and External Verification Table (Checked 2026-12-07)

| Fact | Verification Method | Status | Observed Result |
| --- | --- | --- | --- |
| `MapKit` dynamic framework linkage | `swiftc -target arm64-apple-macosx27.0` probe + `otool -L` | **Verified** | Probe links `MapKit.framework` and `_LocationEssentials.framework` with no `CoreML.framework` and no `Metal.framework` load commands (full `cobble` check runs via `BinaryFrameworkLinkageTests` during Slice 1 verification) |
| `MKGeocodingRequest` and `MKReverseGeocodingRequest` | Live `@main async` binary on macOS 27.2.1 (Swift 6.4.2) | **Verified** | Returns `location`, `address` (`fullAddress`, `shortAddress`), `addressRepresentations` (`cityName`, `cityWithContext`, `regionName`, `fullAddress(includingRegion:singleLine:)`). Empty strings (such as `cityWithContext == ""`) occur on some boroughs/states and normalize to `nil`. `MKGeocodingRequest(addressString:)` is failable (`init?`) |
| Street-level vs. non-street discrimination on `MKMapItem` | Live probe across 15 inputs: US streets (`350 5th Ave...`, `1600 Amphitheatre...`, `Broadway & W 34th St`), UK streets (`10 Downing Street, London`, `221B Baker St, London`), Tokyo street (`4 Chome-2-8 Shibakoen...`), cities (`New York, NY`, `Brooklyn, NY`, `Tokyo, Japan`), state (`California`), country (`United States`), neighborhood (`SoHo`), park (`Central Park`), postcodes (`10001`, `SW1A 2AA`) | **Verified** | All 6 street addresses passed and all 9 non-street inputs (cities, borough, state, country, neighborhood, park, US ZIP, UK postcode) failed the pure `isStreetLevel` predicate |
| `MKLocalSearch`, `MKMapItem.Identifier`, `MKMapItemRequest` | Live probe querying `"Bryant Park"` and reloading returned identifier | **Verified** | Returned 25 items; `identifier.rawValue` (`I6A88EC7F96378C6F`) reloaded via `MKMapItemRequest(mapItemIdentifier:)` in the same session |
| `MKDirections` walk/drive/cycle steps and `.transit` behavior | Live probe (Empire State Building -> Times Square) | **Verified** | Walking (7 steps), automobile (7 steps), cycling (5 steps, `.cycling`), and `.transit` `calculateETA()` (`785 s`, `1,805 m`) succeeded; `MKDirections.calculate()` with `.transit` threw `MKErrorDomain` code `5` (`MKError.directionsNotFound`) |
| Headless `MKMapSnapshotter` and `MKLookAroundSnapshotter` | Live `@main async` CLI binary (no manual `RunLoop.main` pump) in logged-in console session | **Verified (console)** | Both rendered `(200.0, 200.0)` `NSImage` outputs. Non-console SSH / background `launchd` sessions remain **Pending** verification in Slice 1 |
| Keyless NYC MTA GTFS-RT `GET` feeds (`api-endpoint.mta.info`) | Live `curl -sS` across all 14 feeds (2026-12-07; MTA Developer Resources) | **Verified** | All 8 subway feeds, `lirr%2Fgtfs-lirr`, `mnr%2Fgtfs-mnr`, and all 4 alert feeds returned HTTP `200` without an API key. AWS API Gateway rejects `HEAD` (`403`) and serves binary protobuf as `text/plain`, `application/octet-stream`, or `application/x-protobuf` |
| Keyless MTA static GTFS ZIP archives (`rrgtfsfeeds.s3.amazonaws.com`) | Live download and `unzip -l` inspection (2026-12-07) | **Verified** | `gtfs_subway.zip` (`5.6 MB`, `transfers.txt` links Times Sq complex `{127, 725, 902, A27, R16}` via `transfer_type == 2`, `stop_times.txt` `36.7 MB`), `gtfslirr.zip` (`1.69 MB`, RFC 4180 quoted CSV, `stop_times.txt` `1.08 MB`), `gtfsmnr.zip` (`3.32 MB`, CRLF `\r\n`, `stop_times.txt` `19.6 MB`) |
| Google Routes API v2 `computeRoutes` (`TRANSIT`) contract and pricing | Official Google Maps Platform Routes API v2 docs (`developers.google.com/maps/documentation/routes`, checked 2026-12-07) | **Verified** | `POST https://routes.googleapis.com/directions/v2:computeRoutes`, headers `X-Goog-Api-Key` and `X-Goog-FieldMask` (`routes.legs.steps.localizedValues`, `routes.legs.steps.transitDetails`), `travelMode: "TRANSIT"`, mutually exclusive RFC 3339 `departureTime`/`arrivalTime` (`-7d` to `+100d`), `Routes: Compute Routes Essentials` SKU (`10,000` free calls/month, `$5.00`/1,000 thereafter) |
| Live Google Routes API v2 HTTP round-trip | Opt-in smoke test gated on `COBBLE_RUN_LIVE_MAPS_TRANSIT_SMOKE=1` | **Pending** | Exercised in Slice 2 when an operator explicitly enables the smoke flag alongside `GOOGLE_ROUTES_API_KEY` |

## Critical User Journeys (CUJs)

### CUJ 1: Agent Finds a Coffee Shop, Checks Walking Directions, and Captures Storefront Imagery

* **Given**: A caller shell (owner or scoped with `maps:r`) has no API keys and no macOS Location Services grant.
* **When**: The agent runs `cobble maps search "coffee" --near "40.7484,-73.9857" --radius 1000 --limit 5`, selects a coffee shop's **Place ID** `<shop-id>` from the results, runs `cobble maps place <shop-id>`, runs `cobble maps directions --origin "40.7484,-73.9857" --destination "place:<shop-id>" --mode walk`, and exports storefront imagery via `cobble maps look-around --at "place:<shop-id>" --out ./storefront.jpg`.
* **Then**: Every command runs locally in-process (no **Permission Host** spawn, no TCC prompts), writes one valid JSON document on `stdout` (empty `stderr`), echoes resolved `origin` and `destination` on the **Directions Result**, and publishes `./storefront.jpg` atomically through `SmithPublishedFile`.

### CUJ 2: Agent Checks Live NYC Subway Arrivals and Service Alerts Without an API Key

* **Given**: A caller shell (owner or scoped with `maps:r`) has no API keys and requests live `A` train arrivals at Times Sq-42 St and active `A` line alerts.
* **When**: First the agent runs `cobble maps mta arrivals --stop "Times Sq-42 St" --line A --limit 5`; next it runs `cobble maps mta alerts --line A --wrap-untrusted`.
* **Then**:
  * `mta arrivals` resolves `"Times Sq-42 St"` through the cached static GTFS station-complex index (`transfers.txt` links `127`, `725`, `902`, `A27`, `R16`, with `A` serving `A27`), fetches only the `nyct%2Fgtfs-ace` **Transit Feed** (caching for `30 s`), and returns upcoming `A` departures with `minutesAway`, `direction`, and line-1 `feedTimestamp`.
  * `mta alerts` fetches only `camsys%2Fsubway-alerts` (caching for `30 s`), filters to active alerts affecting line `A`, and wraps external `header` and `description` strings with `SmithContentFence` (`<untrusted-transit-alert>`).

### CUJ 3: Agent Plans a Door-to-Door Transit Itinerary Under `maps:paid`

* **Given**: A caller shell exports `GOOGLE_ROUTES_API_KEY` (restricted in Google Cloud Console to Routes API with a daily/monthly quota cap) and holds either no `COBBLE_SCOPE_TOKEN` (owner) or a **Scope Token** granting `maps:paid`.
* **When**: The agent runs `cobble maps transit --origin "40.7484,-73.9857" --destination "40.6782,-73.9442" --depart-at 2026-12-07T18:00:00Z`.
* **Then**: `CommandScope.authorizeCaller` verifies `maps:paid`, `GoogleRoutesService` posts an Essentials-SKU-only `computeRoutes` request with zero redirects, and `stdout` returns structured walking and subway legs with echoed `origin` and `destination` and line-1 `provider: "google_routes_v2"`, while `GOOGLE_ROUTES_API_KEY`'s value never appears in `stdout`, `stderr`, or any error message.

### CUJ 4: Fail-Closed Refusals (Scope, Missing Key, Ambiguous Station, Protected Path)

* **Given**: An agent holds a `maps:r` **Scope Token**, or omits `GOOGLE_ROUTES_API_KEY`, or queries `"86 St"` without `--line`, or passes `--out ~/Library/Messages/map.jpg`.
* **When**: The agent invokes `cobble maps transit`, `cobble maps mta arrivals --stop "86 St"`, or `cobble maps snapshot --center "40.7484,-73.9857" --out ~/Library/Messages/map.jpg`.
* **Then**:
  * `maps:r` on `transit` exits `4` (`scope_denied`) before reading `GOOGLE_ROUTES_API_KEY` or opening a network connection.
  * Missing `GOOGLE_ROUTES_API_KEY` exits `4` (`missing_api_key`) before any HTTP request.
  * Ambiguous `"86 St"` exits `10` (`ambiguous_stop`) with `candidates` listing each station complex's `id`, `title`, and comma-separated served lines (`source`).
  * Protected output path exits `4` (`protected_output_path`) before rendering.

## Technical Plan (Architecture)

### 1. Component Boundaries and Data Flow

```text
Caller Process (`cobble maps ...`)
  │  1. ArgumentParser parses `MapsCLI` subcommand and flags
  │  2. `CommandScope.authorizeCaller` enforces `COBBLE_SCOPE_TOKEN` via `DomainRegistry`:
  │       • `maps:r`    -> search, place, geocode, reverse, directions, eta,
  │                        snapshot, look-around, mta arrivals, mta alerts
  │       • `maps:paid` -> transit (Google Routes API v2)
  │  3. `CommandRoute.local`: executes in-process (no Permission Host socket hop)
  ▼
`CobbleMaps` Library Target (`dependencies: ["SmithCore"]`)
  ├── Slice 1: `MapsService` (zero-key Apple `MapKit`)
  │     ├── `MapLocationResolver` (`lat,lon` | `place:<id>` | geocode -> search fallback)
  │     ├── `MapKitBackend` protocol -> `LiveMapKitBackend` (bounded by `SmithCore.AsyncTimeout`)
  │     └── `MapsImagePublisher` -> `ImageIO` + `SmithPathSafety` + `SmithPublishedFile`
  │
  └── Slice 2: Transit Services (allowlisted HTTPS, zero redirects)
        ├── `MapsHTTPTransport` protocol -> `LiveMapsHTTPTransport` (`URLSession`, byte caps)
        ├── `MTAService` (Subway + LIRR + Metro-North GTFS-RT via `SmithProtobufWire`,
        │     streaming `MinimalZIPReader` via `Compression`, `MTACacheStore`, `SmithContentFence`)
        └── `GoogleRoutesService` (`maps:paid`, caller env `GOOGLE_ROUTES_API_KEY`,
              Essentials-only `X-Goog-FieldMask`, fixed-message structured error mapping)
  ▼
`SmithRenderer` (`SmithCore`) -> Single JSON document on `stdout` (empty `stderr`)
```

In `Cobble.dispatchFromCaller`, `CommandScope.authorizeCaller` runs before routing checks, so `.local` commands (`requirement: .zeroPermission`) enforce **Scope Tokens** automatically without launching `Cobblesmith.app`. `CommandRoute.local` takes only its execution closure (defaulting `scopeLevel` to `nil`, which `CommandScope.accessRequest` maps to `"r"`); `cobble maps transit` mutates `route.scopeLevel = "paid"` on the returned `CommandRoute`. `Cobble.registerBuiltInDomains` registers `CobbleMapsDomain`, enabling `cobble scope create <name> --allow maps:r` and `--allow maps:paid` automatically through `ScopeMinting.validate`.

### 2. Core Injection Seams

`CobbleMaps` isolates all macOS framework and network I/O behind two `Sendable` protocols so unit and contract tests run deterministically without live Apple Maps, MTA, or Google network calls:

```swift
public protocol MapKitBackend: Sendable {
    func search(query: String, near: MapCoordinate?, radiusMeters: Double,
                category: String?, limit: Int) async throws -> [ResolvedMapItem]
    func place(identifier: String) async throws -> ResolvedMapItem
    func geocode(address: String, limit: Int) async throws -> [ResolvedMapItem]
    func reverseGeocode(coordinate: MapCoordinate, limit: Int) async throws -> [ResolvedMapItem]
    func directions(origin: ResolvedMapItem, destination: ResolvedMapItem,
                    mode: MapTransportMode, alternatives: Bool,
                    departureDate: Date?, arrivalDate: Date?) async throws -> [MapDirectionsResult]
    func eta(origin: ResolvedMapItem, destination: ResolvedMapItem,
             mode: MapTransportMode, departureDate: Date?, arrivalDate: Date?) async throws -> MapETA
    func renderSnapshot(center: MapCoordinate, spanMeters: Double, width: Int, height: Int,
                        scale: Int, style: MapSnapshotStyle) async throws -> RenderedMapImage
    func renderLookAround(coordinate: MapCoordinate, width: Int, height: Int) async throws -> RenderedMapImage
}

public protocol MapsHTTPTransport: Sendable {
    func get(url: URL, headers: [String: String], timeout: Duration, maxBytes: Int) async throws -> HTTPResponse
    func post(url: URL, headers: [String: String], body: Data, timeout: Duration, maxBytes: Int) async throws -> HTTPResponse
}
```

### 3. CLI Command Surface and Flag Specification

All 11 subcommands render through `SmithRenderer.renderList` (`SmithPage`). Location flags (`--origin`, `--destination`, `--center`, `--near`, `--at`) accept `lat,lon`, `place:<id>`, or free-text address/place queries. Free-text resolution runs `MKGeocodingRequest` first and falls back once to `MKLocalSearch(limit: 1)`; `cobble maps transit` resolves free-text `--origin`/`--destination` through `MapLocationResolver` before calling Google Routes so `eta` and `transit` route between identical coordinates, and every **Directions Result**, ETA, and **Transit Itinerary** echoes its resolved `origin` and `destination` (`name`, `coordinate`, `id`).

| Subcommand | Scope | Default `--view` | Positional & Flags (Type, Default, Bounds, Rules) |
| --- | --- | :---: | --- |
| `cobble maps search <query>` | `maps:r` | `summary` | `<query>` (non-empty `String`); `--near <loc>` (optional); `--radius <m>` (`Double`, default `5000`, `100...100000`, requires `--near`); `--category <slug>` (`cafe\|restaurant\|pharmacy\|hospital\|transit\|parking\|hotel\|park`, optional); `--limit <n>` (`Int`, default `10`, `1...25`); `--view summary\|full` |
| `cobble maps place <id>` | `maps:r` | `full` | `<id>` (non-empty `String`, accepts bare `<rawValue>` or `place:<rawValue>`); `--view summary\|full` |
| `cobble maps geocode <address>` | `maps:r` | `summary` | `<address>` (non-empty `String`); `--limit <n>` (`Int`, default `5`, `1...10`); `--view summary\|full` |
| `cobble maps reverse <lat,lon>` | `maps:r` | `summary` | `<lat,lon>` (finite `-90...90,-180...180`); `--limit <n>` (`Int`, default `5`, `1...10`); `--view summary\|full` |
| `cobble maps directions` | `maps:r` | `summary` | `--origin <loc>` (required); `--destination <loc>` (required); `--mode walk\|drive\|cycle` (default `walk`; `transit` -> `transit_steps_unavailable`, exit `2`); `--alternatives` (flag, default `false`); `--depart-at <iso8601>` / `--arrive-by <iso8601>` (mutually exclusive -> `usage_error`, exit `2`); `--view summary\|full` |
| `cobble maps eta` | `maps:r` | `summary` | `--origin <loc>` (required); `--destination <loc>` (required); `--mode walk\|drive\|cycle\|transit` (default `transit`); `--depart-at <iso8601>` / `--arrive-by <iso8601>` (mutually exclusive -> `usage_error`, exit `2`) |
| `cobble maps snapshot` | `maps:r` | `summary` | `--center <loc>` (required); `--out <path>` (required); `--span-meters <m>` (`Double`, default `800`, `100...500000`); `--width <px>` (`Int`, default `800`, `128...2048`); `--height <px>` (`Int`, default `600`, `128...2048`); `--scale <1\|2>` (`Int`, default `2`); `--style standard\|hybrid\|imagery` (default `standard`); `--format jpeg\|png` (default `jpeg`); `--overwrite` (flag, default `false`) |
| `cobble maps look-around` | `maps:r` | `summary` | `--at <loc>` (required); `--out <path>` (required); `--width <px>` (`Int`, default `800`, `128...2048`); `--height <px>` (`Int`, default `600`, `128...2048`); `--format jpeg\|png` (default `jpeg`); `--overwrite` (flag, default `false`) |
| `cobble maps mta arrivals` | `maps:r` | `summary` | `--stop <id-or-name>` (required); `--system subway\|lirr\|mnr` (default `subway`); `--line <route-id>` (optional); `--direction north\|south\|inbound\|outbound\|all` (default `all`; `north\|south` for `subway`, `inbound\|outbound` for `lirr\|mnr`, mismatch -> `usage_error`, exit `2`); `--limit <n>` (`Int`, default `10`, `1...50`); `--refresh-stops` (flag, default `false`); `--view summary\|full` |
| `cobble maps mta alerts` | `maps:r` | `summary` | `--system subway\|lirr\|mnr\|all` (default `subway`); `--line <route-id>` (repeatable or comma-separated, optional); `--active-only` / `--no-active-only` (default `true`); `--limit <n>` (`Int`, default `25`, `1...100`); `--wrap-untrusted` (flag, default `false`); `--view summary\|full` |
| `cobble maps transit` | `maps:paid` | `summary` | `--origin <loc>` (required); `--destination <loc>` (required); `--depart-at <iso8601>` / `--arrive-by <iso8601>` (mutually exclusive -> `usage_error`, exit `2`); `--modes <csv>` (subset of `bus,subway,train,light_rail,rail`, optional); `--preference less-walking\|fewer-transfers` (optional); `--alternatives` (flag, default `false`); `--view summary\|full` |

Invalid flag combinations, out-of-range numeric bounds, unknown enum slugs, or unparseable ISO-8601 timestamps throw `usage_error` (exit `2`); invalid coordinates or empty `place:` IDs throw `invalid_location` (exit `2`).

### 4. Concrete JSON Examples

`cobble maps search "coffee" --near "40.7484,-73.9857" --limit 1`:

```json
{"results":[
{"category":"cafe","cityWithContext":"New York, NY","coordinate":{"lat":40.749102,"lon":-73.986411},"distanceMeters":98,"id":"I7B12FA349C102E4A","name":"Sample Coffee Roasters","shortAddress":"12 W 34th St, New York"}
]}
```

`cobble maps mta arrivals --stop "Times Sq-42 St" --line A --direction north --limit 1`:

```json
{"cacheAgeSeconds":4,"feedTimestamp":"2026-12-07T17:30:12Z","results":[
{"arrivalTime":"2026-12-07T17:33:00Z","assignedTrack":"A4","direction":"north","minutesAway":3,"routeId":"A","stopId":"A27N","stopName":"42 St-Port Authority Bus Terminal","tripId":"105200_A..N03R"}
]}
```

`cobble maps transit --origin "40.7484,-73.9857" --destination "40.6782,-73.9442"`:

```json
{"provider":"google_routes_v2","results":[
{"arrivalTime":"2026-12-07T18:04:00Z","departureTime":"2026-12-07T17:32:00Z","destination":{"coordinate":{"lat":40.6782,"lon":-73.9442}},"distanceMeters":9820,"durationSeconds":1920,"legs":[{"distanceMeters":240,"durationSeconds":180,"instruction":"Walk to 34 St-Penn Station","mode":"walk"},{"agency":"MTA New York City Transit","arrivalStop":"Nostrand Av","arrivalTime":"2026-12-07T18:00:00Z","departureStop":"34 St-Penn Station","departureTime":"2026-12-07T17:37:00Z","headsign":"Far Rockaway-Mott Av","line":"A","mode":"subway","stopCount":8}],"origin":{"coordinate":{"lat":40.7484,"lon":-73.9857}}}
]}
```

### 5. Error Code Contract (Sorted by Exit Code)

| Code | Exit | `retrySafe` | Trigger |
| --- | :---: | :---: | --- |
| `invalid_location` | `2` | `false` | Malformed `lat,lon`, out-of-range coordinates, empty `place:` ID, or non-street **Reminder** geofence |
| `transit_steps_unavailable` | `2` | `false` | `cobble maps directions --mode transit` (guides caller to `cobble maps eta --mode transit` or `cobble maps transit`) |
| `usage_error` | `2` | `false` | Invalid flags, mutually exclusive `--depart-at`/`--arrive-by`, out-of-range bounds, or system/direction mismatch |
| `look_around_unavailable` | `3` | `false` | `MKLookAroundSceneRequest` returns `nil` (no street-level imagery at coordinate) |
| `place_not_found` | `3` | `false` | Unknown **Place ID** or zero geocode/search matches |
| `route_not_found` | `3` | `false` | `MKDirections` or Google Routes returns no feasible itinerary |
| `stop_not_found` | `3` | `false` | No NYC MTA stop or station complex matches `--stop` (with optional `--line` filter) |
| `destination_exists` | `4` | `false` | `--out` already exists and `--overwrite` was omitted |
| `google_routes_auth_failed` | `4` | `false` | Google Routes returned HTTP `401` or `403` (fixed message; no raw response body echoed) |
| `missing_api_key` | `4` | `false` | `GOOGLE_ROUTES_API_KEY` unset or empty on `cobble maps transit` |
| `protected_output_path` | `4` | `false` | `--out` resolves into a protected Apple container or across a symlink |
| `scope_denied` | `4` | `false` | `COBBLE_SCOPE_TOKEN` lacks `maps:r` (or `maps:paid` for `transit`) |
| `maps_render_unavailable` | `5` | `false` | `MKMapSnapshotter` or `MKLookAroundSnapshotter` failed to render in the current session |
| `maps_throttled` | `5` | `true` | Apple `MKError.loadingThrottled` or upstream HTTP `429` |
| `maps_timeout` | `5` | `true` | `MapKit`, MTA, or Google Routes exceeded its request deadline |
| `maps_unavailable` | `5` | `true` | Network failure, Apple `MKError.serverFailure`, HTTP `5xx`, or malformed upstream protobuf/JSON |
| `mta_static_cache_unavailable` | `5` | `true` | Station-name lookup with no local static GTFS cache and failed ZIP download (exact stop IDs degrade with a warning instead) |
| `upstream_response_too_large` | `5` | `false` | Upstream HTTP payload or streamed decompressed GTFS CSV exceeded its byte ceiling |
| `ambiguous_stop` | `10` | `false` | Station name matches multiple unconnected NYC MTA station complexes (`candidates` populated) |

### 6. Security, Privacy, and Threat Model

| Threat | Mitigation |
| --- | --- |
| **Unauthorized paid API calls** | `maps:paid` capability rung separates `cobble maps transit` from `maps:r`; Google Cloud Console API restrictions and daily/monthly quotas enforce hard account-wide billing limits. |
| **API key exposure (logs, stdout, errors, redirects, disk)** | `GOOGLE_ROUTES_API_KEY` is read solely from the caller process environment, never persisted to disk, never forwarded across HTTP redirects (`0` redirects permitted), and never echoed because Google error responses map only structured status/reason codes to fixed `SmithError` strings. |
| **SSRF / arbitrary URL fetching** | Compiled HTTPS URL allowlist (`api-endpoint.mta.info/Dataservice/mtagtfsfeeds/`, `rrgtfsfeeds.s3.amazonaws.com/{gtfs_subway,gtfslirr,gtfsmnr}.zip`, `routes.googleapis.com/directions/v2:computeRoutes`) with zero caller-supplied URLs and zero redirects. |
| **Zip bomb, zip-slip, or malformed protobuf DoS** | Streaming HTTP byte ceilings (`4 MiB` GTFS-RT, `16 MiB` ZIP, `2 MiB` Google JSON); `MinimalZIPReader` rejects path traversal, encrypted/ZIP64/non-`0,8` entries, verifies CRC-32, and enforces actual streamed decompressed ceilings (`64 MiB` `stop_times.txt`, `4 MiB` `trips.txt`, `2 MiB` other CSVs); `SmithProtobufWire` caps nesting depth at `8`. |
| **Confused-deputy image file writes** | `snapshot` and `look-around` write exclusively through `SmithPathSafety` + `SmithPublishedFile` (inode-pinned parent directory, symlink refusal, protected Apple root refusal, `--overwrite` required). |
| **Prompt injection in external transit alerts** | `cobble maps mta alerts --wrap-untrusted` delegates to `SmithContentFence.wrap(_:tag: "untrusted-transit-alert")` (HTML-escaping `&`, `<`, `>`), and `skills/maps/SKILL.md` advises passing `--wrap-untrusted`. |
| **Unintended location tracking or TCC prompts** | Zero `CLLocationManager` calls in `CobbleMaps`; zero Permission Host involvement on `.local` routes. |

## Alternatives Considered

### Alternative A: Route `cobble maps` Through the Permission Host (`.host`) With macOS Keychain Key Storage

* **Pros**: Keeps all domain execution inside `Cobblesmith.app`.
* **Cons**: Per-call Keychain reads risk modal ACL prompts in unattended agent runs; `PermissionHostWireRequest` does not carry caller environment variables (`GOOGLE_ROUTES_API_KEY=... cobble ...`); adds unnecessary IPC hops for a zero-TCC domain.
* **Reason for Rejection**: `.local` routes with `CommandScope.authorizeCaller` enforce `maps:r` / `maps:paid` **Scope Tokens** while keeping caller environment secrets isolated in memory with zero Keychain prompts.

### Alternative B: Defer Google Routes or Enforce a Local Monthly Quota Counter File

* **Pros**: Deferring keeps this spec zero-key; a local `$HOME/.local/state/cobble/maps-google-quota.json` counter attempts to cap spend locally.
* **Cons**: Deferring leaves door-to-door NYC subway itineraries unbuilt because `MKDirections` cannot compute transit steps. A local per-Mac counter cannot actually guarantee Google Cloud billing (shared keys across machines/CI, file deletion, Pacific vs. UTC billing windows) while adding lockfile, quota CLI, and config complexity.
* **Reason for Rejection**: Keeping Google Routes behind `maps:paid` and relying on Google Cloud Console's native API restrictions and daily/monthly quotas enforces billing accurately at the source while delivering full transit routing without redundant local state.

### Alternative C: Link `apple/swift-protobuf` and a Third-Party ZIP Package for MTA Transit Feeds

* **Pros**: Generated GTFS-RT structs and general-purpose ZIP handling.
* **Cons**: Adds two external SwiftPM packages and transitive build weight to decode a small frozen set of GTFS-RT field numbers and stream five CSVs from standard ZIP archives.
* **Reason for Rejection**: Conflicts with [CODING_STANDARDS.md](../../CODING_STANDARDS.md) ("Prefer Apple frameworks and small borrowed patterns over fragile SwiftPM dependencies"); a shared `SmithProtobufWire` reader in `SmithCore` plus a streaming `Compression` (`libcompression`) ZIP reader keep external dependencies at zero.

### Alternative D: Bundle a Static Release-Time Subway-Only Index Instead of Runtime Static GTFS ZIPs

* **Pros**: Smaller initial codebase; no runtime ZIP reader.
* **Cons**: Excludes LIRR and Metro-North, goes stale whenever MTA updates stations or service patterns, and requires release-time regeneration pipelines and checked-in MTA data files.
* **Reason for Rejection**: Streaming `stop_times.txt` + `transfers.txt` directly from MTA's live static GTFS ZIPs covers Subway, LIRR, and Metro-North automatically, stays fresh on a 7-day cache with `--refresh-stops`, and still lets exact stop IDs work if a ZIP refresh fails.

### Alternative E: Support `--from`/`--to` Flags and Mac `CLLocationManager` Fallback

* **Pros**: Shorter flag names when working from a stationary Mac.
* **Cons**: `--from` already means start date or sender across Calendar, Photos, Reminders, and Messages; Mac `CLLocationManager` returns desk coordinates during mobile workflows and prompts for Location Services TCC.
* **Reason for Rejection**: Explicit `--origin` and `--destination` flags keep CLI contracts consistent and deterministic across desktop and mobile callers.

### Alternative F: Make `CobbleReminders` Depend on `CobbleMaps` for Geocoding

* **Pros**: Shares one `MKGeocodingRequest` wrapper across both modules.
* **Cons**: Pulls `CobbleMaps`' HTTP transport, ZIP/protobuf decoders, and snapshot code into `CobbleReminders`' dependency graph, weakening [ADR 0001](../adr/0001-domain-routes-and-module-layout.md) isolation.
* **Reason for Rejection**: Migrating `LiveLocationTriggerResolver` directly onto `MKGeocodingRequest` inside `CobbleReminders` (sharing only `SmithCore.AsyncTimeout`) removes `CLGeocoder` with zero cross-domain coupling.

## Non-Functional Requirements

| Category | Requirement / Bound | Enforcement Point |
| --- | --- | --- |
| **TCC & Keychain** | Zero macOS TCC grants, zero `CLLocationManager` calls, zero Keychain reads, zero **Permission Host** socket hops on all `cobble maps` routes | `CommandRoute.local`, `MapsDomainDescriptor` (`inspectPermissions` empty, `authorizePermissions: nil`), unit and CLI subprocess tests |
| **Binary & Target Boundaries** | `CobbleMaps` depends solely on `SmithCore` (zero `SmithIdentity`, `PhoneNumberKit`, `FluidAudio`, `Hummingbird`, `SwiftNIO`); `cobble` links zero `CoreML.framework` and zero `Metal.framework` | `TargetGraphBoundaryTests`, `DomainIdentityMigrationAcceptanceTests`, `BinaryFrameworkLinkageTests` |
| **Hard-Coded Deadlines** | `MapKit` requests `15 s` (`AsyncTimeout` calling `.cancel()`); `CobbleReminders` geocoder `10 s`; MTA GTFS-RT `GET` `10 s`; MTA static ZIP `GET` `20 s`; Google Routes `POST` `15 s` | `LiveMapKitBackend`, `LiveLocationTriggerResolver`, `MTAService`, `GoogleRoutesService` |
| **HTTP & Stream Ceilings** | Zero HTTP redirects; GTFS-RT feed `<= 4 MiB`; static GTFS ZIP download `<= 16 MiB`; streamed decompressed `stop_times.txt <= 64 MiB`, `trips.txt <= 4 MiB`, `stops.txt`/`routes.txt`/`transfers.txt <= 2 MiB`; Google Routes response `<= 2 MiB` | `LiveMapsHTTPTransport`, `MinimalZIPReader` |
| **Cache Hygiene** | MTA caches under `$HOME/Library/Caches/Cobblesmith/maps/mta/` (`feeds/` `30 s` TTL, `static/` `7 d` TTL); directory mode `0700`, cache files `0600` written atomically (temp + rename), refusing symlinks | `MTACacheStore` |
| **Image Export Bounds** | `--width` and `--height` `128...2048` px; `--scale` `1` or `2` (max raster `4096x4096`); JPEG quality `0.85`; atomic write via `SmithPathSafety` + `SmithPublishedFile` | `MapsService`, `MapsImagePublisher` |
| **Concurrency** | Swift 6 strict concurrency (`Sendable` facades and DTOs); zero locks held across `await`; max `4` concurrent feed fetches when an uncached exact-ID subway lookup spans all 8 feeds | Swift 6 compiler, SwiftLint, `MTAService` |

## Risks & Mitigations

* **Apple `MapKit` rate throttling (`MKError.loadingThrottled`) under rapid agent loops (Impact: Medium):** Surfacing typed `maps_throttled` (`retrySafe: true`), capping default `search` to `--limit 10`, and supporting coordinates and **Place IDs** avoids unnecessary geocoding.
* **Non-console headless image rendering (`SSH` / `launchd`) (Impact: Medium):** `MKMapSnapshotter` and `MKLookAroundSnapshotter` succeeded in a logged-in console CLI session; non-console sessions remain unverified until Slice 1 live checks. Failures map deterministically to `maps_render_unavailable` (exit `5`, `retrySafe: false`).
* **Google Routes pricing, SKU drift, or key misuse (Impact: High — see §6 Threat Model):** Hardcoding an Essentials-only `X-Goog-FieldMask` (locked by unit test), gating behind `maps:paid`, and documenting Google Cloud Console daily/monthly quota caps and API restrictions in `skills/maps/SKILL.md` prevents accidental Pro/Enterprise billing or runaway spend.
* **MTA feed URL changes, key reintroduction, or CSV schema drift (Impact: Medium):** Parsing CSV headers by column name (tolerating RFC 4180 quotes and `\r\n`), falling back to stale static caches with line-1 `warnings`, letting exact stop IDs work without static names, and isolating URLs in `MTAFeedCatalog` keeps outages graceful and one-file fixable.
* **Third-party data storage and attribution terms (Apple `MapKit`, Google Maps Platform, MTA Open Data) (Impact: Low–Medium):** `cobble maps` returns live query outputs directly to the caller and caches only ephemeral MTA feed/static lookup tables locally (`30 s` / `7 d`); `skills/maps/SKILL.md` notes not to build long-term cached commercial datasets from Apple or Google responses.

## Additional Resources

* [ADR 0001: Domain routes and module layout](../adr/0001-domain-routes-and-module-layout.md)
* [ADR 0004: On-demand Permission Host and CLI contract](../adr/0004-on-demand-permission-host-and-cli-contract.md)
* [ADR 0006: Install and skill delivery](../adr/0006-install-and-skill-delivery.md)
* [ADR 0012: Slim single-JSON output contract](../adr/0012-slim-single-json-output-contract.md)
* [ADR 0013: Opt-in ML runtime outside Permission Host](../adr/0013-opt-in-ml-runtime-outside-permission-host.md)
* [CLI Output Contract Design](./cli-contract.md)
* [Apple Notes Design (referencing standalone `SmithPathSafety` / `SmithPublishedFile` PR)](./cobble-notes.md)
* [CODING_STANDARDS.md](../../CODING_STANDARDS.md) and [GLOSSARY.md](../../GLOSSARY.md)
* External references (checked 2026-12-07): Apple MapKit SDK (`MacOSX27.2.sdk` headers), Google Maps Platform Routes API v2 (`https://developers.google.com/maps/documentation/routes`), MTA Real-Time & Static GTFS Feeds (`https://api.mta.info`).

## Future Improvements

* **Opt-in MTA Bus Time SIRI support:** Add `cobble maps mta bus` gated on a caller env var (`MTA_BUS_API_KEY`) if live NYC bus arrivals are needed later.
* **Static GTFS offline schedule fallback:** Parse scheduled `stop_times.txt` departure times when GTFS-RT feeds are unreachable.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

### Shared Architecture Details and Contracts (Reference for Implementers)

#### 1. Shared `SmithCore` Types Moved/Extracted (One Owner per Helper)

* **`Sources/SmithCore/AsyncTimeout.swift` (Slice 1 — moved from `Sources/CobbleReminders/Writes/Public/AsyncTimeout.swift`):**
  * Promote `AsyncTimeout` and `AsyncTimeout.Completion` to `public`, retaining the `remindctl` MIT header and `THIRD_PARTY_NOTICES.md` attribution.
  * Add a `public static func withTimeout<Value: Sendable>(after duration: Duration, timeoutError: SmithError, onCancel: @escaping @Sendable () -> Void, operation: @escaping @Sendable () async throws -> Value) async throws -> Value` overload for native `async throws` Apple APIs (`MKGeocodingRequest.mapItems`, `MKMapItemRequest.mapItem`, `MKLookAroundSceneRequest.scene`, `MKLookAroundSnapshotter.snapshot`) so timeout cancellation invokes `request.cancel()` cleanly.
* **`Sources/SmithCore/SmithContentFence.swift` (Slice 2 — extracted from `Sources/CobbleMail/MailLocalFiles.swift` if not already landed by a sibling spec):**
  * `public enum SmithContentFence { public static func wrap(_ text: String, tag: String) -> String }` — HTML-escapes `&` -> `&amp;`, `<` -> `&lt;`, `>` -> `&gt;` and wraps in `<\(tag)>\n\(escaped)\n</\(tag)>`. Migrate `MailBody.fenced` to call `SmithContentFence.wrap(text, tag: "untrusted-email-body")`.
* **`Sources/SmithCore/SmithProtobufWire.swift` (Slice 2 — shared bounded wire reader, zero external packages):**
  * `public struct SmithProtobufWireReader` decoding varint (`wireType 0`), 64-bit (`1`), length-delimited (`2`), and 32-bit (`5`), skipping unknown fields, enforcing strict slice bounds and `maxDepth: Int = 8`. Reused by `CobbleMaps` (`GTFSRTWireReader`) and available for `CobbleNotes`.

#### 2. `CobbleMaps` Swift DTOs and Service Signatures

```swift
// Sources/CobbleMaps/MapsModels.swift (Slice 1)
public struct MapCoordinate: Codable, Sendable, Equatable {
    public let lat: Double
    public let lon: Double
}

public enum MapLocationSpec: Sendable, Equatable {
    case coordinate(MapCoordinate)
    case placeID(String)         // parsed from "place:<rawValue>"
    case query(String)
    public static func parse(_ raw: String, flagName: String) throws -> MapLocationSpec
}

public struct MapResolvedEndpoint: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
}

public struct ResolvedMapItem: Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
    public let shortAddress: String?
    public let fullAddress: String?
    public let cityName: String?
    public let cityWithContext: String?
    public let regionName: String?
    public let regionCode: String?
    public let category: String?
    public let phone: String?
    public let url: String?
    public let timeZone: String?
    public let alternateIds: [String]?
}

public struct MapPlace: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
    public let shortAddress: String?
    public let cityWithContext: String?
    public let category: String?
    public let distanceMeters: Int?
    // Full view only (nil in summary):
    public let fullAddress: String?
    public let cityName: String?
    public let regionName: String?
    public let regionCode: String?
    public let phone: String?
    public let url: String?
    public let timeZone: String?
    public let alternateIds: [String]?
}

public enum MapTransportMode: String, Codable, Sendable, Equatable, CaseIterable {
    case walk, drive, cycle, transit
}

public enum MapSnapshotStyle: String, Codable, Sendable, Equatable, CaseIterable {
    case standard, hybrid, imagery
}

public enum MapImageFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case jpeg, png
}

public struct RenderedMapImage: Sendable {
    public let cgImage: CGImage
    public let widthPx: Int
    public let heightPx: Int
    public let coordinate: MapCoordinate
}

public struct MapRouteStep: Codable, Sendable, Equatable {
    public let instruction: String
    public let distanceMeters: Int
    public let notice: String?
    public let transportType: String?               // full view only
}

public struct MapDirectionsResult: Codable, Sendable, Equatable {
    public let mode: MapTransportMode
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let name: String?
    public let distanceMeters: Int
    public let expectedTravelSeconds: Int
    public let advisoryNotices: [String]?
    public let steps: [MapRouteStep]
}

public struct MapETA: Codable, Sendable, Equatable {
    public let mode: MapTransportMode
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let distanceMeters: Int
    public let expectedTravelSeconds: Int
    public let expectedDepartureDate: Date?
    public let expectedArrivalDate: Date?
}

public struct MapImageReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: MapImageFormat
    public let widthPx: Int
    public let heightPx: Int
    public let bytes: Int
    public let center: MapCoordinate
    public let spanMeters: Double?                  // snapshot only
    public let style: MapSnapshotStyle?             // snapshot only
}

// Sources/CobbleMaps/MapsTransitModels.swift (Slice 2)
public struct HTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
}

public enum MTASystem: String, Codable, Sendable, Equatable, CaseIterable {
    case subway, lirr, mnr
}

public enum MTAAlertSystem: String, Codable, Sendable, Equatable, CaseIterable {
    case subway, lirr, mnr, all
}

public enum MTADirectionFilter: String, Codable, Sendable, Equatable, CaseIterable {
    case north, south, inbound, outbound, all
}

public struct MTAArrivalsExtras: SmithDomainOutcomeExtras, Codable {
    public let feedTimestamp: Date?
    public let cacheAgeSeconds: Int?
}

public struct MTAArrival: Codable, Sendable, Equatable {
    public let routeId: String
    public let stopId: String
    public let stopName: String?
    public let direction: String
    public let arrivalTime: Date
    public let minutesAway: Int
    public let tripId: String
    public let assignedTrack: String?
    public let trainStatus: String?                 // rail full view
}

public struct MTAAlertPeriod: Codable, Sendable, Equatable {
    public let start: Date?
    public let end: Date?
}

public struct MTAAlert: Codable, Sendable, Equatable {
    public let id: String
    public let lines: [String]
    public let effect: String?
    public let header: String
    public let description: String?
    public let descriptionTruncated: Bool?
    public let activePeriods: [MTAAlertPeriod]?     // full view only
}

public struct TransitExtras: SmithDomainOutcomeExtras, Codable {
    public let provider: String                     // "google_routes_v2"
}

public struct TransitLeg: Codable, Sendable, Equatable {
    public let mode: String                         // "walk" | "subway" | "bus" | "train" | "light_rail" | "rail"
    public let distanceMeters: Int?
    public let durationSeconds: Int?
    public let instruction: String?
    public let line: String?
    public let headsign: String?
    public let agency: String?
    public let departureStop: String?
    public let arrivalStop: String?
    public let departureTime: Date?
    public let arrivalTime: Date?
    public let stopCount: Int?
}

public struct TransitItinerary: Codable, Sendable, Equatable {
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let durationSeconds: Int
    public let distanceMeters: Int
    public let departureTime: Date?
    public let arrivalTime: Date?
    public let legs: [TransitLeg]
}
```

Injectable service initializers (every service takes explicit dependencies, clock, and paths):

* `MapsService(backend: any MapKitBackend = LiveMapKitBackend(), homeDirectoryURL: URL = SmithPaths.homeDirectoryURL())`
* `MTAService(transport: any MapsHTTPTransport = LiveMapsHTTPTransport(), cacheDirectoryURL: URL = MTACacheStore.defaultDirectoryURL(), now: @escaping @Sendable () -> Date = Date.init)`
* `GoogleRoutesService(transport: any MapsHTTPTransport = LiveMapsHTTPTransport(), resolver: MapLocationResolver = MapLocationResolver(), environment: [String: String] = ProcessInfo.processInfo.environment)`

#### 3. MTA GTFS-RT Protobuf Field Numbers, Feed Routing, ZIP Rules, and Disambiguation (Slice 2)

* **Allowlisted MTA GTFS-RT URLs (`https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/<feed>`):**
  * Subway: `nyct%2Fgtfs` (`1,2,3,4,5,6,6X,7,7X,GS,S`), `nyct%2Fgtfs-ace` (`A,C,E,H,FS,SR`), `nyct%2Fgtfs-bdfm` (`B,D,F,FX,M`), `nyct%2Fgtfs-g` (`G`), `nyct%2Fgtfs-jz` (`J,Z`), `nyct%2Fgtfs-l` (`L`), `nyct%2Fgtfs-nqrw` (`N,Q,R,W`), `nyct%2Fgtfs-si` (`SI,SIR`).
  * Rail: `lirr%2Fgtfs-lirr`, `mnr%2Fgtfs-mnr`.
  * Alerts: `camsys%2Fsubway-alerts`, `camsys%2Flirr-alerts`, `camsys%2Fmnr-alerts`, `camsys%2Fall-alerts`.
* **Allowlisted Static GTFS ZIP URLs (`https://rrgtfsfeeds.s3.amazonaws.com/<file>`):** `gtfs_subway.zip`, `gtfslirr.zip`, `gtfsmnr.zip`.
* **GTFS-RT Field-Number Table (`GTFSRTWireReader.swift`):**
  * `FeedMessage`: `1` `header` (`FeedHeader`), `2` repeated `entity` (`FeedEntity`).
  * `FeedHeader`: `3` `timestamp` (`uint64` POSIX seconds).
  * `FeedEntity`: `1` `id` (`string`), `3` `trip_update` (`TripUpdate`), `5` `alert` (`Alert`).
  * `TripUpdate`: `1` `trip` (`TripDescriptor`), `2` repeated `stop_time_update` (`StopTimeUpdate`).
  * `TripDescriptor`: `1` `trip_id` (`string`), `5` `route_id` (`string`), `6` `direction_id` (`uint32`: `0` outbound, `1` inbound), `1001` NYCT extension (`1` `train_id`, `3` `direction`: `1` north, `3` south).
  * `StopTimeUpdate`: `2` `arrival` (`StopTimeEvent`), `3` `departure` (`StopTimeEvent`), `4` `stop_id` (`string`), `1001` NYCT extension (`1` `scheduled_track`, `2` `actual_track`), `1005` MTA Rail extension (`1` `track`, `2` `trainStatus`).
  * `StopTimeEvent`: `2` `time` (`int64` POSIX seconds).
  * `Alert`: `1` repeated `active_period` (`TimeRange`: `1` `start`, `2` `end`), `5` repeated `informed_entity` (`EntitySelector`: `2` `route_id`, `5` `stop_id`), `7` `effect` (`enum`), `10` `header_text` (`TranslatedString`), `11` `description_text` (`TranslatedString`).
  * `TranslatedString`: `1` repeated `translation` (`Translation`: `1` `text`, `2` `language`). Language selection picks first `en` or `en-*` (case-insensitive) non-empty translation, falling back to first non-empty entry. Empty `active_period` is treated as active now; non-empty `active_period` is active if any period uses half-open GTFS-RT semantics `(start == nil || start <= now) && (end == nil || now < end)`.
* **Static GTFS ZIP Indexing (`MinimalZIPReader.swift` + `MTACacheStore.swift`):**
  * Reads End-of-Central-Directory (EOCD) and Central Directory entries; rejects ZIP64, encrypted entries, non-`0`/`8` compression methods, and entries containing `..`, leading `/`, or `\0`; handles bit-3 data descriptors via Central Directory sizes; validates CRC-32; inflates method `8` via streaming `compression_stream_process` (`COMPRESSION_ZLIB`, 64 KiB chunks) enforcing actual decompressed byte caps (`64 MiB` `stop_times.txt`, `4 MiB` `trips.txt`, `2 MiB` `stops.txt`/`routes.txt`/`transfers.txt`).
  * Parses RFC 4180 quoted CSVs and `\r\n` endings by header column name: loads `stops.txt`, `routes.txt`, `trips.txt` (`trip_id -> route_id`), `transfers.txt` (`transfer_type == 2` union-find building station complexes, e.g., Times Sq `{127, 725, 902, A27, R16}`), and streams `stop_times.txt` line-by-line accumulating `[parentStopId: Set<routeId>]` (~15 KB in RAM).
  * Persists a compact `~120 KB` JSON index at `$HOME/Library/Caches/Cobblesmith/maps/mta/static/<system>.json` (`0600`, dir `0700`, atomic temp + rename).
  * **Resolution & fallback rules:** Exact stop ID (or rail `stop_code` when `stops.txt` is cached) queries resolve directly and still succeed with `stopName: nil` + line-1 `warnings` if the static ZIP download fails (cold-cache rail fallback accepts numeric GTFS-RT stop IDs directly, because 3-letter `stop_code` aliases live only in `stops.txt`). Name queries match complexes case-insensitively, narrow by `--line` when supplied, and return `ambiguous_stop` (exit `10`) with `SmithCandidate(id: complexPrimaryStopId, title: stopName, source: sortedUniqueLines.joined(separator: ", "))` if multiple unconnected complexes remain. When `--line` is omitted for subway, query only feeds serving the resolved complex's lines (or all 8 feeds at max concurrency `4` for an uncached exact stop ID). Observed live on Metro-North (`mnr%2Fgtfs-mnr`): live trip updates currently omit `direction_id`, so rail `--direction inbound|outbound` filters emit a line-1 warning advising `--direction all` when no directed arrivals match.

#### 4. Google Routes API v2 Request & Response Mapping (Slice 2)

* **Endpoint:** `POST https://routes.googleapis.com/directions/v2:computeRoutes` (`0` redirects, `15 s` timeout, `2 MiB` max response).
* **Headers:**
  * `Content-Type: application/json`
  * `X-Goog-Api-Key: <env GOOGLE_ROUTES_API_KEY>`
  * `X-Goog-FieldMask: routes.duration,routes.distanceMeters,routes.legs.duration,routes.legs.distanceMeters,routes.legs.steps.travelMode,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,routes.legs.steps.navigationInstruction,routes.legs.steps.transitDetails,routes.legs.steps.localizedValues`
* **Response Mapping Table:**

| `TransitItinerary` / `TransitLeg` Field | Google Routes v2 JSON Path & Transform |
| --- | --- |
| `durationSeconds` | `routes[i].duration` (trim trailing `"s"`, parse `Int`) |
| `distanceMeters` | `routes[i].distanceMeters` |
| `departureTime` | First transit step's `transitDetails.stopDetails.departureTime` minus sum of preceding `WALK` step `staticDuration`s (or nil if no transit steps) |
| `arrivalTime` | Last transit step's `transitDetails.stopDetails.arrivalTime` plus sum of trailing `WALK` step `staticDuration`s |
| `legs[j].mode` | `steps[j].travelMode == "WALK"` -> `"walk"`; `"TRANSIT"` -> lowercased `transitDetails.transitLine.vehicle.type` (`SUBWAY` -> `"subway"`, `BUS` -> `"bus"`, `HEAVY_RAIL`/`COMMUTER_TRAIN` -> `"train"`, `LIGHT_RAIL`/`TRAM` -> `"light_rail"`, else `"rail"`) |
| `legs[j].instruction` | `steps[j].navigationInstruction.instructions` |
| `legs[j].line` | `transitDetails.transitLine.nameShort ?? transitDetails.transitLine.name` |
| `legs[j].headsign` | `transitDetails.headsign` |
| `legs[j].agency` | `transitDetails.transitLine.agencies[0].name` |
| `legs[j].departureStop` / `arrivalStop` | `transitDetails.stopDetails.departureStop.name` / `arrivalStop.name` |
| `legs[j].departureTime` / `arrivalTime` | `transitDetails.stopDetails.departureTime` / `arrivalTime` (RFC 3339) |
| `legs[j].stopCount` | `transitDetails.stopCount` |

* **Structured Error Mapping (never echoes raw body):** HTTP `401`/`403` -> `google_routes_auth_failed` (exit `4`); HTTP `429` -> `maps_throttled` (exit `5`, `retrySafe: true`); HTTP `400` -> `usage_error` (exit `2`, mapping only `error.status` enum such as `INVALID_ARGUMENT`); HTTP `5xx` -> `maps_unavailable` (exit `5`, `retrySafe: true`); empty `routes` -> `route_not_found` (exit `3`).

#### 5. `CobbleReminders` `MKGeocodingRequest` Migration Details (Slice 1)

* Pure internal predicate in `Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift`:
  `static func isStreetLevel(firstSegment: String?, shortAddress: String?, fullLine: String?, cityName: String?, regionName: String?) -> Bool`
  * Normalizes whitespace and treats empty strings as `nil`.
  * Returns `false` if `firstSegment == nil` or `fullLine == nil`.
  * Returns `false` if `cityName` is non-nil and matches `firstSegment` or `shortAddress` case-insensitively, or if `regionName` is non-nil and matches `firstSegment` case-insensitively.
  * Returns `true` only if `fullLine.lowercased().hasPrefix(firstSegment.lowercased() + ",")`.
* Extraction from `MKMapItem` (`items.first`):
  * `shortAddress = item.address?.shortAddress`
  * `firstSegment = shortAddress?.split(separator: ",").first.map { String($0) }`
  * `fullLine = item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true) ?? item.address?.fullAddress`
  * `cityName = item.addressRepresentations?.cityName`
  * `regionName = item.addressRepresentations?.regionName`
  * `formattedAddress = fullLine`
* `MKError` translation: `MKError.placemarkNotFound` -> `invalid_location` (exit `2`); `MKError.loadingThrottled`, `MKError.serverFailure`, or `URLError` -> `geocode_unavailable` (exit `5`, `retrySafe: true`); timeout -> `geocode_timeout` (exit `5`, `retrySafe: true`); other -> `geocode_failed` (exit `5`, `retrySafe: true`).

--------------------------------------------------------------------------------

### Slice 1: `CobbleMaps` (`MapKit` + Imagery), `AsyncTimeout` Extraction, `CobbleReminders` Migration, and Slice 1 Schemas

#### 1. `GLOSSARY.md` *(Modify)*

* **Type / Scope**: Domain glossary.
* **Proposed Changes**: Add `## Maps & Transit` section defining **Place**, **Place ID**, **Directions Result**, **Transit Itinerary**, and **Transit Feed** using `GLOSSARY.md`'s `_Avoid_:` entry format.

#### 2. `Sources/SmithCore/AsyncTimeout.swift` *(Create)* and `Sources/CobbleReminders/Writes/Public/AsyncTimeout.swift` *(Delete)*

* **Type / Scope**: Shared timeout utility in `SmithCore`.
* **Proposed Changes**: Move `AsyncTimeout` to `SmithCore` as `public enum AsyncTimeout` (keeping `remindctl` MIT notice), add the `async throws` closure + `onCancel` overload, and update `CobbleReminders` imports/call sites.

#### 3. `Package.swift` *(Modify)*

* **Type / Scope**: SwiftPM manifest.
* **Proposed Changes**: Add `.target(name: "CobbleMaps", dependencies: ["SmithCore"], linkerSettings: [.linkedFramework("MapKit"), .linkedFramework("CoreLocation"), .linkedFramework("AppKit"), .linkedFramework("ImageIO")], plugins: lint)`, `.library(name: "CobbleMaps", targets: ["CobbleMaps"])`, add `"CobbleMaps"` to `cobble` and `CobbleSchemaContractTests`, add `.linkedFramework("MapKit")` to `CobbleReminders`, and add `.testTarget(name: "CobbleMapsTests", dependencies: ["CobbleMaps", "SmithCore", "SmithTestSupport"], plugins: lint)` (noting `SmithTestSupport` carries `SmithIdentity` transitively only in test targets, never in `CobbleMaps`).

#### 4. `Sources/CobbleMaps/MapsModels.swift` *(Create)* and `Sources/CobbleMaps/MapsDomainDescriptor.swift` *(Create)*

* **Type / Scope**: DTOs, location parser, and domain registration.
* **Proposed Changes**: Implement Slice 1 DTOs, `MapLocationSpec.parse(_:flagName:)`, `MapLocationResolver`, and `CobbleMapsDomain.descriptor` (`id: "maps"`, `capabilityLevels: ["r"]`, `allowDirect: true`, `requiresScopedAccounts: false`, empty `inspectPermissions`, `authorizePermissions: nil`).

#### 5. `Sources/CobbleMaps/MapKitBackend.swift` *(Create)* and `Sources/CobbleMaps/MapKitErrorTranslator.swift` *(Create)*

* **Type / Scope**: Native `MapKit` adapter and pure error translator.
* **Proposed Changes**: Implement `MapKitBackend`, `LiveMapKitBackend` (`MKLocalSearch`, `MKMapItemRequest(mapItemIdentifier:)`, `MKGeocodingRequest`, `MKReverseGeocodingRequest`, `MKDirections` `.walking`/`.automobile`/`.cycling`/`.transit` ETA, `MKMapSnapshotter`, `MKLookAroundSceneRequest` + `MKLookAroundSnapshotter`, `15 s` `SmithCore.AsyncTimeout` with `.cancel()`, normalizing empty `MKAddressRepresentations` strings to `nil`), and pure `MapKitErrorTranslator.translate(_:context:)`.

#### 6. `Sources/CobbleMaps/MapsService.swift` *(Create)* and `Sources/CobbleMaps/MapsImagePublisher.swift` *(Create)*

* **Type / Scope**: Slice 1 domain facade and safe image publisher.
* **Proposed Changes**: Implement `MapsService` (`search`, `place`, `geocode`, `reverseGeocode`, `directions` refusing `.transit` with `transit_steps_unavailable`, `eta`, `snapshot`, `lookAround`) and `MapsImagePublisher` encoding `CGImage` to JPEG (`0.85`) / PNG via `ImageIO` and publishing via `SmithPathSafety` + `SmithPublishedFile`.

#### 7. `Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift` *(Modify)*

* **Type / Scope**: Reminders geocoding migration.
* **Proposed Changes**: Replace `CLGeocoder` with `MKGeocodingRequest` (`import MapKit`), implement `isStreetLevel(firstSegment:shortAddress:fullLine:cityName:regionName:)`, use `SmithCore.AsyncTimeout` (`10 s`), preserve `LocationInputGuard` and `SmithError` codes.

#### 8. `Sources/cobble/MapsCommand.swift` *(Create)* and `Sources/cobble/Cobble.swift` *(Modify)*

* **Type / Scope**: Slice 1 CLI commands and root registration.
* **Proposed Changes**: Implement `MapsCLI` with all 8 Slice 1 subcommands (`search`, `place`, `geocode`, `reverse`, `directions`, `eta`, `snapshot`, `look-around`) using `CommandRoute.local` and `SmithRenderer`; register `CobbleMapsDomain` and `MapsCLI.self` in `Cobble.swift`.

#### 9. `Sources/cobble/SchemaDescriptors+Maps.swift` *(Create)* and `Sources/cobble/SchemaDescriptors.swift` *(Modify)*

* **Type / Scope**: Slice 1 Draft 2020-12 JSON schemas.
* **Proposed Changes**: Add schemas for `maps.search`, `maps.place`, `maps.geocode`, `maps.reverse`, `maps.directions`, `maps.eta`, `maps.snapshot`, and `maps.look-around`; wire `mapsTargets` into `SchemaCatalog.allTargets`.

#### 10. `Tests/SmithIdentityTests/DomainIdentityMigrationAcceptanceTests.swift` *(Modify)* and `Tests/CobbleMLBoundaryTests/TargetGraphBoundaryTests.swift` *(Modify)*

* **Type / Scope**: Target isolation and zero-ML boundary tests.
* **Proposed Changes**: Add `"CobbleMaps"` to `isolatedTargets` and `"Sources/CobbleMaps"` to `isolatedDirs` in `DomainIdentityMigrationAcceptanceTests.swift`; add `"CobbleMaps"` to `zeroMLRoots` and assert `CobbleMaps`'s target dependencies equal `["SmithCore"]` in `TargetGraphBoundaryTests.swift`.

#### 11. `Tests/CobbleMapsTests/FakeMapKitBackend.swift` *(Create)*, `Tests/CobbleMapsTests/MapsSlice1Tests.swift` *(Create)*, `Tests/CobbleRemindersTests/RemindersPublicWritesUnitTests.swift` *(Modify)*, and `Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift` *(Modify)*

* **Type / Scope**: Slice 1 unit, contract, and Reminders migration tests.
* **Proposed Changes**:
  * `MapsSlice1Tests.swift`: test `MapLocationSpec.parse` (valid/invalid coords, `NaN`, `place:` empty/valid, queries); geocode-to-search fallback when `geocode` returns `[]`; `place` accepting bare ID and `place:<id>`; echoed resolved endpoints on `directions` and `eta`; `directions --mode transit` -> `transit_steps_unavailable` (exit `2`); mutually exclusive `--depart-at`/`--arrive-by` -> `usage_error`; `--radius` without `--near` and `--width`/`--height`/`--scale` bounds -> `usage_error`; pure `MapKitErrorTranslator` (`loadingThrottled` -> `maps_throttled`, `serverFailure` -> `maps_unavailable`, `placemarkNotFound` -> `place_not_found`, `directionsNotFound` -> `route_not_found`); `AsyncTimeout` invoking `.cancel()` on deadline; `snapshot` and `look-around` writing JPEG/PNG, refusing protected Apple paths (`protected_output_path`), symlinks, and existing targets without `--overwrite` (`destination_exists`), and `look_around_unavailable` creating no file; CLI subprocess test verifying `maps:r` succeeds and missing `maps` scope returns `scope_denied` without spawning Permission Host.
  * `RemindersPublicWritesUnitTests.swift`: test `LocationTriggerResolver.isStreetLevel` across all 15 street/city/borough/state/country/neighborhood/park/US-ZIP/UK-postcode cases plus nil/empty inputs, and assert zero `CLGeocoder` symbols remain in `LocationTriggerResolver.swift`.
  * `SchemaContractTests+Cases.swift`: add fixture validation for all 8 Slice 1 `maps.*` schemas.

--------------------------------------------------------------------------------

### Slice 2: ADR 0015, Shared Wire/Fence Helpers, Keyless NYC MTA (Subway/LIRR/MNR), Opt-In Google Routes v2, and Shipped Skill

#### 12. `docs/adr/0015-outbound-network-and-env-keys-for-maps.md` *(Create)*, `docs/adr/0001-domain-routes-and-module-layout.md` *(Modify)*, `docs/adr/0004-on-demand-permission-host-and-cli-contract.md` *(Modify)*, and `docs/adr/0006-install-and-skill-delivery.md` *(Modify)*

* **Type / Scope**: Architecture Decision Records and changelogs.
* **Proposed Changes**:
  * Create ADR 0015 documenting allowlisted HTTPS endpoints, zero HTTP redirects, caller-env `GOOGLE_ROUTES_API_KEY` (zero Keychain, billing enforced in Google Cloud Console), `maps:paid` Scope Token rung, and why linking `MapKit` and `URLSession` into `cobble` complies with ADR 0013 (which excludes ML and HTTP-server runtimes, not system frameworks or outbound client requests).
  * ADR 0001 changelog: add `CobbleMaps` sibling target (`MapKit`, `CoreLocation`, `AppKit`, `ImageIO`, `libcompression` via `import Compression`, zero external packages, zero `SmithIdentity`) and `CobbleReminders` `MKGeocodingRequest` migration.
  * ADR 0004 changelog: note `maps` as the first `.local` zero-TCC domain registering a custom two-rung capability ladder (`["r", "paid"]`) enforced via caller-side `CommandScope.authorizeCaller`.
  * ADR 0006 changelog: add `maps` (`skills/maps/SKILL.md`) to the Shipped Skills list.

#### 13. `Sources/SmithCore/SmithProtobufWire.swift` *(Create)*, `Sources/SmithCore/SmithContentFence.swift` *(Create)*, and `Sources/CobbleMail/MailLocalFiles.swift` *(Modify)*

* **Type / Scope**: Shared `SmithCore` wire reader and content fence (skipped/reused if already landed by a sibling spec).
* **Proposed Changes**: Add bounded `SmithProtobufWireReader` (`maxDepth = 8`) and `SmithContentFence.wrap(_:tag:)` escaping `&`, `<`, `>`; update `MailBody.fenced` to call `SmithContentFence.wrap(text, tag: "untrusted-email-body")`.

#### 14. `Sources/CobbleMaps/MapsTransitModels.swift` *(Create)*, `Sources/CobbleMaps/MapsDomainDescriptor.swift` *(Modify — created in Slice 1)*, `Sources/CobbleMaps/MapsEndpointAllowlist.swift` *(Create)*, and `Sources/CobbleMaps/LiveMapsHTTPTransport.swift` *(Create)*

* **Type / Scope**: Transit DTOs, `maps:paid` descriptor extension, and allowlisted HTTP transport.
* **Proposed Changes**: Extend `CobbleMapsDomain.descriptor` `capabilityLevels` from `["r"]` to `["r", "paid"]`; implement pure `MapsEndpointAllowlist.validate(_:)` and `LiveMapsHTTPTransport` (`URLSession` ephemeral config, `URLSessionTaskDelegate` returning `nil` on every redirect, streaming `URLSession.bytes(for:)` checking both `Content-Length` and received bytes against `maxBytes`).

#### 15. `Sources/CobbleMaps/MinimalZIPReader.swift` *(Create)*, `Sources/CobbleMaps/GTFSRTWireReader.swift` *(Create)*, `Sources/CobbleMaps/MTAFeedCatalog.swift` *(Create)*, `Sources/CobbleMaps/MTACacheStore.swift` *(Create)*, and `Sources/CobbleMaps/MTAService.swift` *(Create)*

* **Type / Scope**: Keyless NYC MTA GTFS-RT and static ZIP indexer (Subway, LIRR, Metro-North).
* **Proposed Changes**: Implement streaming `Compression` (`COMPRESSION_ZLIB`, `import Compression`) ZIP extractor, GTFS-RT decoder over `SmithProtobufWireReader` (including NYCT `1001` and Rail `1005` extensions), feed catalog, `0700`/`0600` atomic `MTACacheStore` (`30 s` feeds, `7 d` static index with station complexes via `transfers.txt` and streamed `stop_times.txt`), and `MTAService` (`arrivals` with exact-ID offline resilience and `ambiguous_stop` exit `10`, `alerts` with `SmithTextTruncation` `240`-char summary cap and `SmithContentFence`).

#### 16. `Sources/CobbleMaps/GoogleRoutesService.swift` *(Create)*

* **Type / Scope**: Opt-in Google Routes API v2 `TRANSIT` facade.
* **Proposed Changes**: Validate `GOOGLE_ROUTES_API_KEY` from injected `environment`, validate `--depart-at`/`--arrive-by` and `--modes`, resolve free-text `--origin`/`--destination` via `MapLocationResolver`, build Essentials-only `computeRoutes` request with verified `X-Goog-FieldMask`, map response per §4 table, and translate HTTP/Google status codes strictly to fixed `SmithError` messages.

#### 17. `Sources/cobble/MapsTransitCommands.swift` *(Create)*, `Sources/cobble/MapsCommand.swift` *(Modify — created in Slice 1)*, and `Sources/cobble/SchemaDescriptors+Maps.swift` *(Modify — created in Slice 1)*

* **Type / Scope**: Slice 2 CLI subcommands and Draft 2020-12 schemas.
* **Proposed Changes**: Add `mta arrivals`, `mta alerts`, and `transit` (`CommandRoute.local` with `route.scopeLevel = "paid"`) under `MapsCLI`; add Draft 2020-12 schemas for `maps.mta.arrivals`, `maps.mta.alerts`, and `maps.transit`.

#### 18. `skills/maps/SKILL.md` *(Create)*, `README.md` *(Modify)*, `AGENTS.md` *(Modify)*, and `CHANGELOG.md` *(Modify)*

* **Type / Scope**: Shipped Skill and documentation.
* **Proposed Changes**:
  * Author `skills/maps/SKILL.md` covering zero-key `MapKit` commands, explicit `--origin`/`--destination`, keyless NYC MTA Subway/LIRR/Metro-North arrivals and alerts (advising `--wrap-untrusted`), opt-in `GOOGLE_ROUTES_API_KEY=... cobble maps transit` (`maps:paid`, recommending Google Cloud Console quota caps and API restrictions), and third-party caching guidance.
  * Update `README.md` ("Where it stands" domain bullet list and Shipped Skills list), `AGENTS.md` (Shipped Skills list), and `CHANGELOG.md` (Unreleased / release entry).

#### 19. `Tests/CobbleMapsTests/MapsBinaryFixtures.swift` *(Create)*, `Tests/CobbleMapsTests/MapsSlice2TransitTests.swift` *(Create)*, `Tests/CobbleMapsTests/MapsShippedSkillAndDocsAcceptanceTests.swift` *(Create)*, and `Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift` *(Modify)*

* **Type / Scope**: Slice 2 unit, transport, security, subprocess, skill/docs, and schema tests.
* **Proposed Changes**:
  * `MapsBinaryFixtures.swift`: programmatic GTFS-RT protobuf builder (Subway `1001`, Rail `1005`, Alerts with translations and active periods, nesting >8) and programmatic ZIP builder (stored `0`, deflated `8`, bit-3 data descriptor, CRC mismatch, zip-slip `../`, zip-bomb exceeding streamed cap, RFC 4180 quotes, CRLF).
  * `MapsSlice2TransitTests.swift`: test `MapsEndpointAllowlist` and `LiveMapsHTTPTransport` through a `URLProtocol`-stubbed `URLSession` (redirect refusal, `Content-Length` cap, streamed byte cap without `Content-Length`, HTTP `401`/`403`/`429`/`500`); protobuf decoding + depth limit; ZIP extraction + CRC/zip-slip/zip-bomb refusal; Times Sq–42 St complex (`127`/`A27`) `--line A` narrow feed fetch; `86 St` `ambiguous_stop` exit `10` with sorted comma-joined `source`; exact stop ID offline resilience with line-1 `warnings`; LIRR and Metro-North direction/track parsing; `--wrap-untrusted` escaping `&`, `<`, `>`; Google Routes Essentials-only `X-Goog-FieldMask` (exact JSON key assertions), response leg/time mapping, `missing_api_key`, fixed-message error mapping verifying the API key value never appears in stdout/stderr/errors; real CLI subprocess test asserting `maps:r` exits `4` (`scope_denied`) on `transit` before any HTTP call; optional live smoke test gated on `COBBLE_RUN_LIVE_MAPS_TRANSIT_SMOKE=1`.
  * `MapsShippedSkillAndDocsAcceptanceTests.swift`: assert `skills/maps/SKILL.md`, `README.md`, `AGENTS.md`, and `GLOSSARY.md` mention `CobbleMaps`/`maps` and contain zero private tool names or personal data.
  * `SchemaContractTests+Cases.swift`: add fixture validation for `maps.mta.arrivals`, `maps.mta.alerts`, and `maps.transit`.

### Verification Plan

* **Build, Tests, and Lint:** `swift build`, `swift test`, and `swiftlint --strict` pass with zero errors and zero warnings.
* **Binary & Target Boundary Checks:** `BinaryFrameworkLinkageTests`, `TargetGraphBoundaryTests`, and `DomainIdentityMigrationAcceptanceTests` pass on the built `cobble` binary.
* **Live macOS 27 Smoke Verification (Non-Personal):**
  * `cobble maps search "Bryant Park" --limit 3`
  * `cobble maps geocode "350 5th Ave, New York, NY 10118"`
  * `cobble maps directions --origin "40.7484,-73.9857" --destination "40.7580,-73.9855" --mode cycle`
  * `cobble maps eta --origin "40.7484,-73.9857" --destination "40.7580,-73.9855" --mode transit`
  * `cobble maps snapshot --center "40.7484,-73.9857" --out /tmp/cobble-smoke-map.jpg --overwrite` and `cobble maps look-around --at "40.7484,-73.9857" --out /tmp/cobble-smoke-la.jpg --overwrite` (visually inspect both, then delete)
  * `cobble maps mta arrivals --stop "Times Sq-42 St" --line A --limit 3` and `cobble maps mta alerts --line A --wrap-untrusted --limit 2`
  * Verify `cobble maps` invocations spawn zero Permission Host processes and trigger zero TCC dialogs; run optional `COBBLE_RUN_LIVE_MAPS_TRANSIT_SMOKE=1` smoke check with `GOOGLE_ROUTES_API_KEY` if available.

## Numbered Acceptance Scenarios

1. **S-01 — Zero-TCC `.local` execution and Scope Token ladder:** `cobble maps search "Bryant Park"` runs in-process without starting the **Permission Host** or requesting Location Services. In Slice 1 (`["r"]`), `maps:r` authorizes all Slice 1 commands and unscoped tokens without `maps` exit `4` (`scope_denied`). In Slice 2 (`["r", "paid"]`), a `maps:r` **Scope Token** runs `mta arrivals` and `mta alerts` but exits `4` (`scope_denied`) on `cobble maps transit` before reading `GOOGLE_ROUTES_API_KEY` or opening a network connection; a `maps:paid` token authorizes `transit`.
2. **S-02 — Place search and reloadable Place ID round-trip:** `cobble maps search` returns `SmithPage` JSON with `coordinate`, `shortAddress`, `cityWithContext` (normalizing empty SDK strings to omitted `nil`), and reloadable `id` (`MKMapItem.Identifier.rawValue`). Passing `<id>` or `place:<id>` to `cobble maps place` (default `--view full`) or `place:<id>` to `--destination` reloads the **Place** via `MKMapItemRequest`.
3. **S-03 — Forward/reverse geocoding, `SmithCore.AsyncTimeout`, and `CobbleReminders` `CLGeocoder` removal:** `AsyncTimeout` lives publicly in `SmithCore` and cancels timed-out `MapKit` requests (`maps_timeout`, exit `5`, `retrySafe: true`). `cobble maps geocode` and `reverse` use `MKGeocodingRequest` and `MKReverseGeocodingRequest`. `Sources/CobbleReminders/Writes/Public/LocationTriggerResolver.swift` contains zero `CLGeocoder` references, passes all `CobbleRemindersTests`, and rejects city, borough, state, country, neighborhood, park, US ZIP, and UK postcode inputs via `isStreetLevel`.
4. **S-04 — Walking/driving/cycling directions, echoed endpoints, and zero-key transit ETA:** `cobble maps directions --origin ... --destination ... --mode walk|drive|cycle` returns structured steps and echoes resolved `origin` and `destination`; `--mode transit` exits `2` (`transit_steps_unavailable`). `cobble maps eta --mode transit` succeeds without an API key and echoes resolved endpoints; `MKError.loadingThrottled` maps to `maps_throttled` (exit `5`, `retrySafe: true`).
5. **S-05 — Headless static map and Look Around safe atomic export:** `cobble maps snapshot --center ... --out ...` and `cobble maps look-around --at ... --out ...` render JPEG/PNG headlessly and publish via `SmithPathSafety` + `SmithPublishedFile`, refusing protected Apple paths (`protected_output_path`, exit `4`), symlinks, and existing targets without `--overwrite` (`destination_exists`, exit `4`). Missing Look Around scenes exit `3` (`look_around_unavailable`) without creating a file.
6. **S-06 — Keyless NYC MTA Subway, LIRR, and Metro-North arrivals, station-complex resolution, and streaming ZIP safety:** `cobble maps mta arrivals --stop "Times Sq-42 St" --line A` resolves complex `{127, 725, 902, A27, R16}` from the cached static GTFS index (`transfers.txt` + streamed `stop_times.txt` via `Compression`), fetches only `nyct%2Fgtfs-ace`, caches feeds (`30 s`) and static JSON (`7 d`) under `0700`/`0600`, and rejects zip-bomb, zip-slip, and bad-CRC archives. Exact stop IDs still return live arrivals with a line-1 warning if static ZIP download fails. Ambiguous `--stop "86 St"` without `--line` exits `10` (`ambiguous_stop`) with sorted comma-joined served lines in `candidates`. LIRR and Metro-North parse RFC 4180 quotes, CRLF endings, rail directions, and extension `1005` tracks.
7. **S-07 — Keyless NYC MTA service alerts and shared untrusted-content fencing:** `cobble maps mta alerts --line A --wrap-untrusted` fetches `camsys%2Fsubway-alerts`, filters active periods per GTFS-RT rules, truncates `summary` descriptions to `240` characters, and wraps external `header` and `description` via `SmithContentFence.wrap(_:tag: "untrusted-transit-alert")` escaping `&`, `<`, and `>`.
8. **S-08 — Opt-in Google Routes API v2 Essentials SKU, allowlisted transport, and zero key leakage:** `cobble maps transit` exits `4` (`missing_api_key`) when `GOOGLE_ROUTES_API_KEY` is unset, resolves free-text endpoints via `MapLocationResolver`, sends only verified Essentials-SKU fields (`routes.legs.steps.localizedValues`, `routes.legs.steps.transitDetails`) to `https://routes.googleapis.com/directions/v2:computeRoutes` with `0` HTTP redirects and a `2 MiB` byte cap, maps structured error codes strictly to fixed messages, and guarantees the key value never appears in `stdout`, `stderr`, or any `SmithError` message.
9. **S-09 — Binary boundaries, shared helpers, Draft 2020-12 schemas, ADRs, and Shipped Skill:** `swift build`, `swift test`, and `swiftlint --strict` pass; `BinaryFrameworkLinkageTests` confirms zero `CoreML.framework` and zero `Metal.framework` in `cobble`; `TargetGraphBoundaryTests` and `DomainIdentityMigrationAcceptanceTests` confirm `CobbleMaps` depends solely on `SmithCore` (zero `SmithIdentity`, zero `PhoneNumberKit`, zero external SwiftPM packages); `cobble schema` validates Draft 2020-12 schemas for all 11 `cobble maps` subcommands; ADR 0015, changelogs on ADRs 0001/0004/0006, `skills/maps/SKILL.md`, `README.md`, `AGENTS.md`, `CHANGELOG.md`, and `MapsShippedSkillAndDocsAcceptanceTests` are in place.
