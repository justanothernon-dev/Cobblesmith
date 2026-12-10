# Photos Domain Pruning and Scope Consolidation (`CobblePhotos`)

- **Author:** justanothernon-dev
- **Status:** Proposed (Review Resolved)
- **Date:** 2026-12-09

---

## Overview

`CobblePhotos` and the Photos CLI (`7,135` domain lines across `44` files plus `1,056` CLI lines across `9` files = `8,191` production lines at checkout `a4853c9efae2`, alongside `287` schema lines in `SchemaDescriptors+Photos.swift` and `7,010` test lines across `43` files in `Tests/CobblePhotosTests`) pair a read-only `Photos.sqlite` catalog reader under Full Disk Access with a **System Photo Library** `PhotoKit` export and write engine inside the signed `Cobblesmith.app` **Permission Host**. Live macOS 27.2 SDK and macOS 27.2.1 runtime checks confirm both engines must stay: public `PhotoKit` still cannot open backup `--library` bundles and lacks titles, saved reverse-geocoded places, **Persons** and **Face Clusters**, Apple search-index labels (`psi.sqlite` / `leo.sqlite`), and iCloud Shared **Album** participants and comments. This redesign prunes `CobblePhotos` down to its core mission — inspecting a **Photo Library** and running safe exports, imports, metadata edits, user **Album** curation, and SigLIP 2 scoring — cutting `~1,778` net production lines (`~21.7%`, `6` production files, `1` target dependency edge) and `~1,044` net test lines (`5` test files) in one cohesive pull request while leaving `Sources/SmithSQLite/`, `SearchHostSources*`, and `PhotosScoreStreamChild` untouched for their dedicated passes.

### Reconciled Line and File Cut Table

All production and test deltas are computed from checkout `a4853c9efae2` and sum to the totals below:

| # | Change | Prod Delta | Test Delta | Files Delta | Notes |
| --- | --- | ---: | ---: | ---: | --- |
| 1 | Cut `people --export-crops` (plus 5 crop-only flags, `PhotoExportedFaceCrop`, and `People.requiresLocalValidation`) | `−415` | `−495` | `−1` prod, `−2` test | Deletes `Export/PhotosFaceCropExporter.swift` (`215`), `PhotosFaceCropExportAcceptanceTests.swift` (`376`), `PhotosFaceCropUnitTests.swift` (`119`) |
| 2 | Cut `cobble photos duplicates` (plus `totalReclaimableBytes` on shared outcome/page types) | `−303` | `−426` | `−2` prod, `−2` test | Deletes `PhotosDuplicatesService.swift` (`251`), `Sources/cobble/PhotosDuplicatesCommand.swift` (`42`), `PhotosDuplicatesAcceptanceTests.swift` (`256`), `PhotosDuplicatesUnitTests.swift` (`170`) |
| 3 | Shrink `libraries` discovery (drop `mdfind`, `--search-root`, `spotlightLibraryPaths`, `subprocessRunner`, and `SmithSubprocess` target edge) | `−55` | `−58` | `0` prod, `−1` test | Deletes `PhotosSpotlightDiscoveryTests.swift` (`58`); keeps `libraries` and its fail-closed bookmark cross-check |
| 4 | Remove `--dry-run` and `PhotoImportStatus.previewed` across Photos writes | `−95` | `−60` | `0` | Keeps shared `CommandRoute.write(to:dryRun:)` signature (Photos passes `false`) |
| 5 | Delete unused `init(from:)` decoders on 12 output models and fold `PhotosAssetDetailModels+Coding.swift` | `−200` | `−10` | `−1` prod | Deletes `Models/PhotosAssetDetailModels+Coding.swift` (`271`, folds `~75` `Encodable` lines into `PhotosAssetDetailModels.swift`); eliminates the `rating` round-trip drop bug |
| 6 | Remove unused `public` memberwise initializers on output-only types | `−210` | `+10` | `0` | Retains `PhotoAlbumInfo.init` (computes `path`); moves plain-import tests to `@testable import CobblePhotos` |
| 7 | Delete dead/unused fields and CLI rejections (`localPath`, `commentCount`, `likeCount`, `isLocallyAvailable`, `memberAssetIds`, `isCloudShared`, `uti`, import `creationDate`/`location`, `downloadedFromCloud` + `PhotoKitFlag` + both `progressHandler`s, custom `--title` rejection plumbing) | `−130` | `−20` | `0` | `streamResource` returns `Void`; `ArgumentParser` already rejects unknown `--title` |
| 8 | Unify asset detail assembly and shared search-index warning constant | `−75` | `0` | `0` | Eliminates the double 33-argument `PhotoAssetDetail` copy (`PhotosSearchEnrichment.swift` / `PhotosService+Queries.swift`) |
| 9 | Collapse `PhotosEditRequest`, `PhotoEditPlan`, and `PhotoEngineAssetMutation` into per-asset `PhotoEditPatch` + narrow edit readback | `−55` | `+15` | `0` | Retains `PhotosBatchEditItem` (`Codable` wire type) and `PhotoEditableSnapshot` (receipt shape) |
| 10 | Delete `Writes/PhotoKitWriteDriver.swift` (`28`) and 7 `LivePhotosLibraryEngine` forwarders | `−50` | `0` | `−1` prod | Re-attaches the 3 writer extensions directly onto `LivePhotosLibraryEngine` |
| 11 | Delete `PhotoKitExportDriver` forwarding wrappers and 3-arg `renderPreviewJPEG` overload | `−45` | `−5` | `0` | Keeps `PhotoKitRequestGate`, `classify`, `downloadHint`, and `timedOut` |
| 12 | Fold `Sources/cobble/PhotosBatchEditInput.swift` (`50`) into `PhotosBatchInput.swift`, merge `album add`/`remove` CLI helper, delete duplicate private export-reply struct in `PhotosScoreCommand`, and delegate auth mapping to `CobblePhotosDomain` | `−75` | `0` | `−1` prod | `PhotosScoreCommand` decodes canonical `PhotoExportReceipt` directly |
| 13 | Delete the SQLite-vs-PhotoKit UUID/count sampling bridge (keep `systemLibrary` path check and `unavailabilityReason`) | `−85` | `−40` | `0` | Removes `sampledAssetIDs`, `verifySQLite`, and per-batch PhotoKit/SQLite sampling across `export`, `edit`, `album`, `import`, `score`, and `classify` |
| 14 | Migrate macOS 27 deprecated `PHAssetResource.originalFilename` → `.filename` + `.contentType`, map `ZDATASTORESUBTYPE = 2` → `"edited"`, and add updated contract/guardrail tests | `+15` | `+45` | `0` | One line in `PhotosResourceInventory.swift`; explicit fallback when `filename` is `nil` |
| **Total** | **All changes** | **`−1,778` net** | **`−1,044` net** *(979 from 5 deleted files)* | **`−6` prod, `−5` test** | **~21.7% cut of `8,191` prod lines; zero edits to `Sources/SmithSQLite/`, `SearchHostSources*`, or `PhotosScoreStreamChild`** |

## The Problem

A two-round architecture audit, a seven-lens brainstorm, and live macOS 27.2.1 testing exposed four problems in `CobblePhotos`:

1. **Out-of-scope features bolted onto an inspection tool:**
   - `people --export-crops` (`~415` prod + `495` test lines) turns the passive SQLite `people` read command into a PhotoKit-requiring, **System Photo Library**-only image-cropping and 9×8 `dHash` deduplication tool with five extra flags, unbounded sequential rendering, and silent per-asset error swallowing — even though `people --samples`, `get` (normalized `faceBox`), and `export --variant preview` already give agents every required input, and naming faces still happens in Apple Photos.
   - `cobble photos duplicates` (`~303` prod + `426` test lines) performs an unpaginated full-library scan, leaks `totalReclaimableBytes` onto shared page types, and labels unhashed size+dimension buckets `"exact"` — even though `cobble` cannot delete or merge **Media Assets** and Apple Photos already provides **Utilities → Duplicates** with native Merge.
   - `libraries` Spotlight `/usr/bin/mdfind` fallback and recursive `--search-root` directory walking pull `SmithSubprocess` into `CobblePhotos` for discovery that `mdfind "kMDItemFSName == '*.photoslibrary'"` or `find` in a shell already covers.
2. **Model boilerplate, dead fields, and parallel `--dry-run` plumbing:**
   - Four model files total `1,457` lines (`20%` of the domain), carrying `~200` lines of test-only `init(from:)` decoders (one of which drops `rating` on round-trip), `~210` lines of unused `public` memberwise initializers, dead or unread fields (`localPath`, `commentCount`, `likeCount`, `isLocallyAvailable`, `memberAssetIds`, `isCloudShared`, `uti`, import `creationDate`/`location`, and unread `downloadedFromCloud`), custom `--title` rejection plumbing duplicating `ArgumentParser`, and three redundant internal edit types (`PhotosEditRequest`, `PhotoEditPlan`, `PhotoEngineAssetMutation`).
   - `--dry-run` adds preview flags, `dryRun` receipt booleans, and `PhotoImportStatus.previewed` across five write commands and three receipt schemas despite Charter Rule 9 (which retires `--dry-run` across Cobblesmith domains).
   - Pass-through layers (`PhotoKitWriteDriver.swift` + 7 `LivePhotosLibraryEngine` forwarders, `PhotoKitExportDriver` forwarders, duplicate 3-arg `renderPreviewJPEG` overload, `PhotosBatchEditInput.swift`, duplicate `album add`/`remove` CLI plumbing, duplicate private `PhotoExportReceipt` structs in `PhotosScoreCommand`, and duplicate PhotoKit auth switches) add maintenance drag without capability.
3. **Unnecessary per-invocation identity-bridge sampling:**
   - Before every `export`, `edit`, `album`, `import`, `score`, and `classify` batch of 32, `PhotosService.requirePhotoKitSystemLibrary` runs `PhotosLibraryIdentityBridge.sampledAssetIDs`, fetches all visible personal assets from `PhotoKit` sorted by creation date, and runs `SELECT COUNT(*)` plus UUID verification in `Photos.sqlite`. Three of the four PhotoKit operations (`export`, `edit`, `album`) never even read `Photos.sqlite`, while `PhotosLibraryDiscovery.systemLibrary` already validates the **System Photo Library** bundle path via `photolibraryd` preferences and the fail-closed `IPXDefaultLibraryURLBookmark` cross-check.
