---
status: superseded
---

# Allow `cobble maps` a fixed outbound HTTPS allowlist and a caller-environment API key

**Superseded by [ADR 0019](0019-native-maps-transit-and-domain-pruning.md).**

Until `CobbleMaps`, no `cobble` domain opened an outbound network connection of its own or needed a third-party API key. `cobble maps` needs both: live NYC MTA arrivals and service alerts come from keyless **Transit Feeds** and static GTFS archives, and door-to-door **Transit Itineraries** come from the paid Google Routes API v2, because Apple `MapKit` computes transit travel time but no transit steps on macOS. Every `cobble maps` command runs in the caller's own process (`CommandRoute.local`), needs no macOS privacy grant, and never reaches the **Permission Host**.

`CobbleMaps` therefore contacts only a compiled list of HTTPS endpoints, follows no redirects, and reads the Google key from the caller's environment variable `GOOGLE_ROUTES_API_KEY`. The paid command sits behind its own **Scope Token** rung, `maps:paid`, above the free `maps:r`.

## Decision

- **Compiled endpoint allowlist.** `MapsEndpointAllowlist` accepts exactly these URLs and nothing a caller supplies: the MTA GTFS Realtime feeds under `https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/` (eight Subway feeds, `lirr%2Fgtfs-lirr`, `mnr%2Fgtfs-mnr`, and four alert feeds), the static archives `https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip`, `gtfslirr.zip`, and `gtfsmnr.zip`, and `https://routes.googleapis.com/directions/v2:computeRoutes`. A URL with another scheme, host, port, path, query, fragment, or embedded credentials is refused before any connection.
- **Zero redirects and bounded responses.** `LiveMapsHTTPTransport` uses an ephemeral `URLSession` with no cookie, credential, or response cache, refuses every HTTP redirect, and stops reading at a byte ceiling checked against both `Content-Length` and the bytes received: 4 MiB for a Transit Feed, 16 MiB for a static archive, and 2 MiB for a Google Routes response.
- **Caller-environment key, no Keychain.** `cobble maps transit` reads `GOOGLE_ROUTES_API_KEY` from the calling process and fails with `missing_api_key` (exit `4`) when it is unset or empty. The key is sent only in the `X-Goog-Api-Key` header to the one Google endpoint, is never written to disk, and never appears in `stdout`, `stderr`, or an error: Google failures map to fixed messages by HTTP status, and the response body is not echoed.
- **`maps:paid` rung.** The `maps` domain registers the capability ladder `["r", "paid"]`. `maps:r` covers the Apple `MapKit` commands and the keyless MTA commands; `maps:paid` is required for `cobble maps transit` and is checked before the key is read or a connection is opened.
- **Billing limits live with Google.** Cobblesmith keeps no local quota counter. The request asks only for Essentials-SKU fields through a fixed `X-Goog-FieldMask`, and spending limits belong in Google Cloud Console as an API restriction on the key plus daily and monthly quota caps.
- **Untrusted and bounded upstream data.** Static archives are read by a streaming ZIP reader that refuses ZIP64, encrypted entries, unsafe paths, and bad CRC-32 values and caps decompressed bytes as they are produced. Realtime protobuf is read by `SmithProtobufWireReader` with a nesting limit of eight. Alert text is external content, and `cobble maps mta alerts --wrap-untrusted` fences it with `SmithContentFence`.

## Considered Options

- **Run in the caller's process with a compiled allowlist and an environment key (chosen):** The Permission Host launches with only `HOME` and `COBBLE_BUILD_COMMIT` and its wire request carries no caller environment, so an environment key works only on a `.local` route. The route needs no privacy grant, and `CommandScope.authorizeCaller` still enforces `maps:r` and `maps:paid` before the command runs.
- **Route `cobble maps` through the Permission Host with the key in the macOS Keychain:** Rejected because a Keychain read can raise a modal access prompt during an unattended agent run, and it adds a socket hop to a domain that holds no Apple app access.
- **Keep a local monthly quota file for Google Routes:** Rejected because a per-Mac counter cannot bound spending on a key shared across machines, is defeated by deleting the file, and disagrees with Google's billing window. Google Cloud Console quotas enforce the limit at the source.
- **Link `apple/swift-protobuf` and a ZIP package:** Rejected because a small frozen set of GTFS Realtime field numbers and five CSV files do not justify two external packages. `CobbleMaps` keeps `dependencies: ["SmithCore"]` and uses `libcompression` through `import Compression`.

## Consequences

- **Consistent with [ADR 0013](0013-opt-in-ml-runtime-outside-permission-host.md).** That record keeps ML runtimes and HTTP server code out of `cobble` and the Permission Host. `MapKit` and `URLSession` are Apple system frameworks, and `CobbleMaps` makes outbound client requests only: `cobble` still opens no listening port and links no `CoreML.framework`, `Metal.framework`, `FluidAudio`, `Hummingbird`, or `SwiftNIO`.
- **A new endpoint is a code change.** Adding or renaming an upstream URL means editing `MTAFeedCatalog` or `MapsEndpointAllowlist` and this record. No flag, config key, or environment variable widens the list.
- **Local cache.** MTA responses are cached under `$HOME/Library/Caches/Cobblesmith/maps/mta/` (`feeds/` for 30 seconds, `static/` for 7 days) in `0700` directories and `0600` files written by temporary file and rename, and a symlink in those directories is never followed. Apple and Google responses are not cached.
- **Degraded lookups.** When a static archive cannot be downloaded, a stale cached index is used with a warning, an exact stop ID still returns arrivals without stop names, and a station-name lookup fails with `mta_static_cache_unavailable`.
- **The key is as safe as the calling environment.** Anything that can read the caller's environment can read the key, so the Shipped Skill recommends a key restricted to the Routes API with quota caps.

## Changelog

- 2026-12-07: Accepted with `cobble maps mta arrivals`, `cobble maps mta alerts`, and `cobble maps transit`.
- 2026-12-09. Retired MTA feeds, Google Routes, and `GOOGLE_ROUTES_API_KEY` when `cobble maps` adopted keyless Apple Maps departures and transit itineraries through `CGeoServices`.
