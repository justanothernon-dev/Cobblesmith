# Changelog

All notable changes to Cobblesmith are documented in this file.

## Unreleased — Opt-in ML runtime outside the Permission Host

### Breaking Changes

- **`cobble transcribe`'s default engine runs in `cobble-ml`:** Parakeet Ultra and Nemotron 3 diarization moved out of `cobble` into the sibling `cobble-ml` executable ([ADR 0013](docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md)), so `cobble` and `Cobblesmith.app` link no ML code. `scripts/install-macos.sh` installs both by default. A build made with `swift build --product cobble` alone, or an install made with `--no-ml`, returns `capability_not_built` (exit `2`) for `--engine fluid`; `--engine apple`, `cobble memos`, and `cobble schema` need no `cobble-ml`. A `cobble-ml` built from a different commit is refused with `ml_version_mismatch`.
- **`CobbleTranscription` library product removed:** It is split into `SmithMLContract` (shared transcription types and exporters), `CobbleVoiceMemos` (Voice Memos and Apple Speech), and `CobbleAudioRuntime` (`FluidAudio`, linked only by `cobble-ml`).
- **`cobble transcribe --memo` with the default engine reports the staged copy:** The Permission Host copies the recording into an owner-only temporary directory for `cobble-ml`, and `cobble` removes it afterwards, so `file` names that temporary copy instead of the path inside the Voice Memos library. `memoId` and `title` still identify the recording. A recording that is not downloaded fails with `voice_memo_icloud_only`.

### Added

- **`ml` object on `cobble doctor`:** Reports where `cobble-ml` is, whether its commit matches, its traits and licenses, cached models, and whether the Model Listener job file and a Semantic Index exist, without loading a model.
- **Installer flags:** `--no-ml` skips `cobble-ml`, `--with-tts` builds it with the opt-in `MLAudioTTS` trait, and `--install-listener` runs `cobble ml listener install` once that command ships.

## 0.1.0 — Slim Single-JSON Output Contract Cutover

### Breaking Changes

- **One-item-per-line single-JSON responses:** List, lookup, and write commands now render through `SmithRenderer` as one valid JSON document on `stdout` with non-default outcome and domain keys in alphabetical order before `"results":[` on line 1, one minified JSON item per line, and `]}` on the final line (empty results collapse to `{"results":[]}` when no line-1 keys apply). `stderr` stays empty on normal and coverage-gap runs.
- **Flat platform singletons:** `cobble doctor`, `cobble authorize`, `cobble stop-host`, and `cobble mail index status|sync|rebuild` now emit flat minified JSON objects without a `{"meta":...,"results":[...]}` wrapper.
- **Simplified `cobble authorize` shape:** Emits flat `{manualSteps?, newlyGranted?, ok, permissions, prompted?}` preserving all nine distinct macOS TCC states (`granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, `unknown`).
- **Unified `--view summary|full` detail axis (global `--full` removed):** Passing `--full` now fails with usage exit `2`. `cobble doctor` defaults to `--view summary` (omitting `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, and `bundledSkills` until `--view full`).
- **Build identity moved to diagnostics and fatal errors:** Successful list, lookup, and write responses omit `command`, `version`, and `commit`; `cobble doctor`, `cobble --version`, and fatal top-level `{"error":{...}}` payloads include `version` and `commit`.
- **Unified exit-code split:** Read coverage gaps exit `0` with `warnings` and domain coverage keys on line 1; batch partial failures and **Uncertain Writes** exit `5` with per-item **Write Receipts** or inline errors inside `results`.
- **View-aware `cobble schema`:** `cobble schema <target>` now accepts `--view summary|full` and `cobble schema --list` renders through `SmithRenderer`.