4. **Small macOS 27 API and readback gaps:**
   - `PHAssetResource.originalFilename` is deprecated at macOS 27 (the package floor in [ADR 0009](../adr/0009-macos-27-deployment-floor.md)); `LivePhotosLibraryEngine` and `PhotoKitResourceExporter` still read it instead of `PHAssetResource.filename`, and still inspect `uniformTypeIdentifier` instead of `PHAssetResource.contentType` (available from macOS 26.0).
   - Live macOS 27.2.1 testing showed `PHAssetResourceManager.requestData` invokes `progressHandler` for local files even when `isNetworkAccessAllowed == false`, making the unread `downloadedFromCloud` field report `true` on local exports (and still reporting `true` on local files whenever `--download` is set).
   - `PhotoKitMutationWriter.verified` compares every field of `PhotoEditableSnapshot` rather than only the fields requested in the edit (so a concurrent change to an untouched field can trigger a false **Uncertain Write** — a write whose persisted state could not be proven after reaching Apple Photos; see [GLOSSARY.md](../../GLOSSARY.md)).
   - `PhotosResourceInventory.role(_:)` maps `ZDATASTORESUBTYPE = 2` (edited full-size renders such as `FullSizeRender.jpeg`) to `"unknown"`.

## Goals

- **Retain the two-engine inspection and curation core:** Keep WAL-aware read-only `Photos.sqlite` reads under Full Disk Access (`libraries`, `query`, `get`, `albums` including Shared **Album** `owner`, `participants` with `name`/`email`/`phone`/`role`/`isCurrentUser` for **Contact Resolution**, and comments, plus passive `people` with `--samples`) alongside verified **System Photo Library** `PhotoKit` exports, imports, metadata edits, user **Album** curation, and warm SigLIP 2 scoring.
- **Cut out-of-scope features and dead code in one cohesive PR (with one commit per fix/cut family):** Execute the `~1,778` net production line cut and `~1,044` net test line cut across `6` deleted production files and `5` deleted test files, honoring Charter Rule 1 (prune-biased, feature-retaining unless explicitly decided out of scope — `people --export-crops` and `duplicates` are explicitly decided out of scope in [architecture-pruning-charter.md](./architecture-pruning-charter.md)), Charter Rule 2 (internal Swift modules serve `cobble` and tests; contract/ADR overrides permitted when updated in the same PR), Charter Rule 8 (no speculative abstractions), Charter Rule 9 (remove `--dry-run`), and Charter Rule 11 (no **Scope Token** coupling).
- **Drop the SQLite-vs-PhotoKit sampling bridge and unread `downloadedFromCloud`:** Replace per-batch SQLite/PhotoKit UUID+count sampling with `PhotosLibraryDiscovery.systemLibrary` canonical path verification plus `PHPhotoLibrary.shared().unavailabilityReason`, and remove `downloadedFromCloud`, `PhotoKitFlag`, and both `progressHandler` closures.
- **Apply the three remaining concrete fixes:** Migrate `PHAssetResource.originalFilename` → `.filename` (with deterministic fallback) and `.contentType`, narrow edit readback verification to requested fields inside one per-asset `PhotoEditPatch`, and map `ZDATASTORESUBTYPE = 2` to `"edited"` in `PhotosResourceInventory.swift`.
- **Landing order and documentation sync:** Photos may land before the core-first `Calendar/Phone/Core` PR (which later deletes `CobbleSchemas` and **Scope Tokens**). Therefore this PR deletes only removed Photos entries in `SchemaDescriptors+Photos.swift` and `CobbleSchemaContractTests` without refactoring `CobbleSchemas`, and updates [ADR 0007](../adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md) body and changelog, [GLOSSARY.md](../../GLOSSARY.md), [skills/photos/SKILL.md](../../skills/photos/SKILL.md), [skills/search/SKILL.md](../../skills/search/SKILL.md), `README.md`, and `docs/designs/cli-contract.md` in the same PR.

## Non-Goals

- **No second native `PhotoKit` read path:** Charter Rule 3 keeps one read path per Full-Disk-Access SQLite domain; warm SQLite reads already measure `92–664 ms` on a `~24,000`-asset library.
- **No compensating flags or fields for pruned features (Charter Rule 8):** No `import --plan`, no `duplicateGroupId` on `query`, no **Photo Library** path in `cobble doctor`, no `normalizedCropRect` crop path, no `fetchAlbum(localIdentifier:)`, no piped non-system `libraryPath` warning, and no `delete` command for **Media Assets**.
- **No `Semantic Index`, `SearchHostSources*`, or `cobble-ml` / `PhotosScoreStreamChild` changes in this PR:** `adjustmentTimestamp` exposure, media fingerprint changes, `skippableStagingCodes`, degraded-preview policy, `planSlice` text pruning, `PHPhotoLibrary.currentChangeToken`, and `PhotosScoreStreamChild` exit-status/timeout hardening belong to the Charter's End-of-Charter **Semantic Index** and `cobble-ml` passes.
- **No `Sources/SmithSQLite/` or `PhotosImportDeduplicator` / `PhotosInputPairGrouper` churn:** Keep `Sources/SmithSQLite/` untouched, and leave import pairing/deduplication rules untouched (only removing `--dry-run` and dead `PhotoCreationUnitInput.creationDate`/`location`).
- **No changes to shared cross-domain `--dry-run` routing or wording:** Keep `CommandRoute.write(to:dryRun:)` signature unchanged (Photos passes `false`), and leave shared `--dry-run` / `"previewed"` wording in `CODING_STANDARDS.md` and `GLOSSARY.md`'s **Write Receipt** entry until remaining domains finish removing `--dry-run`.

## Critical User Journeys (CUJs)

### CUJ 1: Passive Inspection of Any Photo Library (Including Shared Albums and Face Clusters)
- **Given:** Full Disk Access is granted (Photos Read/Write consent is not required for reads).
- **When:** An agent runs `cobble photos libraries`, `query` (including `--view full`, `--include-search-labels`, `--sort size`, `--person`, `--album`), `get <id>`, `albums` (summary or `--view full`), or `people --unnamed-only --samples 3` against the **System Photo Library** or an explicit `--library <path>` backup.
- **Then:** Commands run strictly read-only via `Photos.sqlite`. `albums --view summary` keeps Shared **Album** `owner`, while `--view full` includes `folderPath` and `participants` (with `name`, `email`, `phone`, `role`, and `isCurrentUser` for **Contact Resolution**). `get <id>` maps edited renders (`ZDATASTORESUBTYPE = 2`) to `"edited"` and returns display-oriented normalized `faceBox` coordinates that align with `export --variant preview` images. `people` runs exclusively on SQLite with zero `PhotoKit` flags.

### CUJ 2: Local-Only and Edited Media Export Without Stale Cloud Flags
- **Given:** `Cobblesmith.app` holds Photos Read/Write consent and the **System Photo Library** is available (`unavailabilityReason == nil`).
- **When:** An agent runs `cobble photos export <ids...> --out <dir> --variant current|original|preview [--max-size <px>] [--download]`.
- **Then:** Export succeeds without running an SQLite-vs-PhotoKit UUID/count bridge, uses `PHAssetResource.filename` (with deterministic fallback) and `.contentType`, emits `PhotoExportReceipt` (`id`, `variant`, optional `degraded` on `preview`, and verified `files` with `role`, `path`, `byteCount`, `sha256` — no `downloadedFromCloud` field), exports the latest rendered edit for `--variant current`, and preserves the complete untouched set for `--variant original`.

