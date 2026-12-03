---
name: cobblesmith-setup
description: Installs and checks Cobblesmith on macOS from the repository or plugin checkout. Builds the signed Cobblesmith.app Permission Host and cobble CLI, guides one-time terminal privacy onboarding, and checks binary/plugin version alignment.
---

# Cobblesmith setup

For a plugin install, run `cd "${CLAUDE_PLUGIN_ROOT}"`. For a standalone install, change directory to the local Cobblesmith git checkout that contains `scripts/install-macos.sh`. `bash scripts/install-macos.sh --help` lists every flag; this file holds which steps the agent runs directly and which steps require the user at an interactive Mac screen.

1. **Build and install (agent-run).**
   - **Plugin-managed install:** run `bash scripts/install-macos.sh --no-link-skills` from the repository root so `~/Applications/Cobblesmith.app` and `~/.local/bin/cobble` install without duplicating the plugin's Shipped Skills into `~/.claude/skills` or `~/.agents/skills`.
   - **Standalone install update:** if this skill was loaded via a symlink into `Cobblesmith.app/Contents/Resources/skills/cobblesmith-setup` rather than a plugin, run `bash scripts/install-macos.sh` (without `--no-link-skills`) from the git checkout so skill symlinks stay current.
2. **Trust the local signing certificate (user step in Keychain Access on first run).** On first run, `scripts/install-macos.sh` creates `Cobblesmith Local Code Signing` and exits with Keychain Access instructions until the certificate is trusted. Hand those instructions to the user (set Code Signing to **Always Trust**), then re-run step 1 once confirmed so macOS privacy grants persist across rebuilds.
3. **Authorize permissions in an interactive terminal (user step).** Ask the user to run `cobble authorize` directly in an interactive terminal window (`Terminal.app` or `iTerm2`). It requests Contacts, Calendars and Reminders Full Access, Photos Read/Write, and Accessibility access as needed, and lists the remaining manual System Settings steps, such as Full Disk Access (used by Messages, Voice Memos, Reminders, and Photos SQLite reads) or upgrading a `write_only` Calendars or Reminders grant, or an `add_only` Photos grant to Full Access. Run it in a TTY because unattended runs exit `4` (`interactive_tty_required`) to avoid blocking on offscreen macOS prompts.
4. **Verify install health and check for binary drift (agent-run).** Run `cobble doctor` (strictly read-only, zero prompts) and compare its reported `version` and `commit` fields against `git -C <repo-root> rev-parse --short=12 HEAD`. Permissioned commands share one unified, auto-expiring warm `Cobblesmith.app` Permission Host that auto-rotates on commit drift; the installer also stops any running host cleanly during upgrades, and you can stop it manually at any time with `cobble stop-host` (`--force` if wedged). When `commit` lags the checkout after a pull or plugin update, re-run step 1 to rebuild `Cobblesmith.app` and `cobble`.

If preflight reports that `swift build --version` failed, Command Line Tools may have a `swift-package` `dyld` symbol mismatch; re-run with `DEVELOPER_DIR` pointing at Xcode (`Contents/Developer`) or reinstall matching Command Line Tools.
