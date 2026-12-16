---
status: accepted
---

# Use native Apple Maps transit and simplify Contacts and Screen

The separate NYC MTA feeds and paid Google Routes stack duplicated transit data already available through Apple Maps. Contacts carried write-preview and field-mismatch scaffolding, and Screen required visible windows and carried flags that could not produce useful output. The earlier retirement of `CobbleMail` is historical context, recorded separately in [ADR 0011](0011-split-mail-between-sqlite-reads-and-mail-app-writes.md).

## Apple Maps transit

An internal Objective-C bridge, `CGeoServices`, uses Apple's server-backed `GeoServices` framework for `departures` and free, worldwide transit itineraries (`directions --mode transit`, the default mode) where Apple Maps has transit coverage. It passes the original native `MKMapItem` through resolution so that routing and station lookup preserve Apple Maps place identity and precision. `CobbleMaps` depends on `SmithCore` and `CGeoServices`.

The bridge validates required selectors and their type encodings at call time. A missing or changed signature fails closed with `capability_unavailable` for the affected transit verb. Public `MapKit` verbs remain usable. [ADR 0014](0014-split-notes-between-sqlite-reads-and-public-notes-writes.md) ruled out private Core Data writes because a change there could damage a user's Notes store. The GeoServices bridge reads server-backed transit data and has no path that writes user records.

This supersedes [ADR 0015](0015-outbound-network-and-env-keys-for-maps.md). Apple handles network requests through its system frameworks. `CobbleMaps` has no custom HTTP transport, ZIP reader, or API keys. The passive `cobble doctor` diagnostic at `maps.transitBridge` reports selector health for each transit verb without making network requests.

## Contacts

Contacts writes execute directly after validation and duplicate checks. Retiring `--dry-run` and list-field mismatch errors leaves one write path. Read the card with `get` before changing or deleting it. A successful delete returns `deleted: true` and a pre-delete `card` snapshot of readable fields. Some fields, including relations, social profiles, and groups, are read-only through the CLI. Notes require Apple's restricted entitlement.

`get --view summary` uses the compact `find` projection and skips extended fields. `ContactsService.invalidateAfterWrite()` owns warm-cache invalidation and runs once after each successful save. Built-in labels use canonical English names on reads and writes. Validation collects allow-listed key paths from the top-level and nested `CNError` values, exposing the affected fields without their contents.

## Screen

Capture, recording, and replay buffering resolve offscreen windows in the background without stealing focus. A single `ScreenBackend` carries opaque `ScreenTarget` values and enforces app exclusions through the access policy. Replay export checks exclusions again.

`ScreenCaptureGeometry` sets hardware output dimensions for crops and uncropped single windows. Uncropped child-inclusive screenshots use ScreenCaptureKit's native content bounds so child windows retain their full extent. `ScreenImageEncoder.capped()` still bounds the final image. The backend translates named `SCStreamError.Code` values. Permission preflight classifies missing consent, while a later capture timeout returns `capture_failed`.

Screen recordings and replay are video-only. The CLI drops `--audio` and `screen capture --view`, and window metadata and capture receipts drop `displayId`. Window listings still accept `--view`.

## Rollback

Revert this change as a unit to restore ADR 0015 and its Maps stack alongside the previous Contacts and Screen contracts. The earlier Mail retirement rolls back independently.