### CUJ 3: Direct Imports, Metadata Edits, and Album Curation Without `--dry-run`
- **Given:** `Cobblesmith.app` holds Photos Read/Write consent (plus Full Disk Access for `import`'s SQLite duplicate pre-check) and the user asks to write.
- **When:** An agent follows the **Shipped Skill** workflow — creating an `"Import Review"` **Album** and running a 1–2 file trial import first, or saving `get` output before running `cobble photos edit --jsonl` — and runs `import`, `edit`, or `album create|add|remove` directly without `--dry-run`.
- **Then:** `import` runs PhotoKit's existing `supportsAssetResourceTypes` preflight on every commit and skips duplicates automatically; `edit` validates all targets and editability upfront, commits in one PhotoKit transaction, verifies only requested fields on readback (tolerating concurrent changes to untouched fields), and returns `before`/`after` **Write Receipts** (throwing `uncertain_write` if requested-field readback fails); and `album create|add|remove` commits and verifies membership cleanly.

### CUJ 4: Warm SigLIP 2 Label Scoring Without Duplicate Receipt Types
- **Given:** `cobble-ml` and a cached SigLIP 2 model are installed.
- **When:** An agent runs `cobble photos score` across multiple batches of 32 **Media Assets**.
- **Then:** `photos score` exports each batch without re-running an SQLite-vs-PhotoKit sampling bridge, decodes canonical `PhotoExportReceipt` values directly (no duplicate private export-reply structs), and streams batches through the retained warm `PhotosScoreStreamChild`.

## Technical Plan (Architecture)

### 1. High-Level Data Flow

`CobblePhotos` keeps its two-engine split while shedding out-of-scope sub-applications, `--dry-run` branches, pass-through layers, and the per-batch SQLite-vs-PhotoKit sampling bridge:

```text
                        cobble photos <subcommand>
                                      │
                       Permission Host (Cobblesmith.app)
         ┌────────────────────────────┼────────────────────────────┐
         │                            │                            │
  Passive SQLite Reads        System-Library Exports       Write Commands
 (Full Disk Access only;     (Photos RW + system path     (Photos RW + system
  --library backup OK)        + unavailabilityReason)      path + Write Lane)
         │                            │                            │
         ▼                            ▼                            ▼
  PhotosSQLiteStore            LivePhotosLibraryEngine    LivePhotosLibraryEngine
• libraries (system +         • PhotoKitResourceExporter  (3 writer extensions
  bookmark cross-check +        (filename + contentType,   attached directly;
  ~/Pictures + --library;       returns Void; no           no PhotoKitWriteDriver)
  no mdfind/SmithSubprocess)    downloadedFromCloud)      • import (existing pairing
• query (no duplicates)       • PhotoKitPreviewExporter    & SQLite dedup, no
• get (edited role=2,           (no downloadedFromCloud)   --dry-run)
  Shared Album comments)      • PhotosExportCoordinator   • edit (1 per-asset
• albums (keeps owner +                                    PhotoEditPatch; verify
  participants w/ email/phone)                             requested fields only;
• people (SQLite-only;                                     before/after receipt)
  no --export-crops)                                      • album create/add/remove
```

### 2. Assumption Audit of Retained Layers (Live-Verified on macOS 27.2.1)

The six core retained layers (alongside internal helpers `PhotosExportCoordinator`, `PhotosErrorTranslator`, `PhotosScoreBatchRunner`, `PhotosBatchIDParser`, and `PhotosExportCommand`) passed an empirical audit against the macOS 27.2 SDK and macOS 27.2.1 runtime (`PLModelVersion = 270200900`):

| Retained Layer | Why It Must Stay | Live macOS 27.2.1 Evidence |
| --- | --- | --- |
| **Read-only `Photos.sqlite` catalog** (`PhotosSQLiteStore`, `PhotosSchemaResolver`, `PhotosModelConstants`, `PhotoQueryFilter`, `CompactUTITable`) | Public `PhotoKit` cannot open `--library` backups (including older macOS 26 bundles supported by `PhotosSchemaResolver`) and lacks titles, saved places, **Persons**/**Face Clusters**, search labels, and Shared **Album** comments. | Measured on a `~24,000`-asset library: `query` `530 ms`, `query --text` `465 ms`, `query --include-search-labels` `664 ms`, `albums` `129 ms`, `people --unnamed-only --samples 3 --limit 10` `92 ms`. |
| **System Photo Library `PhotoKit` engine** (`LivePhotosLibraryEngine`, `PhotoKitAssetLookup`, `PhotoKitPreviewExporter`, `PhotoKitResourceExporter`, `PhotoKitImportWriter`, `PhotoKitMutationWriter`, `PhotoKitAlbumWriter`) | Only `PhotoKit` safely renders previews/edits/originals and mutates imports, metadata, and user **Albums** without corrupting `photolibraryd`. `PhotoKitAssetLookup` keeps bare-UUID resolution for SQLite-emitted IDs. | Verified through signed `Cobblesmith.app`: `--variant current` (cropped render) vs. `original` (uncropped), upfront import rejection + SHA-256 dedup, `edit` caption clear / case-sensitive keywords / exact-second dates / rating `4`, and `album create`/`add`. |
| **Private SQLite decoders** (`PhotosPeopleAndFacesDecoder`, `PhotosReversePlaceUnarchiver`, `PhotosSearchIndexReader`, `PhotosSharedAlbumReader`, `PhotosResourceInventory`, `PhotosGeoFilter`) | No public macOS 27.2 API exposes **Persons**/**Face Clusters**, saved places, `psi`/`leo` labels, or Shared **Album** `owner`/participants/comments (including `email`/`phone` for **Contact Resolution**). | Verified live: active Shared **Albums**, participants, and comments present; on two tested images (one rotated EXIF-6 group photo and one 3-face portrait), normalized `faceBox` aligned with `export --variant preview`; `ZDATASTORESUBTYPE = 2` observed on edited `FullSizeRender.jpeg`. |
| **`PhotosLibraryDiscovery.systemLibrary` bookmark cross-check** | macOS 27.2 has no public API returning the **System Photo Library** bundle URL. When `SystemLibraryPath` is absent, comparing `IPXDefaultLibraryURLBookmark` against `~/Pictures/Photos Library.photoslibrary` fails closed before writes. | Verified live `libraries` reports `sources: ["bookmark", "pictures", "system"]`. |
| **Warm SigLIP 2 child (`PhotosScoreStreamChild.swift`, `168` lines)** | Avoids reloading SigLIP 2 CoreML weights on every 32-asset batch during `cobble photos score`. | Single benchmark run on 40 previews: cold launches took `1.04 s` (32 images) + `0.90 s` (8 images) = `1.94 s` (`~0.85 s` reload per launch); 1 warm process finished both batches in `1.10 s` (`0.06 s` for batch 2). |
| **`PhotosLocalOriginals` & `PhotosImportDeduplicator`** | Hashing local originals for `import` dedup without triggering iCloud downloads, plus offline SQLite metadata dedup for offloaded originals. | Live re-import skipped cleanly with `matchKind: "sha256"`; rotated `640×360` + `90°` `.mov` stored display-rotated `360×640` in `ZORIGINALWIDTH`/`ZORIGINALHEIGHT` (matching `Candidate.matches`). |

### 3. Component-Level Design Summary

Exact per-file edits live in the Detailed Implementation Plan below; this section states the architectural boundaries:

- **Feature cuts & discovery shrink:** Remove `people --export-crops`, `duplicates`, and `libraries` `mdfind`/`--search-root` (dropping the `SmithSubprocess` target dependency edge on `CobblePhotos` while keeping `SmithSubprocess` in the workspace for other domains). Keep `cobble photos libraries` reporting **System Photo Library** (with bookmark cross-check), `~/Pictures`, and explicit `--library <path>`.
- **Write & export pipeline consolidation:** Remove `--dry-run` and `PhotoImportStatus.previewed` across Photos writes (passing `dryRun: false` to shared `CommandRoute.write`). Attach the three writer files directly as `extension LivePhotosLibraryEngine`, deleting `PhotoKitWriteDriver.swift` and the seven forwarders. Delete `PhotoKitExportDriver`'s pass-through methods and the 3-argument `renderPreviewJPEG` overload (keeping `PhotoKitRequestGate`, `classify`, `downloadHint`, and `timedOut`; `PhotoKitRequestGate` is retained over `SmithCore.AsyncTimeout` because it safely bridges synchronous C-callback cancellation once-only). Remove `downloadedFromCloud`, `PhotoKitFlag`, and both `progressHandler` closures so `streamResource` returns `Void` (rejected keeping a two-pass 3164 retry path because nothing in `cobble`, `SKILL.md`, or `README.md` reads `downloadedFromCloud`).
- **System Photo Library check without SQLite sampling:** Replace `PhotosLibraryIdentityBridge.sampledAssetIDs` / `verifySQLite` / `verifySystemLibraryBridge` with `PhotosLibraryDiscovery.systemLibrary` canonical path resolution plus `LivePhotosLibraryEngine.verifySystemLibraryAvailable()` (`PHPhotoLibrary.shared().unavailabilityReason == nil`). Retain `canonical(_:)`, `preferredAssetIDs(_:)`, and `assetUUID(_:)`.
- **Single per-asset `PhotoEditPatch` & narrow readback:** Collapse `PhotosEditRequest`, `PhotoEditPlan`, and `PhotoEngineAssetMutation` into one per-asset `PhotoEditPatch` carrying parsed field operations. Keep `PhotosBatchEditItem` (`Codable` JSONL and `--batch-json` wire type) and `PhotoEditableSnapshot` (`before`/`after` receipt shape). Pass `ids` and `libraryPath` on `PhotosService` methods. Keep PhotoKit mutation code in `Writes/PhotoKitMutationWriter.swift` so `PhotosLibraryEngine.swift` stays Foundation + `SmithCore` only. Narrow `PhotoEditPatch.verified(actual:against:)` to compare only fields requested in the patch (rejected full-snapshot comparison because concurrent unrelated edits cause false **Uncertain Writes**).
- **Encode-only output models & dead-code sweep:** Make the 12 output-only models `Encodable` (deleting `~200` lines of unused `init(from:)` decoders and eliminating the `rating` round-trip bug). Delete unused `public` memberwise initializers per the table in Interface Contracts (keeping `PhotoAlbumInfo.init`, which computes `path` from `folderPath` and `title`). Delete dead fields (`localPath`, `commentCount`, `likeCount`, `isLocallyAvailable`, `memberAssetIds`, `isCloudShared`, `uti`, import `creationDate`/`location`), delete custom `--title` rejection plumbing (`ArgumentParser` rejects unknown options directly), delete `People.requiresLocalValidation`/`hasCropOnlyFlags`/`runningLocally`, and remove `throws` from `PhotosLibraryDiscovery.discover`.
- **Native macOS 27 resource APIs & edited resource role:** Migrate `PHAssetResource.originalFilename` (deprecated at macOS 27) to `res.filename ?? fallbackName` (same deterministic rule at both `LivePhotosLibraryEngine.mapAsset` and `PhotoKitResourceExporter.stream`, falling back to `"\(uuid)_\(idx).\(res.contentType.preferredFilenameExtension ?? "bin")"`) and inspect `res.contentType.conforms(to: .rawImage)` (available from macOS 26.0; rejected keeping deprecated `originalFilename` at the macOS 27 floor). Map `ZDATASTORESUBTYPE = 2` to `"edited"` in `PhotosResourceInventory.swift` (one-line fix; aligning the separate `get` vs. `export` resource-role vocabularies is deferred to Future Improvements).
- **No `PhotosPreviewStager` abstraction:** Delete the two duplicate private export-reply structs in `PhotosScoreCommand.swift` and decode canonical `PhotoExportReceipt` directly, leaving `score`, `classify`, and `SearchHostSources` with their own distinct failure policies intact.

## Open Questions

None open. Every feature cut, landing-order call, interface contract, and live macOS 27.2.1 behavior has been settled.

## Risks & Mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Wrong Live Photo / RAW+JPEG pairing on `import` without `--dry-run` | Mis-paired **Media Asset** enters the **System Photo Library** and must be deleted in Apple Photos | `skills/photos/SKILL.md` directs agents to create an `"Import Review"` **Album**, run a 1–2 file trial with `--album "Import Review"`, inspect `unitKind`/`duplicateOf` in the receipt (or pass `--no-pair`), and then import the rest. |
| **Uncertain Write** during bulk `edit --jsonl` throws before returning `before` | Previous metadata values are not printed if readback fails | `skills/photos/SKILL.md` requires saving `cobble photos get <id>` (or `query --view full`) before bulk clears or overwrites; `edit` validates all targets upfront and commits in one PhotoKit transaction, and narrow readback prevents false **Uncertain Writes** from concurrent edits to untouched fields. |
| Agent crops a group photo using `faceBox` pixel fields instead of normalized coordinates | Pixel fields match original dimensions, not resized `--variant preview` images, so the crop misses the face | `skills/photos/SKILL.md` explicitly instructs agents to multiply normalized `originX`/`originY`/`width`/`height` by the exported preview dimensions. |
| Dropping the SQLite-vs-PhotoKit sampling bridge | If a user mispoints `SystemLibraryPath` to a different bundle than `PHPhotoLibrary.shared()`, `import`'s SQLite dedup could check the wrong catalog | `PhotosLibraryDiscovery.systemLibrary` still reads `photolibraryd`'s `SystemLibraryPath` preference (with fail-closed `IPXDefaultLibraryURLBookmark` vs. `~/Pictures` cross-check when absent), and `verifySystemLibraryAvailable()` fails closed when `PHPhotoLibrary.shared().unavailabilityReason` is set. `export`, `edit`, and `album` operate purely through `PhotoKit`. |
| `PHAssetResource.filename` returning `nil` on an unusual resource | Nil filename would break exported filenames or resource-ID matching | Both `LivePhotosLibraryEngine.mapAsset` and `PhotoKitResourceExporter.stream` call one shared helper returning `res.filename ?? "\(uuid)_\(index).\(res.contentType.preferredFilenameExtension ?? "bin")"`. |
| Regression discovered in one fix after merge | Single-PR revert would roll back unrelated cuts if squashed | Author the single cohesive PR with one logical commit per cut/fix family so any individual change can be reverted cleanly (`git revert <sha>`) and reinstalled with `scripts/install-macos.sh --no-link-skills`. |

## Non-Functional Requirements

- **Security & Privacy:** All SQLite reads stay strictly read-only (`SQLITE_OPEN_READONLY`, `PRAGMA query_only = ON`) under Full Disk Access; writes and exports run inside the signed `Cobblesmith.app` **Permission Host** (`Write Lane` serialization). Dropping `SmithSubprocess` removes `/usr/bin/mdfind` subprocess execution from `CobblePhotos`. Shared **Album** participant `email` and `phone` remain available on `albums --view full` for **Contact Resolution**. Per Charter Rule 11, no new **Scope Token** plumbing is added or relied upon.
- **Performance & Latency:** Deleting the SQLite-vs-PhotoKit UUID/count sampling bridge removes full-library PhotoKit fetches and 4 SQLite queries from every `export`, `edit`, `album`, `import`, `score`, and `classify` batch. Retaining `PhotosScoreStreamChild` preserves the measured warm-batch speedup (`0.06 s` warm vs. `0.90 s` cold on batch 2). Warm SQLite reads remain `92–664 ms` on a `~24,000`-asset library.
- **macOS Compatibility:** Targets macOS 27+ ([ADR 0009](../adr/0009-macos-27-deployment-floor.md)), migrating off macOS 27 deprecated `PHAssetResource.originalFilename` to `.filename` and using `PHAssetResource.contentType` (macOS 26.0+), while keeping `PhotosSchemaResolver` support for macOS 26 and 27 backup `Photos.sqlite` layouts (`PLModelVersion` 19,063–19,999 and 270,000,000–270,999,999).

### Intentional Contract Changes

All contract changes below land in the same PR (Charter Rules 1, 2, and 9):

| # | Contract Area | Before | After |
| --- | --- | --- | --- |
| 1 | `cobble photos people --export-crops` (+ 5 flags) | Exported face crops; emitted `exportedCrops` and `skippedDuplicates` on `PhotoPersonInfo` | Removed (out of scope); `people` is SQLite-only |
| 2 | `cobble photos duplicates` | Dedicated duplicate command + `totalReclaimableBytes` on `PhotosOutcomeExtras` | Removed (out of scope); use `query --sort size --min-bytes` and Apple Photos **Utilities → Duplicates** |
| 3 | `cobble photos libraries --search-root` & Spotlight | Accepted `--search-root`, fell back to `/usr/bin/mdfind`, could throw `spotlight_unavailable` | `--search-root`, `mdfind`, and `spotlight_unavailable` removed (`libraries` checks **System Photo Library**, `~/Pictures`, and explicit `--library`) |
| 4 | `--dry-run` on `import`, `edit`, `album create/add/remove` | Accepted `--dry-run`; emitted `dryRun: true` and `PhotoImportStatus.previewed` | Removed across CLI, requests, receipts, and schemas; replaced by **Shipped Skill** workflows |
| 5 | `PhotoExportReceipt.downloadedFromCloud` | Emitted boolean (falsely `true` on local resource exports) | Removed from `PhotoExportReceipt`, `PhotoPreviewRenderResult`, and schema |
| 6 | `cobble photos edit --title` | Accepted `--title` flag and returned custom `unsupported_field` error | Flag and custom error removed; `ArgumentParser` rejects unknown `--title` directly |
| 7 | Dead model/schema fields | `PhotoAlbumInfo.commentCount`/`likeCount` in model & schema; `PhotoResourceItem.localPath` in model | Removed from models and `SchemaDescriptors+Photos.swift` |
| 8 | `PhotoResourceItem.role` for `ZDATASTORESUBTYPE = 2` | `"unknown"` | `"edited"` |
| 9 | `edit` readback verification | Compared every field of `PhotoEditableSnapshot` | Compares only fields requested in `PhotoEditPatch` |
| 10 | Output-model Swift `Decodable` & unused `public init(...)` | 12 output models implemented `Codable` and public memberwise initializers | Output-only models are `Encodable` with internal initializers (except `PhotoAlbumInfo.init`; `PhotoExportReceipt` stays `Codable`) |
| 11 | System Photo Library identity bridge | Sampled SQLite and PhotoKit UUIDs and exact asset counts before every PhotoKit call | Checks canonical `systemLibrary` path plus `PHPhotoLibrary.shared().unavailabilityReason` |

## Alternatives Considered

### Alternative A: Add a Second Native `PhotoKit` Read Path for System Photo Library `query`
- **Pros:** Eligible System Photo Library queries could read `PHAsset` and `PHAssetExtendedMetadata` directly instead of SQLite.
- **Cons:** Adds a second reader with zero code deleted: `Photos.sqlite` must stay for backup `--library` bundles, titles, saved places, **Persons**/**Face Clusters**, Apple search labels, and Shared **Album** comments. It adds cursor, null-ordering, and burst-pick parity maintenance and forces passive reads to require Photos consent instead of Full Disk Access alone.
- **Reason for Rejection:** Violates Charter Rule 3 (one read path per Full-Disk-Access SQLite domain) and adds maintenance cost with zero deletion gain.

### Alternative B: Keep `--dry-run` or Add an `import --plan` Preview Subcommand
- **Pros:** Previews Live Photo / RAW+JPEG pairing and duplicate matches before importing.
- **Cons:** Retains `~95` lines of preview flags, receipt booleans, and `.previewed` branches (or rebuilds preview plumbing under a new name, violating Charter Rules 8 and 9).
- **Reason for Rejection:** Charter Rule 9 retires `--dry-run`; upfront edit target validation plus `before`/`after` receipts and the **Shipped Skill**'s `"Import Review"` 1–2 file trial workflow cover normal operations without parallel preview paths.

### Alternative C: Keep `people --export-crops` (As-Is, With `normalizedCropRect`, or Stripped of `dHash`)
- **Pros:** Exports face crops in one CLI call without an external cropping step.
- **Cons:** Mixes PhotoKit image rendering, 5 extra flags, unbounded sequential loops, and silent per-asset error swallowing into a passive SQLite read command; `normalizedCropRect` only saves ~25–30 lines while adding a second render path; and face naming still happens in Apple Photos.
- **Reason for Rejection:** Decided out of scope under Charter Rule 1; cutting it removes `~415` production and `495` test lines while keeping `people --samples`, `get` normalized `faceBox`, and `export --variant preview`.

### Alternative D: Keep `cobble photos duplicates` or Expose Apple's Perceptual Group Key on `query`
- **Pros:** Preserves CLI SHA-256 verification and Apple's `ZDUPLICATEPERCEPTUALMATCHINGALBUM` grouping, including on offline backup `--library` bundles.
- **Cons:** `cobble` cannot delete or merge **Media Assets**, so cleanup still goes to Apple Photos (**Utilities → Duplicates**, confirmed live). `duplicates` carries `~303` production and `426` test lines and leaks `totalReclaimableBytes` onto shared page types. Exposing Apple's raw SQLite key on `query` leaks private database keys against `CODING_STANDARDS.md` and expands schemas.
- **Reason for Rejection:** Decided out of scope under Charter Rules 1 and 8; `query --sort size --min-bytes` handles storage audits and Apple Photos handles duplicate merging.

### Alternative E: Delete `cobble photos libraries`, Cut the Bookmark Check, or Keep `mdfind`/`--search-root`
- **Option E1 (Delete `libraries` completely):** Rejected because moving **System Photo Library** detection into `cobble doctor` crosses into `SmithCore` and loses `exists`/`modelVersion`/`sources` inspection for `--library <path>` backups.
- **Option E2 (Cut `IPXDefaultLibraryURLBookmark` check):** Rejected because `systemLibrary` relies on comparing the bookmark against `~/Pictures/Photos Library.photoslibrary` to fail closed when `SystemLibraryPath` is absent.
- **Option E3 (Keep `mdfind` and `--search-root`):** Rejected because Spotlight runs only when nothing else matches, adds `spotlight_unavailable` failures, and is the sole reason `CobblePhotos` depends on `SmithSubprocess`; shell `mdfind` or `find` handles external bundle discovery.

### Alternative F: Skip Shared Album Participants on Summary View, or Cut Shared Album Reader
- **Option F1 (Pass `includeParticipants: view == .full`):** Rejected because `PhotoAlbumInfo.owner` is derived from participant rows and emitted in `--view summary`; skipping participants silently drops `owner`, while full `albums` reads already measure `129 ms`.
- **Option F2 (Cut `PhotosSharedAlbumReader` or drop `email`/`phone`):** Rejected because no public API reads Shared **Album** participants or comments, and participant `email`/`phone` feeds **Contact Resolution**.

### Alternative G: Keep `downloadedFromCloud` (Narrowed or With a Two-Pass 3164 Retry)
- **Pros:** Retains the boolean on `PhotoExportReceipt`.
- **Cons:** Narrowing `allowNetwork && downloading.value` stays wrong whenever `--download` runs on a local file; a two-pass local-first retry on error 3164 adds a second request path for a field that nothing in `cobble`, `skills/`, or `README.md` reads.
- **Reason for Rejection:** Deleting `downloadedFromCloud` removes the bug, `PhotoKitFlag`, and both `progressHandler` closures cleanly.

### Alternative H: Build a Shared `PhotosPreviewStager` Across `score`, `classify`, and `SearchHostSources`
- **Pros:** Centralizes preview export calls.
- **Cons:** The three callers have incompatible error policies (`score` aborts, `classify` isolates per-asset errors in per-item subdirs and has an in-process route, `SearchHostSources` skips by error code). Unifying them silently breaks `score` and `classify`.
- **Reason for Rejection:** Decoding canonical `PhotoExportReceipt` directly in `PhotosScoreCommand` removes the duplicate private struct with zero new abstraction.

### Alternative I: Retire `PhotosScoreStreamChild` or Repair Output-Model `init(from:)` Decoders
- **Option I1 (Retire `PhotosScoreStreamChild`):** Rejected after benchmarking showed cold launches pay `~0.85 s` of SigLIP 2 reload per batch (`1.94 s` vs. `1.10 s` warm for 2 batches). Hardening the child is parked for the `cobble-ml` pass.
- **Option I2 (Repair unused `init(from:)` decoders):** Rejected because only one test decoded `PhotoAssetSummary`; deleting `~200` lines of dead decoders removes the `rating` round-trip bug class under Charter Rule 2.

### Alternative J: Split Cuts and Fixes Across Multiple Pull Requests
- **Pros:** Smaller individual diffs.
- **Cons:** Schema, `ADR 0007`, `GLOSSARY.md`, `skills/photos/SKILL.md`, and `FixturePhotosLibraryEngine` edits overlap across every cut; splitting causes repeated churn across PRs.
- **Reason for Rejection:** One cohesive PR structured as one logical commit per cut/fix family preserves clean per-change `git revert` while keeping a single final verification gate.

## Additional Resources

- [Cobblesmith Architecture Pruning Charter](./architecture-pruning-charter.md)
- [GLOSSARY.md](../../GLOSSARY.md)
- [ADR 0007 (updated in this PR)](../adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md)
- [ADR 0009 (macOS 27 deployment floor)](../adr/0009-macos-27-deployment-floor.md)
- [skills/photos/SKILL.md](../../skills/photos/SKILL.md)
- [skills/search/SKILL.md](../../skills/search/SKILL.md)

## Future Improvements

- **Shared `SmithSQLite` cleanup & query tuning:** Deferred to the Charter's end-of-charter cross-domain pass (`Sources/SmithSQLite/` stays untouched here).
- **Semantic Index freshness & staging pass (`SearchHostSources*`):** Deferred to the Charter's end-of-charter **Semantic Index** pass (emitting `ZASSET.ZADJUSTMENTTIMESTAMP` conditionally on edited assets so unedited hashes stay unchanged, fixing `skippableStagingCodes` while keeping `export_failed` fatal, handling degraded thumbnails, pruning emptied text entries, and adopting `PHPhotoLibrary.currentChangeToken`).
- **ML scoring child hardening (`PhotosScoreStreamChild.swift`):** Deferred to the `cobble-ml` pass (check `.exited(code != 0)` without tripping on cobble's own SIGTERM, and add one `120 s` reply timeout via `SmithCore.AsyncTimeout.withTimeout`).
- **Resource-role vocabulary alignment:** Aligning `get`'s camelCase resource roles (`original`, `edited`, `pairedVideo`) with `export`'s snake_case roles (`photo`, `full_size_photo`, `paired_video`) is deferred so this PR stays focused on pruning.
- **Shared cross-domain `--dry-run` cleanup:** Removing `CommandRoute.write(to:dryRun:)`'s `dryRun` parameter and shared `--dry-run` wording in `CODING_STANDARDS.md` and `GLOSSARY.md` (**Write Receipt**) lands once all remaining domains drop `--dry-run`.

---

## Numbered Acceptance Scenarios

These scenarios define the checkable behavioral contract for automated unit and acceptance tests:

1. **Out-of-scope features cleanly removed (`people --export-crops`, `duplicates`, `libraries` Spotlight/`--search-root`):** `cobble photos duplicates`, `cobble photos people --export-crops` (and its 5 crop flags), and `cobble photos libraries --search-root` are rejected by the CLI; `cobble photos libraries` discovers **System Photo Library** (preserving the fail-closed `IPXDefaultLibraryURLBookmark` vs. `~/Pictures` cross-check), `~/Pictures`, and explicit `--library <path>` without invoking `/usr/bin/mdfind`.
2. **Passive `people` retains full read surface:** `cobble photos people` runs strictly via read-only SQLite under Full Disk Access (supporting `--library`, `--include-hidden`, `--include-unnamed`, `--unnamed-only`, `--min-faces`, `--detection-kind`, `--limit`, and `--samples`), and omits `exportedCrops` and `skippedDuplicates`.
3. **No `--dry-run` on Photos writes (`import`, `edit`, `album create/add/remove`):** `--dry-run` is rejected on every Photos write verb; `dryRun` and `"previewed"` never appear in receipts; `import` runs its existing Live Photo / RAW+JPEG pairing, duplicate dedup, and `supportsAssetResourceTypes` preflight on committed runs; `edit` rejects bad/locked targets upfront before committing and returns `before`/`after` **Write Receipts**; and existing error-guardrail tests fail on their actual target error (not unknown `--dry-run`).
4. **Encode-only output models, dead fields removed, and Shared Album `owner` preserved:** Output-only models encode identically with no hand-written `init(from:)` decoders; `PhotoAlbumInfo` omits `commentCount`/`likeCount` while `albums --view summary` keeps `owner` and `albums --view full` keeps `participants` (`name`, `email`, `phone`, `role`, `isCurrentUser`); `PhotoResourceItem` omits `localPath` and maps `ZDATASTORESUBTYPE = 2` to `"edited"`.
5. **Export receipts drop `downloadedFromCloud` and migrate macOS 27 resource APIs:** `PhotoExportReceipt` omits `downloadedFromCloud`; `streamResource` returns `Void`; `LivePhotosLibraryEngine` and `PhotoKitResourceExporter` resolve resource names via `PHAssetResource.filename` with one deterministic non-nil fallback and inspect RAW conformance via `PHAssetResource.contentType`.
6. **Single per-asset `PhotoEditPatch`, narrow readback, and `--title` removal:** Both flag-based `edit` and `edit --jsonl` (via `PhotosBatchEditItem` preserving per-line `"Input line N"` errors) construct per-asset `PhotoEditPatch` values; readback succeeds when an untouched field changes concurrently while throwing `uncertain_write` when a requested field mismatches; and unknown `--title` is rejected by `ArgumentParser`.
7. **System Photo Library availability check without SQLite sampling:** `requirePhotoKitSystemLibrary` validates Photos Read/Write authorization, canonical `systemLibrary` path matching, and `verifySystemLibraryAvailable()` (`unavailabilityReason == nil`) without calling SQLite UUID/count sampling; `export`, `edit`, and `album` run with zero SQLite queries when `--library` is omitted or matches `systemLibrary`.
8. **Score command decodes canonical `PhotoExportReceipt`:** `PhotosScoreCommand` decodes `PhotoExportReceipt` directly with zero duplicate private export-reply structs while preserving its abort-on-export-failure policy.
9. **Schemas, docs, ADR 0007, GLOSSARY, and release tests aligned:** `SchemaDescriptors+Photos.swift` (if still present on `origin/main`), `ADR 0007` (body + changelog), `GLOSSARY.md` (**Face Cluster**), `skills/photos/SKILL.md` (frontmatter + body), `skills/search/SKILL.md` (`--dry-run` line), `README.md`, and `docs/designs/cli-contract.md` reflect all removals; doc-token tests assert removed tokens are absent; `swift build`, `swift test`, `swift test -c release`, and `swiftlint lint --strict` pass with zero edits to `Sources/SmithSQLite/`.

---

## Detailed Implementation Plan

This work lands as **one cohesive PR** (structured as one logical commit per cut/fix family) with **one final build, lint, and test gate** (`swift build && swift test && swift test -c release && swiftlint lint --strict`). Each slice below deletes files only once their callers are updated in the same slice so every slice builds cleanly.

### Deleted Files Summary (6 Production Files, 5 Test Files)

- **Deleted Production Files (`6` files):**
  1. `Sources/CobblePhotos/PhotosDuplicatesService.swift` (`251` lines — Slice 1)
  2. `Sources/cobble/PhotosDuplicatesCommand.swift` (`42` lines — Slice 1)
  3. `Sources/CobblePhotos/Export/PhotosFaceCropExporter.swift` (`215` lines — Slice 1)
  4. `Sources/CobblePhotos/Models/PhotosAssetDetailModels+Coding.swift` (`271` lines — Slice 2)
  5. `Sources/CobblePhotos/Writes/PhotoKitWriteDriver.swift` (`28` lines — Slice 2)
  6. `Sources/cobble/PhotosBatchEditInput.swift` (`50` lines — Slice 3)
- **Deleted Test Files (`5` files, `979` lines exact):**
  1. `Tests/CobblePhotosTests/PhotosFaceCropExportAcceptanceTests.swift` (`376` lines — Slice 1)
  2. `Tests/CobblePhotosTests/PhotosFaceCropUnitTests.swift` (`119` lines — Slice 1)
  3. `Tests/CobblePhotosTests/PhotosDuplicatesAcceptanceTests.swift` (`256` lines — Slice 1)
  4. `Tests/CobblePhotosTests/PhotosDuplicatesUnitTests.swift` (`170` lines — Slice 1)
  5. `Tests/CobblePhotosTests/PhotosSpotlightDiscoveryTests.swift` (`58` lines — Slice 1)

### Interface Contracts

#### Pruned Engine DTOs & Protocol (`Sources/CobblePhotos/PhotosLibraryEngine.swift`)

```swift
public struct PhotoEngineResourceDescriptor: Sendable, Equatable {
    public let resourceId: String
    public let role: String
    public let filename: String
    public init(resourceId: String, role: String, filename: String)
    // Removed: uti (never read), isLocallyAvailable (hard-coded true in live engine)
}

public struct PhotoEngineAssetRecord: Sendable, Equatable {
    public let id: String
    var localIdentifier: String
    public let isEdited: Bool
    public let isLivePhoto: Bool
    public let isRawPair: Bool
    public let canEditProperties: Bool
    public let snapshot: PhotoEditableSnapshot
    public let resources: [PhotoEngineResourceDescriptor]
    public init(
        id: String, isEdited: Bool = false, isLivePhoto: Bool = false, isRawPair: Bool = false,
        canEditProperties: Bool = true, snapshot: PhotoEditableSnapshot = PhotoEditableSnapshot(),
        resources: [PhotoEngineResourceDescriptor] = []
    )
    // Removed: isCloudShared (never read in Sources/)
}

public struct PhotoEngineAlbumRecord: Sendable, Equatable {
    public let id: String
    let localIdentifier: String
    public let title: String
    public let folderPath: String?
    public let isEditableUserAlbum: Bool
    public init(id: String, title: String, folderPath: String? = nil,
                isEditableUserAlbum: Bool = true, localIdentifier: String? = nil)
    // Removed: memberAssetIds (dead protocol default)
}

public struct PhotoCreationUnitInput: Sendable, Equatable {
    public let unitKind: String
    public let resources: [PhotoCreationResourceInput]
    public init(unitKind: String, resources: [PhotoCreationResourceInput])
    // Removed: creationDate, location (never populated by any caller)
}

public struct PhotoPreviewRenderResult: Sendable, Equatable {
    public let jpegData: Data
    public let degraded: Bool
    public init(jpegData: Data, degraded: Bool)
    // Removed: downloadedFromCloud
}

public protocol PhotosLibraryEngine: Sendable {
    func authorizationStatus() -> PhotosAccessStatus
    func verifySystemLibraryAvailable() throws
    func fetchAssets(ids: [String]) throws -> [PhotoEngineAssetRecord]
    func streamResource(
        assetID: String, resourceID: String, destinationURL: URL,
        allowNetwork: Bool, timeoutSeconds: Double
    ) async throws
    func renderPreviewJPEG(
        assetID: String, allowNetwork: Bool, timeoutSeconds: Double, maxDimension: Int?
    ) async throws -> PhotoPreviewRenderResult
    func fetchAlbums() throws -> [PhotoEngineAlbumRecord]
    func fetchAlbumMembers(albumID: String) throws -> [String]?
    func createAssets(units: [PhotoCreationUnitInput], targetAlbumID: String?) async throws -> [String]
    func applyAssetEdits(_ patches: [(localIdentifier: String, patch: PhotoEditPatch)]) async throws -> [PhotoEngineAssetRecord]
    func createUserAlbum(title: String) async throws -> PhotoEngineAlbumRecord
    func addAssets(_ assetIDs: [String], toAlbumID albumID: String) async throws
    func removeAssets(_ assetIDs: [String], fromAlbumID albumID: String) async throws
}
// Removed: verifySystemLibraryBridge(systemLibraryURL:sampledSQLiteAssetIDs:),
//   3-arg renderPreviewJPEG overload, default extensions for renderPreviewJPEG and fetchAlbumMembers.
```

#### Unified Per-Asset `PhotoEditPatch` (`Sources/CobblePhotos/Models/PhotosWriteAndExportModels.swift`) & `PhotosService` Write Signatures (`Sources/CobblePhotos/PhotosService+Writes.swift`)

```swift
/// Single per-asset validated metadata edit patch (replaces PhotosEditRequest, PhotoEditPlan, PhotoEngineAssetMutation).
/// `PhotosBatchEditItem` (Codable JSONL + `--batch-json` wire type) and `PhotoEditableSnapshot` (receipt shape) stay intact.
public struct PhotoEditPatch: Sendable, Equatable {
    public let favorite: Bool?
    public let hidden: Bool?
    public let creationDate: Date?
    public let location: PhotoCoordinate?
    public let clearLocation: Bool
    public let caption: String?
    public let clearCaption: Bool
    public let rating: Int?
    public let addKeywords: [String]
    public let removeKeywords: [String]
    public let clearKeywords: Bool

    /// Validates flags/strings once (ISO-8601 date, coordinate, rating 0...5, mutual exclusions, non-empty edit).
    public init(
        favorite: Bool? = nil, hidden: Bool? = nil, creationDate: String? = nil,
        location: String? = nil, clearLocation: Bool = false,
        caption: String? = nil, clearCaption: Bool = false, rating: Int? = nil,
        addKeywords: [String] = [], removeKeywords: [String] = [], clearKeywords: Bool = false
    ) throws

    /// Validates one decoded JSONL item (preserving "Input line N: ..." errors in PhotosBatchEditParser).
    public init(item: PhotosBatchEditItem) throws

    func receipt(for asset: PhotoEngineAssetRecord) -> PhotoEditReceipt
    /// Verifies only fields requested by this patch (tolerates concurrent edits to untouched fields).
    func verified(actual: PhotoEditableSnapshot, against expected: PhotoEditableSnapshot) -> Bool
}

// Updated PhotosService write & discovery signatures (zero dryRun, zero searchRoots):
//   func libraries(libraryPath: String? = nil) throws -> PhotosResult<PhotoLibraryInfo>
//   func importAssets(_ request: PhotosImportRequest) async throws -> PhotosResult<PhotoImportReceipt>
//   func editAssets(ids: [String], patch: PhotoEditPatch, libraryPath: String? = nil) async throws -> PhotosResult<PhotoEditReceipt>
//   func editAssetsBatch(_ items: [PhotosBatchEditItem], libraryPath: String? = nil) async throws -> PhotosResult<PhotoEditReceipt>
//   func createAlbum(title: String, libraryPath: String? = nil) async throws -> PhotosResult<PhotoAlbumWriteReceipt>
//   func addAlbumMembers(album: String, assetIDs: [String], libraryPath: String? = nil) async throws -> PhotosResult<PhotoAlbumWriteReceipt>
//   func removeAlbumMembers(album: String, assetIDs: [String], libraryPath: String? = nil) async throws -> PhotosResult<PhotoAlbumWriteReceipt>
```

#### Output-Model Conformance & Initializer Table

| Type | Conformance | Initializer Visibility | Notes |
| --- | --- | --- | --- |
| `PhotoExportReceipt`, `PhotoExportedFile` | `Codable` (synthesized) | `public` (synthesized / retained) | Decoded by `PhotosScoreCommand`, `ClassifyCommand`, and `SearchHostSources`; drops `downloadedFromCloud` |
| `PhotoLibraryInfo`, `PhotoCoordinate`, `PhotoBoundingBox`, `PhotoDetectedPerson` | `Codable` (synthesized) | Internal (synthesized) | Zero hand-written coding |
| `PhotoAlbumInfo` | `Encodable` | `internal` custom `init` retained | Retains `folderPath`/`title` → `path` derivation; drops `init(from:)`, `commentCount`, `likeCount` |
| `PhotoAssetSummary`, `PhotoAssetDetail`, `PhotoPersonInfo`, `PhotoPlaceInfo`, `PhotoSearchLabels`, `PhotoShareParticipant`, `PhotoSharedComment`, `PhotoResourceItem`, `PhotoEXIFInfo`, `PhotoImportReceipt`, `PhotoEditableSnapshot`, `PhotoEditReceipt`, `PhotoAlbumWriteReceipt` | `Encodable` | Internal (synthesized) | Drops `init(from:)` and unused `public init(...)`; `PhotoPersonInfo` drops `exportedCrops`, `skippedDuplicates`, `withCrops`; `PhotoResourceItem` drops `localPath`; receipts drop `dryRun`; `PhotoImportStatus` drops `.previewed`; `PhotoDuplicateMatchKind` (for `import`) stays intact |
| `PhotosDiscoveryConfig` | `Sendable, Equatable` | `public` (retained) | Drops `spotlightLibraryPaths` |
| `PhotosOutcomeExtras` | `SmithDomainOutcomeExtras, Codable` | `public` (retained) | Drops `totalReclaimableBytes` |
| `PhotoExportedFaceCrop`, `PhotosPeopleCropExportRequest`, `PhotosDuplicatesRequest`, `PhotoDuplicatesMatchKind`, `PhotoDuplicateGroup` | Deleted | Deleted | Retired with `--export-crops` and `duplicates` |

Plain-import test files that construct output models (`Tests/CobblePhotosTests/FixturePhotosLibraryEngine.swift`, `PhotosDecodersUnitTests.swift`, `PhotosQueryOrderingTests.swift`, `PhotosBatchEditTests.swift`, and `Tests/CobbleSchemaContractTests/PhotosSchemaFixtures.swift`, `ReviewerVerifierFixesAcceptanceTests.swift` if still present on `origin/main`) switch to `@testable import CobblePhotos`.

---

### Slice 1 — Out-of-Scope Feature Removals (`people --export-crops`, `duplicates`, `libraries` Spotlight/`--search-root`)

1. **Delete production files:** `Sources/CobblePhotos/PhotosDuplicatesService.swift`, `Sources/cobble/PhotosDuplicatesCommand.swift`, `Sources/CobblePhotos/Export/PhotosFaceCropExporter.swift`.
2. **Delete test files:** `Tests/CobblePhotosTests/PhotosFaceCropExportAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosFaceCropUnitTests.swift`, `Tests/CobblePhotosTests/PhotosDuplicatesAcceptanceTests.swift`, `Tests/CobblePhotosTests/PhotosDuplicatesUnitTests.swift`, `Tests/CobblePhotosTests/PhotosSpotlightDiscoveryTests.swift`.
3. **`Package.swift` (Modify):** Remove `"SmithSubprocess"` from the `CobblePhotos` target dependencies (`Package.swift:135`).
4. **`Sources/CobblePhotos/SQLite/PhotosLibraryDiscovery.swift` & `Sources/CobblePhotos/PhotosService.swift` (Modify):** Remove `import SmithSubprocess`, `subprocessRunner`, `spotlightPaths()`, `--search-root` enumeration, and `throws` on `discover(library:)`. Retain `systemLibrary` (including the `IPXDefaultLibraryURLBookmark` vs. `~/Pictures` cross-check), `~/Pictures` scan, and explicit `--library`. Remove `spotlightLibraryPaths` from `PhotosDiscoveryConfig`, drop `searchRoots` from `PhotosService.libraries`, remove `totalReclaimableBytes` from `PhotoPage`, and keep `includeParticipants: true` in `PhotosService.albums` so Shared **Album** `owner` stays intact in `--view summary`. Update stale doc comments (`PhotosService.swift:4`).
5. **`Sources/CobblePhotos/Decoders/PhotosPeopleAndFacesDecoder.swift`, `Sources/CobblePhotos/Decoders/PhotosResourceInventory.swift`, `Sources/CobblePhotos/PhotosService+Export.swift` (Modify):**
   - `PhotosPeopleAndFacesDecoder.swift`: Delete `cropClusters` and `cropCandidateQuery` (`:113-153`); retain `people(...)`, `SampleRanking`, and `ZDUPLICATEPERCEPTUALMATCHINGALBUM` dedup for `--samples`.
   - `PhotosResourceInventory.swift`: Add `case 2: "edited"` to `role(_:)`.
   - `PhotosService+Export.swift`: Delete `PhotosPeopleCropExportRequest` and `exportPeopleCrops` (and stale doc comments); retain `export(_:)` and `outputDirectory`.
6. **`Sources/cobble/PhotosCommand.swift` & `Sources/cobble/PhotosRichReadCommands.swift` (Modify):**
   - `PhotosCommand.swift`: Remove `Duplicates.self` from `subcommands` and `--search-root` from `Libraries`.
   - `PhotosRichReadCommands.swift`: Delete `--export-crops`, `--crop-size`, `--include-context`, `--download`, `--timeout`, `--overwrite`, `hasCropOnlyFlags`, `requiresLocalValidation`, and `.runningLocally(when:)` on `People`; move the `includeUnnamed && unnamedOnly` check into `validate()`.
7. **`Sources/CobblePhotos/Models/PhotosModels.swift` & `Sources/CobblePhotos/Models/PhotosAssetDetailModels.swift` (Modify — Slice 1 removals):** Remove `totalReclaimableBytes` from `PhotosOutcomeExtras`, and remove `PhotoExportedFaceCrop`, `exportedCrops`, `skippedDuplicates`, and `withCrops` from `PhotoPersonInfo`.

### Slice 2 — Models, Engine Consolidation, Identity Bridge Cut & Native Resource APIs

8. **`Sources/CobblePhotos/Models/PhotosModels.swift`, `Sources/CobblePhotos/Models/PhotosAssetDetailModels.swift`, `Sources/CobblePhotos/PhotoEXIFInfo.swift`, `Sources/CobblePhotos/Models/PhotosWriteAndExportModels.swift` (Modify) & Delete `Sources/CobblePhotos/Models/PhotosAssetDetailModels+Coding.swift`:**
   - Apply the Output-Model Conformance & Initializer Table above (fold remaining concise `Encodable` extensions from `PhotosAssetDetailModels+Coding.swift` into `PhotosAssetDetailModels.swift` and delete `PhotosAssetDetailModels+Coding.swift`).
   - Remove `commentCount`/`likeCount` (`PhotoAlbumInfo`), `localPath` (`PhotoResourceItem`), `downloadedFromCloud` (`PhotoExportReceipt`), `dryRun` (requests & receipts), and `PhotoImportStatus.previewed`.
   - Define `PhotoEditPatch` in `PhotosWriteAndExportModels.swift` (replacing `PhotosEditRequest`, `PhotoEditPlan`, and `PhotoEngineAssetMutation`).
9. **`Sources/CobblePhotos/PhotosService+Queries.swift` & `Sources/CobblePhotos/PhotosSearchEnrichment.swift` (Modify):** Unify `PhotoAssetDetail` assembly so `PhotoDetailSnapshot` mutates or builds the record once instead of copying 33 arguments twice; share one `searchIndexWarning(_:)` helper across both files.
10. **`Sources/CobblePhotos/PhotosLibraryEngine.swift`, `Sources/CobblePhotos/LivePhotosLibraryEngine.swift`, `Sources/CobblePhotos/SQLite/PhotosLibraryIdentityBridge.swift` (Modify) & Delete `Sources/CobblePhotos/Writes/PhotoKitWriteDriver.swift`:**
    - Apply the pruned `PhotosLibraryEngine` protocol and DTO contracts above (`streamResource` returns `Void`; drops `verifySystemLibraryBridge`, 3-arg `renderPreviewJPEG`, default extensions, `isLocallyAvailable`, `memberAssetIds`, `isCloudShared`, `uti`, import `creationDate`/`location`).
    - `LivePhotosLibraryEngine.swift`: Delegate `authorizationStatus()` to `CobblePhotosDomain.authorizationStatus()`; implement `verifySystemLibraryAvailable()` checking `PHPhotoLibrary.shared().unavailabilityReason`; move `changes` from `PhotoKitWriteDriver.swift` here; delete the 7 one-line write forwarders; call `PhotoKitResourceExporter.stream` and `PhotoKitPreviewExporter.render` (including the `Int?` → `CGFloat` conversion from `PhotoKitExportDriver.swift:33`) directly; add one shared resource-filename helper using `res.filename ?? "\(uuid)_\(index).\(res.contentType.preferredFilenameExtension ?? "bin")"` and use `res.contentType.conforms(to: .rawImage)` in `roleName(for:)`.
    - `PhotosLibraryIdentityBridge.swift`: Delete `assetPredicate`, `sampledAssetIDs`, `verifySQLite`, and `read(library:_:)` (`~70` lines); keep `canonical(_:)`, `preferredAssetIDs(_:)`, and `assetUUID(_:)`.
    - `PhotosService.swift`: Update `requirePhotoKitSystemLibrary` to call `try libraryEngine.verifySystemLibraryAvailable()` instead of SQLite UUID/count sampling.
11. **`Sources/CobblePhotos/Export/PhotoKitExportDriver.swift`, `PhotoKitResourceExporter.swift`, `PhotoKitPreviewExporter.swift`, `PhotosExportCoordinator.swift` (Modify):**
    - `PhotoKitExportDriver.swift`: Delete `streamResource`, `renderPreviewJPEG`, and `PhotoKitFlag`; retain `PhotoKitRequestGate`, `classify`, `downloadHint`, and `timedOut`.
    - `PhotoKitResourceExporter.swift`: Return `Void`; remove `progressHandler` and `downloading` flag; match resource IDs using the same shared `res.filename` fallback helper as `LivePhotosLibraryEngine.mapAsset`.
    - `PhotoKitPreviewExporter.swift`: Remove `progressHandler`, `downloading` flag, and `downloadedFromCloud`.
    - `PhotosExportCoordinator.swift`: Remove `downloaded` tracking from `stage(...)` and `PhotoExportReceipt(...)`.
12. **`Sources/CobblePhotos/Writes/PhotoKitAlbumWriter.swift`, `PhotoKitImportWriter.swift`, `PhotoKitMutationWriter.swift`, `Sources/CobblePhotos/PhotosBatchEditParser.swift`, `Sources/CobblePhotos/PhotosService+Writes.swift` (Modify):**
    - Convert `PhotoKitAlbumWriter.swift`, `PhotoKitImportWriter.swift`, and `PhotoKitMutationWriter.swift` from `extension PhotoKitWriteDriver` to `extension LivePhotosLibraryEngine` (implementing the protocol methods directly).
    - `PhotoKitImportWriter.swift`: Delete the unreachable `creationDate`/`location` branch (`:46-49`).
    - `PhotoKitMutationWriter.swift`: Move `PhotoEditPatch` validation/receipt/readback methods (`verified(actual:against:)` comparing only requested fields) here or in `PhotosWriteAndExportModels.swift`; apply `PhotoEditPatch` directly in `applyAssetEdits`; fix inaccurate `change.caption` comment (`:128`); drop redundant keyword set diff when `clearKeywords == false`.
    - `PhotosBatchEditParser.swift`: Refactor `validated` to build `[PhotoEditPatch]` directly without a `dryRun` parameter, preserving per-line `"Input line N: ..."` errors.
    - `PhotosService+Writes.swift`: Apply the updated `PhotosService` signatures; remove all `dryRun` branches and `--title` custom `unsupported_field` branch.

### Slice 3 — CLI Cleanup, Docs, ADR 0007, GLOSSARY & Conditional Schemas

13. **`Sources/cobble/PhotosWriteCommands.swift`, `Sources/cobble/PhotosBatchInput.swift`, `Sources/cobble/PhotosScoreCommand.swift` (Modify) & Delete `Sources/cobble/PhotosBatchEditInput.swift`:**
    - `PhotosWriteCommands.swift`: Remove `@Flag var dryRun` across every write command (passing `dryRun: false` to `CommandRoute.write`); remove `--title` flag and local-validation branch from `Edit`; merge `AlbumAdd` and `AlbumRemove` behind one shared helper (keeping the `add` and `remove` subcommand names and flags identical).
    - `PhotosBatchInput.swift`: Absorb `PhotosBatchEditInput` (`PhotosBatchEditInput.swift` deleted).
    - `PhotosScoreCommand.swift`: Delete duplicate private `PhotosScoreExportReply` / `PhotosScoreExportReceipt` / `PhotosScoreExportedFile` structs and decode canonical `PhotoExportReceipt` directly; replace `--dry-run` in `PhotosScore` help text with the inspect-then-write workflow.
14. **Conditional Schema Cleanup (`Sources/CobbleSchemas/SchemaDescriptors+Photos.swift` — Modify ONLY if present on `origin/main`; skip if the Core-first PR already deleted `CobbleSchemas`):**
    - Remove `"duplicates"` verb and `totalReclaimableBytes`, remove `exportedCrops`/`skippedDuplicates`, remove `dryRun` and `"previewed"`, remove `downloadedFromCloud`, and remove dead `commentCount`/`likeCount` (minimal deletions only — no schema refactoring).
15. **Docs, ADR 0007, GLOSSARY & Shipped Skills (Modify):**
    - `docs/adr/0007-split-photos-between-sqlite-reads-and-photokit-writes.md`: Edit stale body sentences (`lines 7, 20–22`) to remove `duplicates`, `people --export-crops`, and SQLite-vs-PhotoKit count/UUID bridge claims, and append a Changelog entry recording the pruning decisions.
    - `GLOSSARY.md`: Update **Face Cluster** (`:106`) to remove "and crop export".
    - `skills/photos/SKILL.md`: Update frontmatter (`line 3`) and body to remove `duplicates`, `--export-crops`, `--search-root`, `--dry-run`, `downloadedFromCloud`, and `--title`; add concise plain-English write guidance (`"Import Review"` 1–2 file trial import, required `get` pre-read before bulk `edit --jsonl`, normalized `faceBox` coordinates for manual face crops, and Apple Photos **Utilities → Duplicates** for duplicate cleanup); replace the `score | jq | album add --dry-run` pipe example with a two-step inspect-then-write example.
    - `skills/search/SKILL.md`: Remove `--dry-run` (`:38`).
    - `README.md`: Remove `duplicates`, `--export-crops`, and `--dry-run` mentions (`:194, 196, 209`).
    - `docs/designs/cli-contract.md`: Remove `totalReclaimableBytes` (`:215`) and update Photos verb list (`duplicates` removed).

### Slice 4 — Complete Modified Test File List & Scenario -> `@Test` Mapping

#### Modified Test Files (Exhaustive List)

Every test file below updates for the removed symbols and switches to `@testable import CobblePhotos` where it constructs internal output models:

1. `Tests/CobblePhotosTests/CobblePhotosSuite.swift` — remove suite entries for deleted `PhotosFaceCrop*` / `PhotosDuplicates*` / `PhotosSpotlightDiscoveryTests`.
2. `Tests/CobblePhotosTests/FixturePhotosLibraryEngine.swift` — switch to `@testable import CobblePhotos`; conform to pruned `PhotosLibraryEngine` (`verifySystemLibraryAvailable()`, `Void`-returning `streamResource`, 4-arg `renderPreviewJPEG`); replace removed DTO hooks with fixture-owned state (`offloadedResourceIDs: Set<String>`, `albumMembersByID: [String: [String]]`, `appliedPatchesLog: [(String, PhotoEditPatch)]`).
3. `Tests/CobblePhotosTests/PhotosRichReadReviewTests.swift` — remove `spotlightLibraryPaths:` argument.
4. `Tests/CobblePhotosTests/PhotosSchemaResolverTests.swift` — remove `spotlightLibraryPaths:` arguments (`:18, 33`).
5. `Tests/CobblePhotosTests/Stage2DecoderSupport.swift` — remove `spotlightLibraryPaths:` argument (`:145`).
6. `Tests/CobblePhotosTests/Stage2WritesSupport.swift` — update `FixturePhotosLibraryEngine` calls for pruned DTOs (`albumMembersByID`, `offloadedResourceIDs`, `appliedPatchesLog`).
7. `Tests/CobblePhotosTests/PhotosPreviewMaxSizeTests.swift` — remove `PhotosFaceCropImage.cropRect` test (`:27`); drop `downloadedFromCloud` assertions.
8. `Tests/CobblePhotosTests/PhotosHardeningUnitTests.swift` — remove `discover(searchRoots:)` (`:29`) and `--dry-run` lane assertions (`:171-174`).
9. `Tests/CobblePhotosTests/PhotosLibraryBridgeTests.swift` — remove `verifySQLite` / `sampledAssetIDs` / `verifySystemLibraryBridge` tests; retain canonical-path and `systemLibrary` bookmark vs. `~/Pictures` fail-closed tests.
10. `Tests/CobblePhotosTests/PhotosStage1DiscoveryAndCLIAcceptanceTests.swift` — remove `spotlightLibraryPaths:` and `--search-root` tests; add assertions rejecting `duplicates`, `people --export-crops`, and `libraries --search-root`.
11. `Tests/CobblePhotosTests/PhotosStage1AcceptanceTests.swift` — remove `spotlightLibraryPaths:` and `commentCount`/`likeCount` assertions; assert `albums --view summary` keeps `owner` and `--view full` keeps participant `email`/`phone`.
12. `Tests/CobblePhotosTests/PhotosQueryOrderingTests.swift` — rewrite single `PhotoAssetSummary` decode assertion (`:12`) to inspect encoded JSON directly (`@testable import CobblePhotos`).
13. `Tests/CobblePhotosTests/PhotosDecodersUnitTests.swift` — `@testable import CobblePhotos`; assert `ZDATASTORESUBTYPE = 2` maps to `"edited"` and `localPath` is absent.
14. `Tests/CobblePhotosTests/PhotosUnnamedClustersAcceptanceTests.swift` — remove `spotlightLibraryPaths:`; assert `people` omits `exportedCrops`/`skippedDuplicates` and retains `--include-hidden`, `--unnamed-only`, and `--samples`.
15. `Tests/CobblePhotosTests/PhotosExportUnitTests.swift`, `PhotosExportReviewTests.swift`, `PhotosStage2ExportAcceptanceTests.swift` — migrate off `isLocallyAvailable` to fixture `offloadedResourceIDs`; drop `downloadedFromCloud` assertions; assert `PhotoExportReceipt` omits `downloadedFromCloud`.
16. `Tests/CobblePhotosTests/PhotosStage2WritesAcceptanceTests.swift` — convert the dry-run Live Photo / RAW+JPEG pairing and dedup test (`:21-29`) into a committed import against `FixturePhotosLibraryEngine` so pairing coverage stays intact; remove all other `dryRun` assertions.
17. `Tests/CobblePhotosTests/PhotosWritesUnitTests.swift` — remove `addAlbumMembers(dryRun: true)` (`:86`), `memberAssetIds:` (`:99-100`), and `--title` custom error test; add narrow-readback test (concurrent untouched-field change succeeds; requested-field mismatch throws `uncertain_write`).
18. `Tests/CobblePhotosTests/PhotosBatchEditTests.swift` — `@testable import CobblePhotos`; update to `PhotoEditPatch` and `PhotosService.editAssetsBatch`; strip `--dry-run` from error-guardrail tests (`:212, 242`) and assert their real target error; add test rejecting `--dry-run`.
19. `Tests/CobblePhotosTests/PhotosBatchInputHostTests.swift` & `Pass3PhotosMLPipesAcceptanceTests.swift` — strip `--dry-run` from guardrail tests (`:23`, `:24-111`) so they still assert their real usage/input errors.
20. `Tests/CobblePhotosTests/PhotosScoreBatchTests.swift` & `PhotosScoreAcceptanceTests.swift` — remove `addAlbumMembers(dryRun: true)` (`:79`) and verify `PhotosScoreCommand` decodes canonical `PhotoExportReceipt` cleanly.
21. `Tests/CobblePhotosTests/CLIContractPhotosAcceptanceTests.swift` — update subcommand list (remove `duplicates`, `--export-crops`, `--search-root`, `--dry-run`, `--title`).
22. `Tests/CobblePhotosTests/PhotosAuditDocsAcceptanceTests.swift` & `PhotosStage3SkillAndDocsAcceptanceTests.swift` — invert doc-token checks to verify `duplicates`, `--export-crops`, `--search-root`, and `--dry-run` are absent from `skills/photos/SKILL.md`, `README.md`, and `--help`.
23. **Conditional (`CobbleSchemaContractTests` — update ONLY if present on `origin/main`):** `Tests/CobbleSchemaContractTests/PhotosSchemaFixtures.swift`, `SchemaContractTests+Cases.swift`, `ReviewerVerifierFixesAcceptanceTests.swift` (`@testable import CobblePhotos`; remove `photos.duplicates`, `dryRun`, `previewed`, `downloadedFromCloud`, `exportedCrops`, `skippedDuplicates`, `commentCount`, `likeCount`).

#### Acceptance Scenario -> `@Test` Mapping

| Scenario | Test File | Required Assertions |
| --- | --- | --- |
| **1** (Out-of-scope cuts & `libraries` shrink) | `PhotosStage1DiscoveryAndCLIAcceptanceTests.swift`, `CLIContractPhotosAcceptanceTests.swift`, `PhotosLibraryBridgeTests.swift` | Assert `duplicates`, `people --export-crops`, and `libraries --search-root` exit with usage error; `libraries` finds **System Photo Library** + `~/Pictures` + `--library`; bookmark vs. `~/Pictures` conflict fails closed. |
| **2** (Passive `people`) | `PhotosUnnamedClustersAcceptanceTests.swift`, `PhotosDecodersClusterTests.swift` | Assert `people` supports `--library`, `--include-hidden`, `--include-unnamed`, `--unnamed-only`, `--min-faces`, `--detection-kind`, `--limit`, `--samples`, and omits `exportedCrops`/`skippedDuplicates`. |
| **3** (No `--dry-run` on writes; pairing & guardrails preserved) | `PhotosStage2WritesAcceptanceTests.swift`, `PhotosBatchEditTests.swift`, `Pass3PhotosMLPipesAcceptanceTests.swift`, `PhotosBatchInputHostTests.swift` | Assert `--dry-run` fails with usage error on `import`, `edit`, `album create/add/remove`; committed fixture import exercises Live Photo + RAW+JPEG pairing and both dedup tiers; guardrail tests fail on their actual target error without `--dry-run`; `edit` rejects locked targets before commit and returns `before`/`after`. |
| **4** (Encode-only models, dead fields, Shared Album `owner` & edited role) | `PhotosQueryOrderingTests.swift`, `PhotosStage1AcceptanceTests.swift`, `PhotosDecodersUnitTests.swift` | Assert JSON ordering and encoding directly; `commentCount`/`likeCount`/`localPath` absent; `ZDATASTORESUBTYPE = 2` maps to `"edited"`; `albums --view summary` includes `owner`; `albums --view full` includes `participants` with `name`, `email`, `phone`, `role`, `isCurrentUser`. |
| **5** (Export receipt & native resource APIs) | `PhotosExportUnitTests.swift`, `PhotosExportReviewTests.swift`, `PhotosStage2ExportAcceptanceTests.swift` | Assert `PhotoExportReceipt` JSON omits `downloadedFromCloud`; local/offloaded export error mapping and atomic publish stay intact. *(Live `PHAssetResource.filename` / `.contentType` behavior verified in Verification Plan.)* |
| **6** (`PhotoEditPatch`, narrow readback, `--title` removed) | `PhotosWritesUnitTests.swift`, `PhotosBatchEditTests.swift`, `CLIContractPhotosAcceptanceTests.swift` | Assert flag-based and `--jsonl` edits build per-asset `PhotoEditPatch` (preserving `"Input line N"` errors); concurrent change to an untouched field passes readback; mismatch on a requested field throws `uncertain_write`; `--title` is rejected by `ArgumentParser`. |
| **7** (System Photo Library availability check without SQLite sampling) | `PhotosLibraryBridgeTests.swift`, `PhotosStage2ExportAcceptanceTests.swift`, `PhotosStage2WritesAcceptanceTests.swift` | Assert `requirePhotoKitSystemLibrary` checks authorization, canonical `systemLibrary` path, and `verifySystemLibraryAvailable()` without invoking SQLite sampling. |
| **8** (`PhotosScoreCommand` canonical receipt decode) | `PhotosScoreAcceptanceTests.swift`, `PhotosScoreBatchTests.swift` | Assert `photos score` decodes `PhotoExportReceipt` cleanly and keeps abort-on-export-failure behavior. |
| **9** (Docs, schemas, inverted token tests, release build) | `PhotosAuditDocsAcceptanceTests.swift`, `PhotosStage3SkillAndDocsAcceptanceTests.swift`, *(conditional `CobbleSchemaContractTests`)* | Assert removed tokens (`duplicates`, `--export-crops`, `--search-root`, `--dry-run`) are absent from `skills/photos/SKILL.md`, `README.md`, and `--help`; schemas (if present) match pruned models. |

### Verification Plan

- **Compilation & Release Build:** `swift build` (zero errors, zero new warnings), `swift test -c release` (verifies release-configuration compilation and test execution), and release install via `scripts/install-macos.sh --no-link-skills`.
- **Static Analysis & Linting:** `swiftlint lint --strict` (zero errors, zero warnings).
- **Removed-Symbol & Scope Grep Gate:** Confirm zero matches in `Sources/` and `Tests/` for `spotlightLibraryPaths`, `subprocessRunner`, `totalReclaimableBytes`, `PhotosFaceCrop`, `exportPeopleCrops`, `PhotoDuplicateGroup`, `isLocallyAvailable`, `memberAssetIds`, `isCloudShared`, `PhotoEngineAssetMutation`, `PhotosEditRequest`, `downloadedFromCloud`, `verifySystemLibraryBridge`, `verifySQLite`, `sampledAssetIDs`, and `PhotoKitWriteDriver`, and confirm `git diff --stat origin/main...HEAD -- Sources/SmithSQLite/` is empty.
- **Unit & Acceptance Tests:** `swift test` across `CobblePhotosTests`, `CobbleSemanticIndexTests`, `CobbleMLModelsTests`, `SmithCoreTests`, and (if still present on `origin/main`) `CobbleSchemaContractTests`.
- **Live macOS Verification (against the signed `Cobblesmith.app` Permission Host using a labelled disposable `[TEST - CobblePhotos Pruning]` Album containing synthetic test Media Assets):**
  1. `cobble photos libraries` → exits `0`, returns **System Photo Library** with `isSystemLibrary: true` and `sources` without `"spotlight"`; `cobble photos libraries --search-root /tmp` exits `64` / usage error.
  2. `cobble photos duplicates` and `cobble photos people --export-crops /tmp` → exit with usage error; `cobble photos people --unnamed-only --samples 3 --limit 5` exits `0` with `sampleAssetIds` and no `exportedCrops`/`skippedDuplicates`.
  3. `cobble photos albums` → exits `0`, Shared **Albums** retain `owner` in summary view; `cobble photos albums --view full` includes `participants` with `name`, `email`, `phone`, and `role`.
  4. `cobble photos get <edited-test-id>` → exits `0`, edited resource entry reports `"role": "edited"`.
  5. `cobble photos export <edited-test-id> --out <dir> --variant current|original|preview` → exits `0`, receipts omit `downloadedFromCloud`, `current` exports the cropped render (visually confirmed), `original` exports the untouched original (visually confirmed), and `PHAssetResource.filename` names each exported file cleanly.
  6. `cobble photos edit <test-id> --caption "..." --add-keyword "..."` → exits `0`, returns `before`/`after` receipt with no `dryRun`; `cobble photos edit <test-id> --dry-run` and `--title foo` exit with usage error.
  7. `cobble photos score --since 30d --limit 40 --labels "a photo of a dog,a photo of food"` → exits `0`, returns **Label Scores** cleanly across 2 warm batches.
