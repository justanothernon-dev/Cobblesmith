# Changelog

All notable changes to Cobblesmith are documented in this file.

## 0.1.0 — Slim Single-JSON Output Contract Cutover

### Breaking Changes

- **One-item-per-line single-JSON responses:** List, lookup, and write commands now render through `SmithRenderer` as one valid JSON document on `stdout` with non-default outcome and domain keys in alphabetical order before `"results":[` on line 1, one minified JSON item per line, and `]}` on the final line (empty results collapse to `{"results":[]}` when no line-1 keys apply). `stderr` stays empty on normal and coverage-gap runs.
- **Flat platform singletons:** `cobble doctor`, `cobble authorize`, `cobble stop-host`, and `cobble mail index status|sync|rebuild` now emit flat minified JSON objects without a `{"meta":...,"results":[...]}` wrapper.
- **Simplified `cobble authorize` shape:** Emits flat `{manualSteps?, newlyGranted?, ok, permissions, prompted?}` preserving all nine distinct macOS TCC states (`granted`, `not_determined`, `denied`, `restricted`, `write_only`, `limited`, `add_only`, `on_demand`, `unknown`).
- **Unified `--view summary|full` detail axis (global `--full` removed):** Passing `--full` now fails with usage exit `2`. `cobble doctor` defaults to `--view summary` (omitting `bundleIdentifier`, `appBundlePath`, `signingIdentity`, `entitlements`, and `bundledSkills` until `--view full`).
- **Build identity moved to diagnostics and fatal errors:** Successful list, lookup, and write responses omit `command`, `version`, and `commit`; `cobble doctor`, `cobble --version`, and fatal top-level `{"error":{...}}` payloads include `version` and `commit`.
- **Unified exit-code split:** Read coverage gaps exit `0` with `warnings` and domain coverage keys on line 1; batch partial failures and **Uncertain Writes** exit `5` with per-item **Write Receipts** or inline errors inside `results`.
- **View-aware `cobble schema`:** `cobble schema <target>` now accepts `--view summary|full` and `cobble schema --list` renders through `SmithRenderer`.
