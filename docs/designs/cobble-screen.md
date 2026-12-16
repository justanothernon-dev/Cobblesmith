# Native Window Screen Capture (`CobbleScreen`: `cobble screen`)

* **Author:** justanothernon-dev
* **Status:** Superseded by docs/architecture.md and PR #64 (pruned Screen display metadata and legacy helpers).
* **Date:** 2026-12-07

--------------------------------------------------------------------------------

## Overview

`CobbleScreen` adds native macOS window discovery, single-window still capture, `SmithVision` document/table/list/barcode extraction, bounded single-window video recording, and macOS 27 15-second rolling instant-replay clip buffering to `cobble` under `cobble screen`. Targeting the package's macOS 27.0 deployment floor (`Package.swift`), `CobbleScreen` builds solely on Apple's `ScreenCaptureKit`, `CoreGraphics`, `AVFoundation`, `ImageIO`, `UniformTypeIdentifiers`, and the shared `SmithVision` (`Vision.RecognizeDocumentsRequest`) module — adding no external SwiftPM dependencies, no `FoundationModels` or `PrivateCloudComputeLanguageModel` calls, no `SmithIdentity` or `PhoneNumberKit`, and no `CoreML.framework` or `Metal.framework` load commands on `cobble` or `Cobblesmith.app`.

Every `cobble screen` command runs inside the signed `Cobblesmith.app` **Permission Host** (`allowDirect: false`, `capabilityLevels: ["r"]`) so Screen Recording grants bind once to `Cobblesmith.app`. Out of the box, both unscoped owner terminals (no `COBBLE_SCOPE_TOKEN`, per [ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)) and `screen:r` **Scope Tokens** may inspect and capture any window on the Mac — including Apple apps — so debugging why an app workflow behaved unexpectedly works without friction. Operators who want to hide specific apps can add an optional bundle-ID deny list (`screen.excludeApps` in `~/.config/cobble/config.json`, empty `[]` by default) and/or mint an optional per-token bundle-ID allowlist in `ScopeDomainRule.accounts` (`screen:r:com.apple.Safari|com.apple.Terminal`), with the deny list always taking precedence.

### Terminology and Platform Conventions

