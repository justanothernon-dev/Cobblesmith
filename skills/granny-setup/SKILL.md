---
name: granny-setup
description: Installs and checks GrannySwift on a Mac from the plugin checkout. Builds the signed Granny.app and granny CLI, runs the one-time privacy authorization, and verifies the binary matches the plugin version.
---

# Granny setup

Run these steps from the plugin checkout (the repository root). `bash scripts/install-macos.sh --help` lists every flag; this file holds the order and the reasons.

1. **Install without linking skills.** Run `bash scripts/install-macos.sh --no-link-skills`. The plugin already delivers the Shipped Skills, so linking them into `~/.claude/skills` or `~/.agents/skills` would load each one twice. The script installs `~/Applications/Granny.app` and `~/.local/bin/granny`.
2. **Trust the signing certificate when asked.** On first run the script creates `GrannySwift Local Code Signing`. If it stops with Keychain steps, follow them (set Code Signing to Always Trust) and re-run. macOS ties privacy grants to this signature, so keeping one certificate keeps grants across rebuilds.
3. **Authorize in an interactive terminal.** Run `granny authorize` once. It shows the macOS privacy prompts, which need a user at the screen.
4. **Check for drift.** Run `granny doctor` and compare its `version` and `commit` fields with `git rev-parse --short=12 HEAD` in the checkout. After a plugin update, a mismatch means the skills are newer than the binary: pull, then re-run step 1.

If the script reports that `swift build --version` failed, Apple's Command Line Tools on macOS 26 may ship a `swift-package` with a `dyld` mismatch. Select Xcode with `DEVELOPER_DIR` or reinstall the Command Line Tools.
