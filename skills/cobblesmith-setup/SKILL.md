---
name: cobblesmith-setup
description: >-
  Installs, updates, and checks Cobblesmith on macOS: builds the signed
  Cobblesmith.app Permission Host and cobble CLI, guides one-time privacy
  onboarding, and manages the local model runtime. Use when setting up or
  upgrading cobble, or when a cobble command fails on permissions, signing,
  version drift, a stuck host, or a missing model.
---

# Cobblesmith setup

Run installs from the directory that holds `scripts/install-macos.sh` — for a Claude Code plugin install, the plugin root (`${CLAUDE_PLUGIN_ROOT}`, two levels above the plugin's `skills/cobblesmith-setup/SKILL.md`); otherwise the local Cobblesmith git checkout. `bash scripts/install-macos.sh --help` lists the flags.

## Install or update

1. **Build and install.** For a plugin install, run `bash scripts/install-macos.sh --no-link-skills`, because the plugin already delivers the Shipped Skills. For a standalone install, run `bash scripts/install-macos.sh` so the skill links stay current.
2. **Trust the signing certificate (the user's step, first run only).** The installer creates `Cobblesmith Local Code Signing` and stops with Keychain Access instructions. Hand them to the user, then repeat step 1. Privacy grants persist across rebuilds only with this trusted identity.
3. **Grant privacy access (the user's step).** Ask the user to run `cobble authorize` themselves in Terminal or iTerm2; unattended runs exit `4` (`interactive_tty_required`). It requests Contacts, Calendars, Reminders, Photos, Accessibility, and Screen Recording, and returns `manualSteps` for what only System Settings can grant, such as Full Disk Access (used by Messages, Call History, Voicemail, Voice Memos, Reminders, Notes, and Photos reads).
4. **Check the install** as below.

## Check health

`cobble doctor` is read-only and never prompts or wakes a dormant Model Listener. It prints one JSON object: `healthy`, `remediations`, `permissions`, `version`, `commit`, `ml`, and per-app diagnostics. Follow each entry in `remediations`.

Compare `commit` with `git rev-parse --short=12 HEAD` in the checkout. If it lags after a pull or plugin update, repeat step 1.

## Permission Host

`Cobblesmith.app` starts on demand, holds the privacy grants for every agent and terminal, and exits when idle; the installer stops it during upgrades. To stop it yourself, run `cobble stop-host`, or `cobble stop-host --force` if it is wedged.

## Local models (`cobble-ml`)

The installer builds `cobble-ml` beside `cobble` unless given `--no-ml`.

- `cobble ml status` reports its build commit, traits, and cached models.
- `cobble ml warm` downloads and compiles models ahead of first use; `cobble ml warm --models d3-mini --offline` picks families and forbids downloads.
- `cobble ml prune` removes cached model revisions the runtime no longer uses.
- `cobble ml listener install` keeps models warm in an on-demand service (needs a signed install); check it with `cobble ml listener status` and remove it with `cobble ml listener uninstall`.

## Build failures

If preflight reports that `swift build --version` failed, Command Line Tools may have a `swift-package` `dyld` mismatch: re-run with `DEVELOPER_DIR` pointing at Xcode's `Contents/Developer`, or reinstall matching Command Line Tools.