This specification uses existing terms from [GLOSSARY.md](../../GLOSSARY.md) (**Permission Host**, **Scope Token**, **Shipped Skill**) and adds a `## Screen` section to `GLOSSARY.md` in Slice 1 (matching `GLOSSARY.md`'s `_Avoid_:` entry format when committed):

* **Capture Target**: One macOS window identified by its `CGWindowID` (`<windowId>`) selected for a **Screen Snapshot**, **Window Recording**, or **Replay Buffer**. (*Avoid*: Display, full screen)
* **Screen Snapshot**: A single `jpeg` or `png` still image rendered from one **Capture Target** via `SCScreenshotManager` and published atomically to disk. (*Avoid*: Frame dump, screen grab)
* **Window Recording**: A bounded (`1...30 s`) `.mp4` or `.mov` video of one **Capture Target** produced by `SCRecordingOutput`, with optional owner-only system audio and no microphone capture. (*Avoid*: Screen cast, display video)
* **Replay Buffer**: A rolling `SCClipBufferingOutput` session (macOS 27+, up to `15 s`) held by the **Permission Host** for one **Capture Target** that buffers recent frames in memory and exports the most recent `1...15` seconds on demand without stopping the buffer. (*Avoid*: Live stream, continuous recording)

Platform terms referenced from `SmithCore` and [ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md) / [ADR 0012](../adr/0012-slim-single-json-output-contract.md):

* **`DomainDescriptor` and `CommandRoute` fields:** `DomainDescriptor.allowDirect: false` forces execution inside `Cobblesmith.app` and rejects `--direct` (`direct_not_allowed`, exit `4`). `CommandRoute.allowsAccountScopedEnumeration = true` lets the domain handler enforce optional bundle-ID allowlists stored in `ScopeDomainRule.accounts` (case-insensitive, minted as `screen:r:com.apple.Safari|com.apple.Terminal`) without requiring an `--account` CLI flag.
* **Output and exit contract:** Every `cobble screen` command returns a `SmithPage` rendered by `SmithRenderer` as one valid JSON document on `stdout` (empty `stderr`), following ADR 0012's missing-key rule (omit default-false booleans and empty arrays; preserve explicit meaningful `false`). Exit codes: `0` success, `2` usage or validation error, `3` target not found, `4` TCC, Scope Token, signing, or path-guard refusal, `5` runtime, capture, or state failure.

## The Problem

People and coding agents debugging macOS apps, checking why an Apple app automation misbehaved, or reproducing transient UI bugs currently have no structured window-capture workflow in `cobble`:

1. **No lightweight opt-in app exclusion control.** Some users want unrestricted capture across Apple and third-party apps for debugging, while still being able to exclude sensitive apps (such as password managers or specific private apps) via configuration or narrow a specific **Scope Token** to chosen bundle IDs.
2. **macOS Screen Recording consent and periodic re-consent dialogs can block unattended runs.** `CGPreflightScreenCaptureAccess()` returns only a boolean, macOS can require restarting the running host after a new grant is toggled in System Settings, and macOS 26/27 periodic screen-capture re-consent prompts can stall `ScreenCaptureKit` calls indefinitely unless bounded by a deadline.
3. **Generative vision inside a capture tool adds latency and guardrail refusals.** Calling `FoundationModels` inside a screen capture tool adds multi-second inference latency and guardrail refusals, whereas calling coding agents inspect capped JPEG/PNG **Screen Snapshots** directly and invoke `SmithVision` (`Vision.RecognizeDocumentsRequest`) when structured tables, lists, text, or barcodes are needed.
4. **Long recordings and microphone capture risk host lockouts and unintended eavesdropping.** A multi-minute recording inside the shared **Permission Host** outlasts `PermissionHostServer`'s `15 s` stop-drain window (leaving other domains facing `permission_host_busy`), and enabling `captureMicrophone` would pull room audio under a separate Microphone TCC grant.

## Goals

* **Hosted-only window capture with safe permission diagnostics:** Execute all `cobble screen` commands inside `Cobblesmith.app` (`allowDirect: false`, `capabilityLevels: ["r"]`), report `permissions.screenRecording` passively in `cobble doctor` without breaking `ok: true` for installs that never use Screen Recording, and guide users to run `cobble stop-host` after toggling Screen Recording in System Settings.
* **Simple opt-in deny list + optional per-token bundle-ID allowlist:** Allow any window by default (zero hardcoded app blocklist and zero `ScopePolicy` protocol changes in Slice 1); support an optional `screen.excludeApps` bundle-ID deny list in `~/.config/cobble/config.json` (default `[]`, matching `CobbleRemindersConfig.excludeLists`) and optional per-token `ScopeDomainRule.accounts` bundle-ID allowlists (`screen:r:bundle1|bundle2`), hiding excluded windows from `windows` and returning `window_not_found` (exit `3`) on direct `<windowId>` requests.
* **Slice 1 — Window discovery, single-window Screen Snapshots, and `SmithVision` extraction:**
  * Ship `cobble screen windows` (`--app` filter, `--include-offscreen`, `--limit`, `--view summary|full`) and `cobble screen capture <windowId>` (shadow-free and cursor-hidden defaults, `--crop`, `--max-dimension`, `--include-child-windows`, `jpeg|png` via `ImageIO`, published atomically via `SmithPathSafety` + `SmithPublishedFile`).
  * Support `--extract-document` (`SmithVision` extraction executed *before* publishing so extraction failures leave zero orphan files) and `--wrap-untrusted` (`SmithContentFence`).
  * Bound `ScreenCaptureKit` calls with `SmithCore.AsyncTimeout`, tearing down late successes on timeout.
* **Slice 2 — Bounded single-window video recording and macOS 27 15-second Replay Buffer:**
  * Ship `cobble screen record <windowId> --duration <1...30> --out <path>` (`mp4|mov`, optional owner-only `--audio` gated on Pre-Slice-2 live isolation verification, `captureMicrophone` always `false`, deleting temp files on caller disconnect).
  * Ship `cobble screen buffer start|status|export|stop` backed by `ScreenWarmService` (`SCClipBufferingOutput`, `1...15 s` non-interrupting clip export, token-bound ownership, host idle-timer protection while active, and `lastTerminationReason` reporting).
* **Zero new SwiftPM dependencies and verified binary boundaries:** Keep `CobbleScreen` at `dependencies: ["SmithCore", "SmithVision"]` with zero `CoreML.framework`, `Metal.framework`, `SmithIdentity`, or `PhoneNumberKit` linkage, Draft 2020-12 `cobble schema` definitions for all commands, and `skills/screen/SKILL.md`.

## Non-Goals

* **Hardcoded Apple-app blocklist or cross-domain `grantedDomains` enforcement:** Excluded by owner choice to avoid unnecessary guardrails out of the box; opt-in `screen.excludeApps` and optional `ScopeDomainRule.accounts` allowlists handle exclusions cleanly.
* **Generative vision (`FoundationModels` / `SystemLanguageModel` / `PrivateCloudComputeLanguageModel`) inside `CobbleScreen`:** Excluded; calling agents inspect images directly or use `SmithVision`.
* **Full-display multi-app capture or `--app` as a direct `capture`/`record`/`buffer` target:** Excluded; callers discover a `<windowId>` via `cobble screen windows --app <filter>` and pass `<windowId>` explicitly.
* **Microphone capture (`SCStreamOutputTypeMicrophone` / `captureMicrophone = true`):** Excluded; `CobbleScreen` never requests Microphone TCC.
* **HEIC still output (`heic`):** Excluded in favor of `jpeg|png` for broad vision-model compatibility.
* **Automatic Permission Host shutdown inside `cobble authorize`:** Excluded because `CGRequestScreenCaptureAccess()` returns before the user toggles System Settings and auto-stopping tears down other agents' warm host state; remediations instruct running `cobble stop-host`.
* **Interactive UI automation or `SCContentSharingPicker` GUI prompts:** Excluded; `CobbleScreen` is read-only (`capabilityLevels: ["r"]`).

## Prerequisites and Live Verification Evidence

### Merge-Gate Prerequisites

1. **Standalone `SmithPathSafety` / `SmithPublishedFile` consolidation PR in `SmithCore`** (referenced in [cobble-notes.md](./cobble-notes.md)): required for atomic safe publishing in Slice 1 (`capture`) and Slice 2 (`record`, `buffer export`).
2. **`SmithVision` (`Sources/SmithVision/`) and `SmithContentFence` (`Sources/SmithCore/SmithContentFence.swift`)** (from [cobble-notes.md](./cobble-notes.md) Slice 1): required by Slice 1 `capture --extract-document` and `--wrap-untrusted`.
3. **`SmithCore.AsyncTimeout` (`Sources/SmithCore/AsyncTimeout.swift`)** (promoted from `CobbleReminders` in [cobble-maps.md](./cobble-maps.md) Slice 1 — if `CobbleScreen` merges ahead of `CobbleMaps`, `CobbleScreen` Slice 1 performs that promotion directly so there is one owner).

### Live macOS 27 SDK and Runtime Verification Table (Checked 2026-12-07)

| Fact | Verification Method | Status | Observed Result |
| --- | --- | --- | --- |
| `ScreenCaptureKit` + `ImageIO` dynamic linkage | `swiftc -target arm64-apple-macosx27.0` probe + `otool -L` | **Verified** | Probe links `ScreenCaptureKit`, `CoreGraphics`, `AVFoundation`, `UniformTypeIdentifiers` (plus `ImageIO` for encoding) with no `CoreML.framework` and no `Metal.framework` load commands (full `cobble` check runs via `BinaryFrameworkLinkageTests`) |
| `SCScreenshotConfiguration` & `SCScreenshotManager` | Inspected macOS 27.2 `SCScreenshotManager.h` + `swiftc` compile probe | **Verified** | Confirmed `showsCursor`, `ignoreShadows`, `includeChildWindows`, `sourceRect`, `width`, `height`, `captureScreenshot(contentFilter:configuration:)` -> `out.sdrImage` (`CGImage?`). Confirmed SDK bug: `@property(nonatomic, assign) UTType *contentType` imports as `unowned(unsafe)` in Swift — avoided by leaving `fileURL = nil` and `contentType` unset and encoding `out.sdrImage` via `ImageIO` |
| `SCRecordingOutput` & `SCStreamConfiguration` | Inspected `SCRecordingOutput.h`, `SCStream.h` + `swiftc` compile probe | **Verified** | Confirmed `SCRecordingOutputConfiguration` (`outputURL`, `outputFileType: .mp4/.mov`), non-optional `delegate`, `stream.addRecordingOutput(_:)`, `capturesAudio`, and `captureMicrophone = false` |
| macOS 27 `SCClipBufferingOutput` | Inspected `SCClipBufferingOutput.h` + `swiftc` compile probe | **Verified** | Available `macos(27.0)`; `init(delegate:)`, `stream.addClipBufferingOutput(_:)`, `async throws exportClip(to:duration:)` (max `15.0 s`, non-interrupting ongoing buffer; returns all available footage if buffer is younger than `duration`) |
| `SCError.h` macOS 27 error codes | Inspected `SCError.h` | **Verified** | Confirmed `-3801` `userDeclined`, `-3803` `missingEntitlements`, `-3813`..`-3815` missing source, `-3817` `userStopped`, `-3818` `failedToStartAudioCapture`, `-3821` `systemStoppedStream`, `-3822` `insufficientStorage` (macOS 27), `-3823` `notSupported` |
| `CGPreflightScreenCaptureAccess()` passive probe | Compiled & executed live probe on macOS 27.2.1 | **Verified** | Returned `false` passively without popping a GUI dialog |
| Signed `Cobblesmith.app` live capture, periodic re-consent, and single-window `--audio` isolation | **Pre-Slice-1 & Pre-Slice-2 Live Gates** on signed `Cobblesmith.app` | **Pending** | Must run before locking live smoke expectations; pass criteria and fallbacks defined in Detailed Implementation Plan §Live Gates |

## Critical User Journeys (CUJs)

### CUJ 1: Agent Captures an Open Window (Including an Apple App) and Extracts Structured Tables

* **Given**: `Cobblesmith.app` holds Screen Recording access; Safari (`com.apple.Safari`, window `8412`) and Apple Notes (`com.apple.Notes`, window `901`) are open; `screen.excludeApps` is unset (`[]`).
* **When**: An owner or `screen:r` agent runs `cobble screen windows --app Safari` and `cobble screen capture 8412 --out ./safari.jpg --extract-document --wrap-untrusted`, or captures window `901` (`Notes`) to debug an automation issue.
* **Then**: Both windows are visible and capturable; `capture` renders shadow-free without cursor (`<= 2048 px`), runs `SmithVision` extraction *before* publishing, wraps extracted strings with `SmithContentFence` (`<untrusted-screen-text>`), and publishes `./safari.jpg` (resolved against `callerCwd`) atomically via `SmithPublishedFile`.

### CUJ 2: Operator Excludes Sensitive Apps via `screen.excludeApps` or Narrows a Token via Bundle-ID Allowlist

* **Given**: `~/.config/cobble/config.json` sets `"screen": {"excludeApps": ["com.apple.Passwords", "com.agilebits.onepassword7"]}` (window `701` belongs to `com.apple.Passwords`), and a separate CI agent holds a **Scope Token** minted with `screen:r:com.apple.Safari|com.apple.Terminal`.
* **When**: Any caller runs `cobble screen windows` or `cobble screen capture 701 --out ./pw.jpg`; the CI agent attempts `cobble screen capture 901 --out ./notes.jpg` (`com.apple.Notes`).
* **Then**: `com.apple.Passwords` (window `701`) is omitted from `windows` and returns `window_not_found` (exit `3`) on `capture` for every caller (deny list always wins, even if listed in a token allowlist). The CI agent sees only Safari and Terminal and receives `window_not_found` (exit `3`) for window `901`.

### CUJ 3: Owner Records a Short Window Video and Uses the 15-Second Replay Buffer Across Turns

* **Given**: A caller wants to capture an intermittent UI glitch in `DemoApp` (window `412`).
* **When**: The caller runs `cobble screen record 412 --duration 8 --out ./demo.mp4` for a direct clip, or runs `cobble screen buffer start 412`, triggers the glitch in a subsequent step, runs `cobble screen buffer export --seconds 10 --out ./glitch.mp4`, and ends with `cobble screen buffer stop`.
* **Then**: `record` saves an 8-second `.mp4` atomically (`captureMicrophone == false`). `buffer export` saves up to the last 10 seconds to `./glitch.mp4` without stopping the buffer, prevents host idle-timeout from silently killing the active buffer, and `buffer stop` (or expiry / `cobble stop-host`) releases the `SCStream`.

### CUJ 4: Unattended Consent Timeout and Host Refresh After Enabling Screen Recording

* **Given**: `Cobblesmith.app` has no Screen Recording grant (or macOS 27 periodic re-consent is awaiting approval).
* **When**: An unattended agent runs `cobble screen capture 8412 --out ./w.jpg`; later the owner runs `cobble authorize`, enables Screen Recording in System Settings, and runs `cobble stop-host`.
* **Then**: The unattended capture fails within its bounded deadline (`screen_consent_required`, exit `4`, `missingPermission: "screen_recording"`, `retrySafe: true`) with remediation telling the user to enable Screen Recording in System Settings and run `cobble stop-host`. After `cobble stop-host`, the next `cobble screen` starts a fresh **Permission Host** that observes the active grant.

## Technical Plan (Architecture)

### 1. Component Boundaries and Data Flow

```text
Caller CLI (`cobble screen ...`)
  │  1. Refuses `--direct` (`allowDirect == false`); checks `screen:r` via `CommandScope.authorizeCaller`
  │     (routes set `allowsAccountScopedEnumeration = true` so bundle-ID allowlists validate in host)
  ▼
Unix Socket (`$HOME/.local/state/cobble/permission-host.sock`, mutual `LOCAL_PEERTOKEN`)
  ▼
`Cobblesmith.app` Permission Host (`.concurrent` lane)
  │
  ├── `ScreenAccessPolicy` (pure, case-insensitive bundle-ID matching)
  │     1. Deny list (`config.screen.excludeApps`, default `[]`): always blocks listed bundle IDs
  │        (omitted from `windows`; `window_not_found` exit `3` on direct `<windowId>`)
  │     2. Optional token allowlist (`scopeRule.accounts`, when non-empty): permits only listed
  │        bundle IDs (nil bundle ID fails closed when allowlist is active)
  │     3. Otherwise: permitted (zero hardcoded app blocklist)
  │
  ├── `ScreenService` (Slice 1 + Slice 2)
  │     ├── `ScreenCaptureBackend` (Slice 1) / `ScreenVideoBackend` (Slice 2) -> `LiveScreenCaptureBackend`
  │     ├── `ScreenImageEncoder` (`ImageIO` `jpeg|png`, aspect-preserving max-dimension cap)
  │     ├── `SmithVision` (`DocumentVisionExtractor`, opt-in `--extract-document`, runs BEFORE publish)
  │     │     + `SmithContentFence` (`--wrap-untrusted`, tag `"untrusted-screen-text"`)
  │     └── `SmithPathSafety` + `SmithPublishedFile` (atomic image/video/clip publish)
  │
  └── `ScreenWarmService` (Slice 2, `makeWarmService` + `hostHooks.onDispose` + `hasActiveBackgroundWork`)
        └── Holds at most 1 token-bound `SCStream` + `SCClipBufferingOutput` session with expiry timer
  ▼
`SmithRenderer` (`SmithCore`) -> Single JSON document on `stdout` (empty `stderr`)
```

### 2. Core Injection Seams

Slice 1 introduces `ScreenCaptureBackend` (no Slice 2 types); Slice 2 adds `ScreenVideoBackend` and `ScreenReplayHandle`:

```swift
// Slice 1: Sources/CobbleScreen/ScreenCaptureBackend.swift
public protocol ScreenCaptureBackend: Sendable {
    func preflightAccess() -> Bool
    func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot
    func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage
}

// Slice 2: Sources/CobbleScreen/ScreenVideoBackend.swift
public protocol ScreenVideoBackend: Sendable {
    func recordWindow(windowId: UInt32, options: ScreenRecordOptions,
                      tempURL: URL) async throws -> ScreenRecordingMetrics
    func startReplaySession(windowId: UInt32,
                            options: ScreenBufferStartOptions) async throws -> any ScreenReplayHandle
}

public protocol ScreenReplayHandle: Sendable {
    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics
    func stop() async
}
```

### 3. CLI Command Surface and Flag Specification

Every command runs on `.host` (`.concurrent`, `allowDirect: false`, `screen:r`, `CommandRoute.allowsAccountScopedEnumeration = true`) and renders `SmithPage` through `SmithRenderer.renderList`. Relative `--out` paths resolve against the caller's working directory via `WarmHostInvocation.resolvePath`; if `--out` has a recognized extension that conflicts with `--format` (for example `--format png --out shot.jpg`), flag validation throws `usage_error` (exit `2`).

| Subcommand | Default `--view` | Positional & Flags (Type, Default, Bounds, Rules) |
| --- | :---: | --- |
| `cobble screen windows` | `summary` | `--app <text>` (optional case-insensitive exact bundle ID or app-name substring filter); `--include-offscreen` (flag, default `false`); `--limit <n>` (`Int`, default `50`, `1...200`); `--view summary\|full` |
| `cobble screen capture <windowId>` | `summary` | `<windowId>` (required `UInt32` `CGWindowID`); `--out <path>` (required); `--format jpeg\|png` (default `jpeg`); `--max-dimension <px>` (`Int`, default `2048`, `256...4096`); `--crop <x,y,w,h>` (optional logical points relative to the window's frame origin `(0, 0)`, `x >= 0, y >= 0, w > 0, h > 0`, `x+w <= window.frame.width`, `y+h <= window.frame.height` — out-of-bounds throws `usage_error`, exit `2`); `--show-cursor` (default `false`); `--include-shadows` (default `false`); `--include-child-windows` (default `false`); `--extract-document` (default `false`); `--wrap-untrusted` (default `false`, requires `--extract-document`); `--overwrite` (default `false`); `--view summary\|full` |
| `cobble screen record <windowId>` | `summary` | `<windowId>` (required `UInt32`); `--out <path>` (required); `--duration <seconds>` (required `Double`, `1...30`); `--format mp4\|mov` (default `mp4`); `--fps <n>` (`Int`, default `30`, `1...60`); `--max-dimension <px>` (`Int`, default `1920`, `256...3840`); `--audio` (default `false`; **owner-only** — scoped callers get `scope_denied` exit `4`; enabled only if Pre-Slice-2 live gate verifies window audio isolation; `captureMicrophone` always `false`); `--show-cursor` / `--include-shadows` / `--include-child-windows` (all default `false`); `--overwrite` (default `false`) |
| `cobble screen buffer start <windowId>` | `summary` | `<windowId>` (required `UInt32`); `--audio` (default `false`; owner-only, same Pre-Slice-2 gate); `--fps <n>` (`Int`, default `30`, `1...60`); `--max-dimension <px>` (`Int`, default `1920`, `256...3840`); `--lifetime-seconds <n>` (`Int`, default `300`, `15...1800`, auto-stop limit); `--show-cursor` / `--include-shadows` / `--include-child-windows` (all default `false`) |
| `cobble screen buffer status` | `summary` | No flags. Returns `{"results":[]}` when no owned buffer is active (or includes 1 item with `lastTerminationReason` if the caller's last buffer ended unexpectedly), or 1 `ScreenBufferStatus` item for the caller's active buffer |
| `cobble screen buffer export` | `summary` | `--out <path>` (required `.mp4`); `--seconds <n>` (`Double`, default `15`, `1...15`; if buffer has fewer than `seconds` buffered, exports all available buffered footage and reports actual `durationSeconds`); `--session <uuid>` (optional ownership check); `--overwrite` (default `false`) |
| `cobble screen buffer stop` | `summary` | `--session <uuid>` (optional ownership check). Stops the caller's active buffer (owner may stop any buffer) and returns `[{"stopped":true,"wasRunning":...}]` |

### 4. Concrete JSON Examples (ADR 0012 Missing-Key Compliant)

`cobble screen windows --app Safari`:

```json
{"results":[
{"appName":"Safari","bundleId":"com.apple.Safari","displayId":1,"frame":{"height":900,"width":1440,"x":0,"y":25},"onScreen":true,"pid":4102,"title":"Documentation","windowId":8412}
]}
```

`cobble screen capture 8412 --out ./safari.jpg --extract-document --wrap-untrusted` (when invoked from `/tmp/work`, empty `barcodes`/`lists`/`tables` omitted per ADR 0012):

```json
{"results":[
{"appName":"Safari","bundleId":"com.apple.Safari","bytes":148210,"document":{"paragraphs":["<untrusted-screen-text>\nAPI Reference\n</untrusted-screen-text>"],"text":"<untrusted-screen-text>\nAPI Reference\n</untrusted-screen-text>"},"format":"jpeg","heightPx":1280,"path":"/tmp/work/safari.jpg","widthPx":2048,"windowId":8412}
]}
```

`cobble screen buffer export --seconds 10 --out ./glitch.mp4`:

```json
{"results":[
{"appName":"DemoApp","bundleId":"com.example.DemoApp","bytes":2148920,"durationSeconds":10,"format":"mp4","path":"/tmp/work/glitch.mp4","sessionId":"6D9A1B2E-41C3-4F55-9D1A-2B3C4D5E6F70","windowId":412}
]}
```

### 5. Error Code Contract (Sorted by Exit Code)

| Code | Exit | `retrySafe` | Trigger |
| --- | :---: | :---: | --- |
| `invalid_config` | `2` | `false` | Malformed `"screen"` config section or empty bundle ID in `screen.excludeApps` |
| `usage_error` | `2` | `false` | Invalid `<windowId>`, out-of-bounds `--crop`, out-of-range `--duration`/`--fps`/`--max-dimension`/`--seconds`/`--lifetime-seconds`, `--out` extension mismatching `--format`, `--wrap-untrusted` without `--extract-document` |
| `buffer_not_active` | `3` | `false` | `buffer export` called when caller has no active **Replay Buffer** (or `--session` does not match) |
| `window_not_found` | `3` | `false` | `<windowId>` does not exist, is offscreen/closed, is excluded by `screen.excludeApps` or outside a token's bundle-ID allowlist, or `SCStreamError` `-3813`..`-3815` |
| `destination_exists` | `4` | `false` | `--out` already exists and `--overwrite` was omitted |
| `direct_not_allowed` | `4` | `false` | `--direct` passed on any `cobble screen` leaf command (`allowDirect: false`) |
| `protected_output_path` | `4` | `false` | `--out` resolves inside a protected Apple container or across a symlink |
| `scope_denied` | `4` | `false` | `COBBLE_SCOPE_TOKEN` lacks `screen:r`, or a scoped caller passes owner-only `--audio` |
| `screen_consent_required` | `4` | `true` | `CGPreflightScreenCaptureAccess()` is false, `SCStreamError.userDeclined` (`-3801`), or `AsyncTimeout` deadline expired on `SCShareableContent` / `SCScreenshotManager` / `SCStream.startCapture` |
| `screen_signing_invalid` | `4` | `false` | `SCStreamError.missingEntitlements` (`-3803`) indicating broken bundle signature or missing entitlements |
| `audio_capture_failed` | `5` | `true` | `SCStreamError.failedToStartAudioCapture` (`-3818`) when `--audio` is enabled |
| `buffer_already_active` | `5` | `false` | `buffer start` called while a **Replay Buffer** is already active in the host (`buffer_busy` message when owned by another caller, leaking zero target info) |
| `capture_failed` | `5` | `true` | Fallback for unmapped `SCStreamError` codes or unexpected capture/export failures |
| `capture_interrupted` | `5` | `true` | Target window closed or system/user stopped stream mid-capture (`-3817`, `-3821`) |
| `insufficient_storage` | `5` | `false` | `SCStreamError.insufficientStorage` (`-3822`) during recording or clip export |
| `screen_capture_unsupported` | `5` | `false` | `SCStreamError.notSupported` (`-3823`) |
| `vision_extraction_failed` | `5` | `true` | `SmithVision` failed, rejected image size, or timed out (`5.0 s`) during `--extract-document` (fails before file publish) |

### 6. Security, Privacy, and Threat Model

| Threat | Mitigation |
| --- | --- |
| **Excluding sensitive apps (password managers, private apps)** | Operators add bundle IDs to `screen.excludeApps` in `~/.config/cobble/config.json` (default `[]`), which hides those windows from `windows` and returns `window_not_found` on direct `<windowId>` requests across all callers, and can further pin any untrusted **Scope Token** via `screen:r:com.apple.Safari\|com.apple.Terminal`. |
| **Broad `screen:r` visibility when `excludeApps` is empty** | Accepted trade-off chosen so debugging Apple and third-party apps works without upfront boilerplate; `skills/screen/SKILL.md` documents both `screen.excludeApps` and per-token bundle-ID allowlists. |
| **Cross-agent Replay Buffer hijacking or existence leaks** | `ScreenWarmService` binds each session to `ownerTokenDigest`; other scoped callers see empty `buffer status` and cannot `export` or `stop` it (unscoped owner may stop any session). |
| **Audio leakage or microphone capture** | `SCStreamConfiguration.captureMicrophone` is hardcoded `false` (unit-tested); `--audio` is owner-only and gated behind Pre-Slice-2 live single-window isolation verification. |
| **Host lockout during recordings or silent buffer loss** | `record --duration` is capped at `30 s` and cleans up its temp file on caller disconnect; `ScreenWarmService` reports active buffers via `hostHooks.hasActiveBackgroundWork` so idle timeout does not kill an active buffer before `lifetimeSeconds`, and retains `lastTerminationReason` if the window closes or the system interrupts it. |
| **Confused-deputy file writes & on-screen prompt injection** | All exports write to sibling temp files and publish via `SmithPathSafety` + `SmithPublishedFile`; `--extract-document` runs before publish and `--wrap-untrusted` delegates to `SmithContentFence.wrap(_:tag: "untrusted-screen-text")`. |

## Alternatives Considered

### Alternative A: Hardcoded 10-App Apple Blocklist (`grantedDomains`) or Mandatory Default-Deny Allowlist (`requiresScopedAccounts: true`)

* **Pros**: Blocks Apple apps (or all non-listed apps) automatically for scoped callers without editing `config.json`.
* **Cons**: A hardcoded Apple blocklist blocks debugging Apple apps unless extra grants are minted and forces adding `grantedDomains` to `PermissionHostRequestContext`; a mandatory allowlist forces re-minting tokens whenever a new app needs inspection.
* **Reason for Rejection**: An opt-in `screen.excludeApps` deny list (default `[]`) paired with optional `ScopeDomainRule.accounts` allowlists keeps initial usage frictionless while still giving operators exact opt-in exclusion and allowlist controls with zero `ScopePolicy` changes.

### Alternative B: Shell Out to `/usr/sbin/screencapture -l` or Use Legacy `CGWindowListCreateImage`

* **Pros**: Minimal Swift code for still images.
* **Cons**: `CGWindowListCreateImage` is deprecated on modern macOS; `/usr/sbin/screencapture` spawns a subprocess with no structured `SCStreamError` codes, no in-memory `CGImage` for pre-publish `SmithVision` extraction, and no macOS 27 `SCRecordingOutput` / `SCClipBufferingOutput` support.
* **Reason for Rejection**: Native `ScreenCaptureKit` unifies stills, recordings, and replay buffers behind one modern Apple framework.

### Alternative C: Run `ScreenCaptureKit` Outside `Cobblesmith.app` in a Separate Helper Process

* **Pros**: Isolates media/capture crashes from the shared **Permission Host** holding other Apple domains' Write Lanes.
* **Cons**: Forces users to grant and maintain Screen Recording TCC on a second signed app bundle and duplicates peer code-signing, socket lifecycle, and `cobble stop-host` management.
* **Reason for Rejection**: Keeping `CobbleScreen` inside `Cobblesmith.app` preserves one signed permission identity ([ADR 0004](../adr/0004-on-demand-permission-host-and-cli-contract.md)), while capping `record` to `30 s` and bounding deadlines limits blast radius.

### Alternative D: Include `FoundationModels` Vision Descriptions Inside `CobbleScreen`

* **Pros**: Returns a natural-language description alongside the image.
* **Cons**: Adds inference latency and Apple guardrail refusals when calling coding agents already read exported JPEG/PNG images directly and can use `SmithVision` for structured tables/text/barcodes.
* **Reason for Rejection**: Direct image export plus `SmithVision` keeps capture fast, predictable, and guardrail-free.

### Alternative E: Expose `cobble screen buffer` as a Long-Lived Streaming Command

* **Pros**: Ties buffer lifetime to one CLI process.
* **Cons**: Agents operating across discrete tool turns cannot easily trigger multiple on-demand clip exports from a single foreground streaming command without managing background jobs and IPC signals.
* **Reason for Rejection**: One-shot `buffer start|status|export|stop` commands on `ScreenWarmService` fit multi-turn agent workflows directly.

## Non-Functional Requirements

| Category | Requirement / Bound | Enforcement Point |
| --- | --- | --- |
| **Deployment Floor** | macOS 27.0 (`Package.swift` `.macOS("27.0")`); `SCScreenshotManager`, `SCRecordingOutput`, and `SCClipBufferingOutput` are all available on the package floor | `Package.swift`, `scripts/install-macos.sh` |
| **TCC & Passive Read Exception** | `allowDirect: false`; passive `doctor` uses `CGPreflightScreenCaptureAccess()` only (zero `SCShareableContent` calls). Explicit exception to `CODING_STANDARDS.md`'s passive-read rule: macOS 26/27 may display a system periodic re-consent prompt on `SCShareableContent`/`SCScreenshotManager` even when previously granted; `AsyncTimeout` bounds every call so unattended callers fail fast with `screen_consent_required` | `ScreenDomainDescriptor`, `LiveScreenCaptureBackend` |
| **Binary & Target Boundaries** | `CobbleScreen` depends solely on `SmithCore` and `SmithVision` (verified via `swift package describe` `target_dependencies` assertion); `cobble` links zero `CoreML.framework` and zero `Metal.framework` | `TargetGraphBoundaryTests`, `DomainIdentityMigrationAcceptanceTests`, `BinaryFrameworkLinkageTests` |
| **Deadlines** | `SCShareableContent` `5 s`; `SCScreenshotManager` `10 s`; `SCStream.startCapture` `10 s`; `SCRecordingOutput` finalization `10 s` after duration; `SCClipBufferingOutput.exportClip` `15 s`; `SmithVision` `5 s` — all via `SmithCore.AsyncTimeout` with late-success teardown | `LiveScreenCaptureBackend`, `SmithVision` |
| **Media & Resource Caps** | Stills: `--max-dimension 256...4096` (default `2048`), JPEG quality `0.85`; recording: `--duration 1...30 s`, `--fps 1...60` (default `30`), `--max-dimension 256...3840` (default `1920`); at most `1` active replay buffer (`15 s` clip window, `15...1800 s` lifetime, default `300 s`) | `ScreenOptionValidation`, `ScreenService`, `ScreenWarmService` |
| **Concurrency** | Swift 6 strict concurrency (`Sendable` facades and `ScreenWarmService` actor); zero locks held across `await` | Swift 6 compiler, SwiftLint |

## Risks & Mitigations

* **macOS 27 periodic re-consent dialogs (Impact: High):** Verified in the Pre-Slice-1 Live Gate; bounded `AsyncTimeout` prevents hangs and surfaces `screen_consent_required` (`retrySafe: true`).
* **Unexcluded sensitive windows under broad `screen:r` (Impact: High — see §6 Threat Model):** Documented trade-off of the opt-in deny-list model; `skills/screen/SKILL.md` guides operators to configure `screen.excludeApps` (e.g., password managers) and add per-token allowlists for untrusted agents.
* **Single-window `--audio` isolation behavior on macOS 27 (Impact: Medium):** Tested in the Pre-Slice-2 Live Gate; if live tests show cross-app audio bleed, `--audio` ships disabled (`screen_capture_unsupported`) while video recording and replay buffering still ship.
* **Window closed between `windows` and `capture`/`record` (Impact: Medium):** Validated against live `SCShareableContent` at capture start; mid-stream closure maps to `capture_interrupted` (exit `5`, `retrySafe: true`) and records `lastTerminationReason: "window_closed"` on active buffers.

## Additional Resources

* [ADR 0001: Domain routes and module layout](../adr/0001-domain-routes-and-module-layout.md)
* [ADR 0004: On-demand Permission Host and CLI contract](../adr/0004-on-demand-permission-host-and-cli-contract.md)
* [ADR 0006: Install and skill delivery](../adr/0006-install-and-skill-delivery.md)
* [ADR 0012: Slim single-JSON output contract](../adr/0012-slim-single-json-output-contract.md)
* [ADR 0013: Opt-in ML runtime outside Permission Host](../adr/0013-opt-in-ml-runtime-outside-permission-host.md)
* [Apple Notes Design (`SmithVision`, `SmithContentFence`, `SmithPathSafety`)](./cobble-notes.md)
* [Native Maps Design (`SmithCore.AsyncTimeout`)](./cobble-maps.md)
* [CODING_STANDARDS.md](../../CODING_STANDARDS.md) and [GLOSSARY.md](../../GLOSSARY.md)
* External references (checked 2026-12-07): macOS 27.2 SDK `ScreenCaptureKit.framework` headers (`SCScreenshotManager.h`, `SCRecordingOutput.h`, `SCClipBufferingOutput.h`, `SCStream.h`, `SCShareableContent.h`, `SCError.h`).

## Future Improvements

* **Scoped `--audio` once Apple guarantees per-window audio isolation:** Lift the owner-only restriction on `--audio` if live macOS 27+ testing confirms strict window-only audio isolation.
* **Multiple concurrent Replay Buffers:** Allow per-token buffer slots if multi-agent UI testing requires parallel replay streams.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

### Live Gates (Pass Criteria & Fallbacks)

* **Pre-Slice-1 Live Gate (signed `Cobblesmith.app`):** Run one signed-host smoke check on macOS 27 confirming (1) `CGPreflightScreenCaptureAccess()` returns passively without popping UI, (2) `SCScreenshotManager.captureScreenshot` returns a non-nil `sdrImage` for a single window, and (3) denied or timed-out consent returns `-3801` or expires within `5 s` -> `screen_consent_required`. *Fallback:* Document any non-console error mapping to `capture_failed` and keep unit tests green.
* **Pre-Slice-2 Live Gate (signed `Cobblesmith.app`):** Verify (1) `SCRecordingOutput` produces a playable `.mp4` within `3 s` + `<= 10 s` finalization, (2) `SCClipBufferingOutput.exportClip(to:duration:)` exports a playable `.mp4` without stopping the buffer, and (3) while audio plays in a second app, `capturesAudio = true` on a single-window filter captures zero audio from the second app. *Fallback:* If (3) fails, ship `record` and `buffer` video-only and return `screen_capture_unsupported` for `--audio`; if (2) fails, ship `record` only and defer `buffer`.

### Data Contracts, Config, and Service Signatures

```swift
// Sources/CobbleScreen/ScreenConfig.swift (Slice 1)
public struct CobbleScreenConfig: Codable, Sendable, Equatable {
    public static let `default` = CobbleScreenConfig()
    public let excludeApps: [String]                // case-insensitive bundle-ID deny list; default []
    public init(excludeApps: [String] = [])
    public init(from decoder: Decoder) throws       // decodeIfPresent defaulting to []
    public func validated(at configURL: URL) throws // rejects empty/whitespace-only entries with invalid_config
}

// Sources/CobbleScreen/ScreenModels.swift (Slice 1)
public struct ScreenRect: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
}

public struct ScreenDisplayInfo: Sendable, Equatable {
    public let displayId: UInt32
    public let frame: ScreenRect
}

public struct ScreenWindowInfo: Codable, Sendable, Equatable {
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let pid: Int32
    public let title: String?
    public let frame: ScreenRect
    public let onScreen: Bool
    public let displayId: UInt32
    // Full view only (nil in summary):
    public let windowLayer: Int?
    public let active: Bool?
}

public struct ScreenShareableSnapshot: Sendable, Equatable {
    public let windows: [ScreenWindowInfo]
    public let displays: [ScreenDisplayInfo]
}

public enum ScreenImageFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case jpeg, png
}

public struct ScreenCaptureRenderOptions: Sendable, Equatable {
    public let maxDimension: Int                    // 256...4096, default 2048
    public let crop: ScreenRect?
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool
}

public struct ScreenCaptureReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: ScreenImageFormat
    public let widthPx: Int
    public let heightPx: Int
    public let bytes: Int
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let displayId: UInt32?                   // full view only
    public let document: SmithRecognizedDocument?   // emitted when --extract-document
}

// Sources/CobbleScreen/ScreenAccessPolicy.swift (Slice 1)
public struct ScreenScopeContext: Sendable, Equatable {
    public let scopeRule: ScopeDomainRule?
    public let ownerTokenDigest: String?
    public var isOwner: Bool { scopeRule == nil }
}

public enum ScreenAccessPolicy {
    public static func isWindowPermitted(
        bundleId: String?,
        config: CobbleScreenConfig,
        scope: ScreenScopeContext
    ) -> Bool
    public static func filterWindows(
        _ windows: [ScreenWindowInfo],
        config: CobbleScreenConfig,
        scope: ScreenScopeContext
    ) -> [ScreenWindowInfo]
}

// Sources/CobbleScreen/ScreenService.swift (Slice 1 + Slice 2 extension)
public struct ScreenService: Sendable {
    public init(backend: any ScreenCaptureBackend = LiveScreenCaptureBackend(),
                visionExtractor: any DocumentVisionExtractor = LiveDocumentVisionExtractor(),
                homeDirectoryURL: URL = SmithPaths.homeDirectoryURL())
    public func listWindows(appFilter: String?, includeOffscreen: Bool, limit: Int,
                            view: OutputView, config: CobbleScreenConfig,
                            scope: ScreenScopeContext) async throws -> SmithPage<EmptyOutcomeExtras, ScreenWindowInfo>
    public func captureWindow(windowId: UInt32, outPath: String, format: ScreenImageFormat,
                              options: ScreenCaptureRenderOptions, extractDocument: Bool,
                              wrapUntrusted: Bool, overwrite: Bool, view: OutputView,
                              config: CobbleScreenConfig,
                              scope: ScreenScopeContext) async throws -> SmithPage<EmptyOutcomeExtras, ScreenCaptureReceipt>
}

// Sources/CobbleScreen/ScreenVideoModels.swift & ScreenWarmService.swift (Slice 2)
public enum ScreenVideoFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case mp4, mov
}

public struct ScreenRecordOptions: Sendable, Equatable {
    public let durationSeconds: Double              // 1...30
    public let format: ScreenVideoFormat
    public let fps: Int                             // 1...60, default 30
    public let maxDimension: Int                    // 256...3840, default 1920
    public let audio: Bool                          // owner-only; mic always false
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool
}

public struct ScreenBufferStartOptions: Sendable, Equatable {
    public let fps: Int
    public let maxDimension: Int
    public let audio: Bool
    public let lifetimeSeconds: Int                 // 15...1800, default 300
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool
}

public struct ScreenRecordingMetrics: Sendable, Equatable {
    public let durationSeconds: Double
    public let bytes: Int
}

public struct ScreenRecordingReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: ScreenVideoFormat
    public let durationSeconds: Double
    public let bytes: Int
    public let audio: Bool?                         // omitted when false
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let sessionId: String?                   // buffer export only
}

public struct ScreenBufferStatus: Codable, Sendable, Equatable {
    public let sessionId: String?
    public let windowId: UInt32?
    public let appName: String?
    public let bundleId: String?
    public let audio: Bool?
    public let maxClipSeconds: Int?                 // 15 when active
    public let startedAt: Date?
    public let expiresAt: Date?
    public let lastTerminationReason: String?       // "expired" | "window_closed" | "system_stopped"
}

public struct ScreenBufferStopReceipt: Codable, Sendable, Equatable {
    public let stopped: Bool
    public let wasRunning: Bool
}

public actor ScreenWarmService {
    public init(videoBackend: any ScreenVideoBackend = LiveScreenVideoBackend(),
                captureBackend: any ScreenCaptureBackend = LiveScreenCaptureBackend(),
                homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
                now: @escaping @Sendable () -> Date = Date.init)
    public func hasActiveSession() -> Bool
    public func start(windowId: UInt32, options: ScreenBufferStartOptions,
                      config: CobbleScreenConfig, scope: ScreenScopeContext) async throws -> ScreenBufferStatus
    public func status(scope: ScreenScopeContext) -> ScreenBufferStatus?
    public func exportClip(outPath: String, seconds: Double, sessionId: String?,
                           overwrite: Bool, config: CobbleScreenConfig,
                           scope: ScreenScopeContext) async throws -> ScreenRecordingReceipt
    public func stop(sessionId: String?, scope: ScreenScopeContext) async throws -> ScreenBufferStopReceipt
    public func dispose() async
}
```

Flag validation lives in `Sources/CobbleScreen/ScreenOptionValidation.swift` (called before any `ScreenCaptureKit` call).

--------------------------------------------------------------------------------

### Slice 1: `CobbleScreen` Target, Opt-In `excludeApps` Deny List, Window Discovery, Still Capture, and `SmithVision` Extraction

#### 1. `GLOSSARY.md` *(Modify)*

* **Type / Scope**: Domain glossary.
* **Proposed Changes**: Append a `## Screen` section defining **Capture Target**, **Screen Snapshot**, **Window Recording**, and **Replay Buffer** using `GLOSSARY.md`'s `_Avoid_:` format.

#### 2. `Package.swift` *(Modify)*

* **Type / Scope**: SwiftPM manifest.
* **Proposed Changes**: Add `.target(name: "CobbleScreen", dependencies: ["SmithCore", "SmithVision"], linkerSettings: [.linkedFramework("ScreenCaptureKit"), .linkedFramework("CoreGraphics"), .linkedFramework("AVFoundation"), .linkedFramework("ImageIO"), .linkedFramework("UniformTypeIdentifiers")], plugins: lint)`, `.library(name: "CobbleScreen", targets: ["CobbleScreen"])`, add `"CobbleScreen"` to `cobble` and `CobbleSchemaContractTests`, and add `.testTarget(name: "CobbleScreenTests", dependencies: ["CobbleScreen", "SmithCore", "SmithVision", "SmithTestSupport"], plugins: lint)`. *(If `Sources/SmithCore/AsyncTimeout.swift` has not yet landed from `CobbleMaps` Slice 1, also promote `Sources/CobbleReminders/Writes/Public/AsyncTimeout.swift` into `Sources/SmithCore/AsyncTimeout.swift` as `public` and update `CobbleReminders` call sites.)*

#### 3. `Sources/CobbleScreen/ScreenConfig.swift` *(Create)*, `Sources/CobbleScreen/ScreenModels.swift` *(Create)*, `Sources/CobbleScreen/ScreenOptionValidation.swift` *(Create)*, `Sources/CobbleScreen/ScreenAccessPolicy.swift` *(Create)*, and `Sources/CobbleScreen/ScreenErrorTranslator.swift` *(Create)*

* **Type / Scope**: Config, DTOs, flag validation, deny-list/allowlist policy, and `SCStreamError` mapping.
* **Proposed Changes**: Implement `CobbleScreenConfig` (`excludeApps: [String]`, default `[]`, rejecting empty entries with `invalid_config`), Slice 1 DTOs, `--crop`/`--max-dimension`/`--format` extension validator, `ScreenAccessPolicy` (case-insensitive `excludeApps` deny list always wins; optional `scopeRule.accounts` allowlist enforced when non-empty; otherwise permitted), and pure `ScreenErrorTranslator.translate(_:)` mapping `-3801`, `-3803`, `-3813`..`-3815`, `-3817`, `-3818`, `-3821`, `-3822`, `-3823`, and unknown fallback `capture_failed`.

#### 4. `Sources/CobbleScreen/ScreenDomainDescriptor.swift` *(Create)*, `Sources/CobbleScreen/ScreenCaptureBackend.swift` *(Create)*, `Sources/CobbleScreen/ScreenImageEncoder.swift` *(Create)*, and `Sources/CobbleScreen/ScreenService.swift` *(Create)*

* **Type / Scope**: Domain registration, `ScreenCaptureKit` still backend, `ImageIO` encoder, and Slice 1 facade.
* **Proposed Changes**:
  * `ScreenDomainDescriptor`: `id: "screen"`, `capabilityLevels: ["r"]`, `allowDirect: false`, `requiresScopedAccounts: false`; `validateConfig` decodes and validates `CobbleScreenConfig`; `inspectPermissions` probes `CGPreflightScreenCaptureAccess()` (behind injectable live/fixture closure, matching Photos/Reminders without modifying `SystemEnvironment`), emitting `DomainPermissionProbe(key: "screenRecording", status: granted ? "granted" : "not_determined", isHealthy: true, manualAuthorizeSteps: granted ? [] : ["Enable Cobblesmith.app in System Settings > Privacy & Security > Screen & System Audio Recording, then run cobble stop-host."])`; `authorizePermissions` calls `CGRequestScreenCaptureAccess()` when `!granted` and emits `DomainAuthorizeOutcome(promptedKey: "screenRecordingPrompted", wasPrompted: !granted)`.
  * `LiveScreenCaptureBackend`: preflight check, `SCShareableContent` (`5 s` `AsyncTimeout`), `SCScreenshotManager.captureScreenshot` (`10 s` `AsyncTimeout`, capturing `out.sdrImage` without setting `contentType`/`fileURL`).
  * `ScreenImageEncoder`: aspect-preserving `--max-dimension` resize via `CGContext` and `jpeg` (`0.85`) / `png` encode via `ImageIO`.
  * `ScreenService`: `listWindows` and `captureWindow` (returning `window_not_found` for excluded/unlisted windows, running `SmithVision` extraction + `SmithContentFence` *before* `SmithPathSafety` + `SmithPublishedFile` atomic publish).

#### 5. `Sources/cobble/ScreenCommand.swift` *(Create)*, `Sources/cobble/Cobble.swift` *(Modify)*, `Sources/cobble/DoctorAuthorizeCommands.swift` *(Modify)*, `Sources/cobble/SchemaDescriptors+Screen.swift` *(Create)*, and `Sources/cobble/SchemaDescriptors.swift` *(Modify)*

* **Type / Scope**: Slice 1 CLI (`windows`, `capture`), `Authorize` abstract update, and Draft 2020-12 schemas.
* **Proposed Changes**: Implement `ScreenCLI`, `ScreenWindows`, and `ScreenCapture` (`.host`, `allowsAccountScopedEnumeration = true`, resolving `--out` via `WarmHostInvocation.resolvePath`, loading `CobbleScreenConfig` from `host.context.config`); register `CobbleScreenDomain` and `ScreenCLI.self` in `Cobble.swift`; add "Screen Recording" to `Authorize.configuration.abstract`; add Draft 2020-12 schemas for `screen.windows`, `screen.capture`, and `"screen"` config section (`excludeApps`), registering `screenTargets` in `SchemaCatalog.allTargets`.

#### 6. `Tests/SmithIdentityTests/DomainIdentityMigrationAcceptanceTests.swift` *(Modify)*, `Tests/CobbleMLBoundaryTests/TargetGraphBoundaryTests.swift` *(Modify)*, `Tests/CobbleScreenTests/FakeScreenCaptureBackend.swift` *(Create)*, `Tests/CobbleScreenTests/ScreenSlice1Tests.swift` *(Create)*, and `Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift` *(Modify)*

* **Type / Scope**: Slice 1 unit, access-policy, boundary, and schema tests.
* **Proposed Changes**:
  * `DomainIdentityMigrationAcceptanceTests.swift`: add `"CobbleScreen"` to `isolatedTargets` and `"Sources/CobbleScreen"` to `isolatedDirs`.
  * `TargetGraphBoundaryTests.swift`: add `"CobbleScreen"` to `zeroMLRoots` and add an explicit `target_dependencies` assertion confirming `CobbleScreen` depends solely on `["SmithCore", "SmithVision"]`.
  * `FakeScreenCaptureBackend.swift` + `ScreenSlice1Tests.swift`: deterministic fixtures covering default empty `excludeApps` (owner and `screen:r` capturing Safari and Apple Notes), configured `excludeApps` hiding matching bundle IDs case-insensitively and overriding a token allowlist (`window_not_found` exit `3`), optional `scopeRule.accounts` allowlist (`window_not_found` outside list, nil-bundle fail-closed under allowlist), malformed `excludeApps` (`invalid_config`), `--app` filter on `windows`, `--crop` out-of-bounds + `--format`/extension mismatch -> `usage_error`, every `SCStreamError` code in `ScreenErrorTranslator`, expired deadline -> `screen_consent_required`, `--extract-document` running before publish (failing extraction leaves no file on disk), `--wrap-untrusted` escaping `&`/`<`/`>`, `SmithPublishedFile` protected-path/overwrite refusal, and CLI subprocess test verifying `cobble screen windows --direct` exits `4` (`direct_not_allowed`).
  * `SchemaContractTests+Cases.swift`: add fixture validation for `screen.windows`, `screen.capture`, and `config` (`screen.excludeApps`).

--------------------------------------------------------------------------------

### Slice 2: Bounded Window Recording (`SCRecordingOutput`), macOS 27 Replay Buffer (`SCClipBufferingOutput`), ADRs, and Shipped Skill

#### 7. `Sources/SmithCore/DomainDescriptor.swift` *(Modify)*, `Sources/SmithCore/PermissionHostWireProtocol.swift` *(Modify)*, and `Sources/SmithCore/PermissionHostServer.swift` *(Modify)*

* **Type / Scope**: Token digest on request context and host idle-timer hook for active warm background sessions.
* **Proposed Changes**: Add `public let scopeTokenDigest: String?` (explicit `public init` defaulting to `nil`) to `PermissionHostRequestContext`, populated in `PermissionHostServer` via `request.scopeToken.map(ScopeToken.sha256Hex)`; add optional `public var hasActiveBackgroundWork: (@Sendable (_ warmService: (any Sendable)?) -> Bool)?` to `DomainHostHooks` (default `nil`) and check it in `PermissionHostServer.armIdle()` so an active **Replay Buffer** is not silently terminated by the host's idle timeout before `lifetimeSeconds`.

#### 8. `Sources/CobbleScreen/ScreenVideoModels.swift` *(Create)*, `Sources/CobbleScreen/ScreenVideoBackend.swift` *(Create)*, `Sources/CobbleScreen/ScreenWarmService.swift` *(Create)*, `Sources/CobbleScreen/ScreenService+Video.swift` *(Create)*, and `Sources/CobbleScreen/ScreenDomainDescriptor.swift` *(Modify — created in Slice 1)*

* **Type / Scope**: Video recording backend, token-bound Replay Buffer actor, and warm-service hooks.
* **Proposed Changes**: Implement `LiveScreenVideoBackend` (`SCRecordingOutput` bounded `1...30 s` + `10 s` finalization timeout, `captureMicrophone = false`, owner-only `--audio`, deleting temp file on task cancellation/disconnect; `SCStream` + `SCClipBufferingOutput` with `15 s` export timeout and `AsyncTimeout` teardown of late `startCapture`); implement `ScreenWarmService` actor (`ownerTokenDigest` binding, `lifetimeSeconds` expiry task, `lastTerminationReason` retention, `dispose()`); wire `makeWarmService`, `hostHooks.onDispose`, and `hostHooks.hasActiveBackgroundWork` in `ScreenDomainDescriptor.swift`.

#### 9. `Sources/cobble/ScreenVideoCommands.swift` *(Create)*, `Sources/cobble/ScreenCommand.swift` *(Modify — created in Slice 1)*, and `Sources/cobble/SchemaDescriptors+Screen.swift` *(Modify — created in Slice 1)*

* **Type / Scope**: Slice 2 CLI (`record`, `buffer start|status|export|stop`) and Draft 2020-12 schemas.
* **Proposed Changes**: Wire `ScreenRecord` and `ScreenBuffer` (`start`, `status`, `export`, `stop`) under `ScreenCLI` (`.host`, `allowsAccountScopedEnumeration = true`, resolving `ScreenWarmService` via `host?.service(ScreenWarmService.self, of: CobbleScreenDomain.descriptor)`); register Draft 2020-12 schemas for `screen.record`, `screen.buffer.start`, `screen.buffer.status`, `screen.buffer.export`, and `screen.buffer.stop` in `SchemaCatalog.allTargets`.

#### 10. `docs/adr/0001-domain-routes-and-module-layout.md` *(Modify)*, `docs/adr/0004-on-demand-permission-host-and-cli-contract.md` *(Modify)*, `docs/adr/0006-install-and-skill-delivery.md` *(Modify)*, `skills/screen/SKILL.md` *(Create)*, `README.md` *(Modify)*, `AGENTS.md` *(Modify)*, and `CHANGELOG.md` *(Modify)*

* **Type / Scope**: ADR changelogs, Shipped Skill, and documentation.
* **Proposed Changes**:
  * ADR changelogs: ADR 0001 adds `CobbleScreen` (`SmithCore` + `SmithVision`); ADR 0004 records `PermissionHostRequestContext.scopeTokenDigest` and `DomainHostHooks.hasActiveBackgroundWork`; ADR 0006 adds `screen` (`skills/screen/SKILL.md`).
  * `skills/screen/SKILL.md`: document `windows`, `capture`, `--extract-document --wrap-untrusted`, `record` (`<= 30 s`), `buffer start|status|export|stop`, optional `screen.excludeApps` deny list, optional per-token bundle-ID allowlists, and `cobble stop-host` after enabling Screen Recording.
  * `README.md` ("Where it stands" domain bullet + Shipped Skills list), `AGENTS.md` (Shipped Skills list), and `CHANGELOG.md` (Unreleased entry for `CobbleScreen`).

#### 11. `Tests/SmithCoreTests/UnifiedCommandRouteAcceptanceTests.swift` *(Modify)*, `Tests/CobbleScreenTests/FakeScreenCaptureBackend.swift` *(Modify — created in Slice 1)*, `Tests/CobbleScreenTests/ScreenSlice2VideoTests.swift` *(Create)*, `Tests/CobbleScreenTests/ScreenShippedSkillAndDocsAcceptanceTests.swift` *(Create)*, and `Tests/CobbleSchemaContractTests/SchemaContractTests+Cases.swift` *(Modify)*

* **Type / Scope**: Slice 2 warm-service, recording, replay-buffer, skill/docs, and schema tests.
* **Proposed Changes**: Add `"CobbleScreen/ScreenDomainDescriptor.swift"` to `warmDomainsUseMakeWarmService()` in `UnifiedCommandRouteAcceptanceTests.swift`; extend `FakeScreenCaptureBackend.swift` with `ScreenVideoBackend` / `ScreenReplayHandle` doubles; test `record` (`1...30 s` bounds, `captureMicrophone == false`, scoped `--audio` -> `scope_denied`, disconnect temp cleanup, `10 s` finalization timeout, atomic publish), `buffer start|status|export|stop` (owner vs. cross-token isolation, `--session` mismatch -> `buffer_not_active`, `buffer_already_active`, young buffer returning actual `durationSeconds`, expiry setting `lastTerminationReason: "expired"`, `hasActiveBackgroundWork` preventing idle disposal, `hostHooks.onDispose` teardown), `ScreenShippedSkillAndDocsAcceptanceTests` (asserting `skills/screen/SKILL.md`, `README.md`, `AGENTS.md`, `GLOSSARY.md`, and `CHANGELOG.md` document `CobbleScreen`/`screen` with zero personal data or private tool names), and all 5 Slice 2 schemas.

### Verification Plan

* **Build, Tests, and Lint:** `swift build`, `swift test`, and `swift package plugin --allow-writing-to-package-directory swiftlint --strict` pass with zero errors and zero warnings.
* **Binary & Target Boundary Checks:** `BinaryFrameworkLinkageTests`, `TargetGraphBoundaryTests`, `DomainIdentityMigrationAcceptanceTests`, and `UnifiedCommandRouteAcceptanceTests` pass.
* **Live Signed-Host Smoke Checks (Non-Personal):**
  * Install via `bash scripts/install-macos.sh`; run `cobble doctor --view full` (assert `permissions.screenRecording` present, zero GUI prompts).
  * Run `cobble screen windows --app Terminal`; assert non-empty valid JSON with `windowId`.
  * Run `cobble screen capture <windowId> --out /tmp/cobble-screen-smoke.jpg --extract-document --wrap-untrusted --overwrite`; assert file exists, JPEG magic bytes `FF D8`, dimensions `<= 2048 px`, non-empty `document.text` wrapped in `<untrusted-screen-text>`, then delete temp file.
  * Run `cobble screen record <windowId> --duration 3 --out /tmp/cobble-screen-smoke.mp4 --overwrite` and `cobble screen buffer start <windowId>` -> `export --seconds 3 --out /tmp/cobble-screen-clip.mp4 --overwrite` -> `stop`; assert both `.mp4` files probe cleanly with `AVURLAsset` (`duration > 0`, video track present, zero mic track), then delete temp files.
  * With `"screen": {"excludeApps": ["com.apple.Terminal"]}` in a temp config, confirm Terminal windows are omitted from `windows` and return `window_not_found` (exit `3`) on `capture`.

## Numbered Acceptance Scenarios

1. **S-01 — Hosted-only (`allowDirect: false`) execution and passive `doctor` / `authorize`:** `cobble screen windows --direct` exits `4` (`direct_not_allowed`). `cobble doctor` reports `permissions.screenRecording` (`granted` or `not_determined`, `isHealthy: true` when unused) without triggering prompts, and `cobble authorize` reports `screenRecordingPrompted` with `cobble stop-host` remediation when not yet granted.
2. **S-02 — Default open capture + opt-in `screen.excludeApps` deny list:** With default empty `screen.excludeApps`, both unscoped owners and `screen:r` **Scope Tokens** see and capture Apple and third-party windows. Adding a bundle ID to `screen.excludeApps` omits its windows from `windows` (case-insensitive) and causes `capture`/`record`/`buffer start` on its window IDs to exit `3` (`window_not_found`) before calling `SCScreenshotManager` or `SCStream` — even when listed in a token allowlist. Empty entries in `excludeApps` fail with `invalid_config` (exit `2`).
3. **S-03 — Optional per-token bundle-ID allowlist:** A token minted with `screen:r:com.apple.Safari|com.apple.Terminal` sees and captures only Safari and Terminal (respecting `screen.excludeApps` first) and exits `3` (`window_not_found`) for any other window ID or nil-bundle window.
4. **S-04 — Window listing and single-window Screen Snapshot export:** `cobble screen windows` honors `--app`, `--include-offscreen`, `--limit`, and `--view summary|full`. `cobble screen capture <windowId>` renders shadow-free and cursor-hidden by default, enforces `--crop` window bounds and `--format`/`--out` extension agreement (`usage_error` exit `2`), caps `--max-dimension`, encodes `jpeg`/`png` via `ImageIO`, and publishes atomically via `SmithPathSafety` + `SmithPublishedFile` (refusing protected roots, symlinks, and existing targets without `--overwrite`).
5. **S-05 — Pre-publish `SmithVision` extraction and untrusted-content fencing:** `cobble screen capture <windowId> --out ... --extract-document --wrap-untrusted` runs `SmithVision` *before* publishing (leaving no file on disk if extraction fails with `vision_extraction_failed`, exit `5`), returns structured `text`, `paragraphs`, `tables`, `lists`, and `barcodes`, and escapes `&`, `<`, `>` inside `<untrusted-screen-text>` via `SmithContentFence`. `--wrap-untrusted` without `--extract-document` exits `2` (`usage_error`).
6. **S-06 — Bounded deadlines and `SCStreamError` classification:** Preflight denial, `-3801` (`userDeclined`), or expired `AsyncTimeout` maps to `screen_consent_required` (exit `4`, `retrySafe: true`) and tears down late stream starts; `-3803` maps to `screen_signing_invalid` (exit `4`); `-3823` maps to `screen_capture_unsupported` (exit `5`); unknown errors map to `capture_failed` (exit `5`).
7. **S-07 — Bounded single-window video recording with zero microphone:** `cobble screen record <windowId> --duration <1...30> --out <path>` produces `.mp4` or `.mov` via `SCRecordingOutput` published atomically via `SmithPublishedFile`, enforces `duration <= 30 s` and `10 s` finalization timeout, deletes temp files on disconnect, restricts `--audio` to unscoped owner (`scope_denied` exit `4` for scoped callers), and hardcodes `captureMicrophone == false`.
8. **S-08 — macOS 27 15-second Replay Buffer lifecycle, ownership, and host idle safety:** `cobble screen buffer start <windowId>` launches one token-bound `SCClipBufferingOutput` session (`buffer_already_active` exit `5` on duplicate start), protects the host from idle disposal via `hasActiveBackgroundWork`, exports `1...15 s` (or all available footage if younger) atomically without stopping buffering, refuses cross-token `status`/`export`/`stop`, records `lastTerminationReason` on unexpected stop or expiry, and tears down cleanly in `buffer stop` and `hostHooks.onDispose`.
9. **S-09 — Binary boundaries, warm-service wiring, Draft 2020-12 schemas, ADRs, and Shipped Skill:** `swift build`, `swift test`, and `swiftlint --strict` pass; `BinaryFrameworkLinkageTests` confirms zero `CoreML.framework` and zero `Metal.framework` in `cobble`; `TargetGraphBoundaryTests` asserts `CobbleScreen`'s exact `target_dependencies` equal `["SmithCore", "SmithVision"]`; `DomainIdentityMigrationAcceptanceTests` and `UnifiedCommandRouteAcceptanceTests` pass; `CobbleSchemaContractTests` validates all 7 `cobble screen` Draft 2020-12 schemas emitted by `cobble schema`; ADR `0001`/`0004`/`0006` changelogs, `skills/screen/SKILL.md`, `README.md`, `AGENTS.md`, `CHANGELOG.md`, and `ScreenShippedSkillAndDocsAcceptanceTests` are in place.
