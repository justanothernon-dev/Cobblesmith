---
name: cobblesmith-setup
description: Install, update, sign, authorize, and troubleshoot Cobblesmith and its local models on macOS.
---

# Cobblesmith setup

Run installs from the directory holding `scripts/install-macos.sh` — for a Claude Code plugin install, the plugin root (`${CLAUDE_PLUGIN_ROOT}`, two levels above `skills/cobblesmith-setup/SKILL.md`); otherwise the local Cobblesmith git checkout.

## Install, update, & check health

```bash
bash scripts/install-macos.sh --no-link-skills
bash scripts/install-macos.sh
cobble doctor
cobble stop-host
```

## Local models (`cobble-ml`)

```bash
cobble ml status
cobble ml warm
cobble ml prune
cobble ml listener install
```

## Notes

- **Install mode:** pass `--no-link-skills` on plugin installs (the plugin already delivers the skills); omit it on standalone installs so skill symlinks stay current. `cobble doctor` is read-only (health, permissions, commit drift, ML); `cobble stop-host` (or `--force` if wedged) stops the Permission Host; `cobble ml warm` downloads and compiles models ahead of first use (`--models <families>` narrows, `--offline` forbids downloads); `cobble ml listener install` (`cobble ml listener status`, `cobble ml listener uninstall`) keeps models warm on signed installs.
- **First-run signing (user step):** the installer creates `Cobblesmith Local Code Signing` (or pass `--sign-identity <name>` for an existing trusted identity) and prints Keychain Access trust steps; once trusted, re-run the installer so macOS TCC grants persist across rebuilds.
- **Privacy access (user step):** ask the user to run `cobble authorize` in an interactive terminal; it requests Contacts, Calendars, Reminders, Photos, Accessibility, and Screen Recording, and prints `manualSteps` for System Settings grants like Full Disk Access.
- **Version drift:** compare `cobble doctor`'s `commit` against `git rev-parse --short=12 HEAD` and re-run the installer if behind.
- **CLT `dyld` mismatch:** if `swift build --version` fails, re-run with `DEVELOPER_DIR` pointed at Xcode's `Contents/Developer`.
