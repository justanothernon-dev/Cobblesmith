---
name: cobblesmith-setup
description: Install, update, sign, authorize, and troubleshoot Cobblesmith and its local models on macOS.
---

# Cobblesmith setup

Run installs from the directory holding `scripts/install-macos.sh` — for a Claude Code plugin install, `${CLAUDE_PLUGIN_ROOT}` (two levels above `skills/cobblesmith-setup/SKILL.md`); otherwise the local Cobblesmith git checkout.

## Install, health, & local models

```bash
bash scripts/install-macos.sh --no-link-skills   # plugin install (plugin delivers skills)
bash scripts/install-macos.sh                    # standalone install (keeps skill symlinks current)
cobble doctor                                    # read-only health, permissions, commit drift vs git rev-parse --short=12 HEAD, ML
cobble stop-host                                 # stop Permission Host (--force if wedged)
cobble ml status                                 # local model cache and listener state
cobble ml warm                                   # download & compile models (--models <families> narrows, --offline forbids downloads)
cobble ml prune                                  # remove unused cached models
cobble ml listener install                       # keep models warm on signed installs (status, uninstall)
```

## User steps

- **First-run signing:** the installer creates `Cobblesmith Local Code Signing` (or pass `--sign-identity <name>` for an existing trusted identity) and prints Keychain Access trust steps; once trusted, re-run the installer so macOS TCC grants persist across rebuilds.
- **Privacy access:** ask the user to run `cobble authorize` in an interactive terminal; it requests Contacts, Calendars, Reminders, Photos, Accessibility, and Screen Recording, and prints `manualSteps` for System Settings grants like Full Disk Access.
- **CLT `dyld` mismatch:** if `swift build --version` fails, re-run with `DEVELOPER_DIR` pointed at Xcode's `Contents/Developer`.
