---
name: granny-setup
description: Installs and checks GrannySwift on macOS from the repository or plugin checkout. Builds the signed Granny.app Permission Host and granny CLI, guides one-time terminal privacy onboarding, and checks binary/plugin version alignment.
---

# Granny setup

For a plugin install, run `cd "${CLAUDE_PLUGIN_ROOT}"`. For a standalone install, change directory to the local GrannySwift git checkout that contains `scripts/install-macos.sh`. `bash scripts/install-macos.sh --help` lists every flag; this file holds which steps the agent runs directly and which steps require the user at an interactive Mac screen.

1. **Build and install (agent-run).**
   - **Plugin-managed install:** run `bash scripts/install-macos.sh --no-link-skills` from the repository root so `~/Applications/Granny.app` and `~/.local/bin/granny` install without duplicating the plugin's Shipped Skills into `~/.claude/skills` or `~/.agents/skills`.
   - **Standalone install update:** if this skill was loaded via a symlink into `Granny.app/Contents/Resources/skills/granny-setup` rather than a plugin, run `bash scripts/install-macos.sh` (without `--no-link-skills`) from the git checkout so skill symlinks stay current.
2. **Trust the local signing certificate (user step in Keychain Access on first run).** On first run, `scripts/install-macos.sh` creates `GrannySwift Local Code Signing` and exits with Keychain Access instructions until the certificate is trusted. Hand those instructions to the user (set Code Signing to **Always Trust**), then re-run step 1 once confirmed so macOS privacy grants persist across rebuilds.
3. **Authorize permissions in an interactive terminal (user step).** Ask the user to run `granny authorize` directly in an interactive terminal window (`Terminal.app` or `iTerm2`). It requests Contacts, Calendars and Reminders Full Access, Photos Read/Write, and Accessibility access as needed, and lists the remaining manual System Settings steps, such as Full Disk Access (used by Messages, Voice Memos, Reminders, and Photos SQLite reads) or upgrading a `write_only` Calendars or Reminders grant, or an `add_only` Photos grant to Full Access. Run it in a TTY because unattended runs exit `4` (`interactive_tty_required`) to avoid blocking on offscreen macOS prompts.
4. **Verify install health and check for binary drift (agent-run).** Run `granny doctor` (strictly read-only, zero prompts) and compare its reported `version` and `commit` fields against `git -C <repo-root> rev-parse --short=12 HEAD`. Permissioned commands share one unified, auto-expiring warm `Granny.app` Permission Host that auto-rotates on commit drift; the installer also stops any running host cleanly during upgrades, and you can stop it manually at any time with `granny stop-host` (`--force` if wedged). When `commit` lags the checkout after a pull or plugin update, re-run step 1 to rebuild `Granny.app` and `granny`.

If preflight reports that `swift build --version` failed, Apple's Command Line Tools on macOS 26 may ship a `swift-package` with a `dyld` symbol mismatch; re-run with `DEVELOPER_DIR` pointing at Xcode (`Contents/Developer`) or reinstall matching Command Line Tools.
