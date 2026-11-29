# GrannySwift

An agent-first, Swift-first macOS and Apple integration layer for people and coding agents, built on reliable open-source packages and native Apple frameworks with System Integrity Protection left enabled.

## Where it stands

Wave 1 core is implemented: `GrannyCore`, the lazy `ContactResolver`, the on-demand `Granny.app` Permission Host, `granny doctor`, `granny authorize`, `scripts/install-macos.sh`, and the `.claude-plugin` with its `granny-setup` skill. The repository also holds macOS CI, post-edit checks, repository and Apple Notes skills, the `photos` skill, and the platform architecture in [GLOSSARY.md](GLOSSARY.md) and [`docs/adr/`](docs/adr/). Wave 1 `GrannyMessages` is implemented as `granny messages`: 7 read and watch verbs (`unread`, `recent`, `owe`, `thread`, `search`, `who`, `watch`), 12 writes that work with System Integrity Protection on (`send`, `reply`, `react`, `unreact`, `edit`, `undo-send`, `new`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`), and `stop-host`. Writes run in a warm `Granny.app` write host that expires by itself when idle (`granny messages stop-host` ends it at once), and each write returns a Write Receipt saying whether it was proven. The shipped `texting` skill, alongside `photos` and `granny-setup`, tells agents how to use these commands safely. The Transcription domain module comes next.

## Install

Prerequisites: macOS 15.1 or later on Apple silicon, and Swift 6.2 or later from Xcode or a healthy Command Line Tools install. The installer runs a `swift build --version` preflight because macOS 26's current Command Line Tools can ship a `swift-package` with a `dyld` mismatch; if it fails, select Xcode with `xcode-select` or `DEVELOPER_DIR`, or reinstall Command Line Tools.

Choose one route (see [ADR 0006](docs/adr/0006-install-and-skill-delivery.md)):

```bash
# Standalone: installs Granny.app and granny, and links the shipped skills
bash scripts/install-macos.sh

# Plugin-guided: the Claude Code plugin delivers the skills, so skip linking
bash scripts/install-macos.sh --no-link-skills
```

For the plugin route, install the `granny` plugin from this repository's Claude Code marketplace and ask the agent to run `granny-setup` (replace `<owner>/<repo>` with this repository):

```text
/plugin install granny --marketplace <owner>/<repo>
# or in two steps:
/plugin marketplace add <owner>/<repo>
/plugin install granny@grannyswift
```

The installer signs `Granny.app` with a persistent local certificate named `GrannySwift Local Code Signing`. Trust it for Code Signing when Keychain Access asks, so macOS privacy grants survive rebuilds.

Then run `granny authorize` once in an interactive terminal for macOS privacy onboarding, and `granny doctor` to check the install. Compare its `version` and `commit` with `git rev-parse --short=12 HEAD` to catch a binary that lags the checkout.

## Development

Build, test, and lint from the repository root on macOS:

```bash
swift build
swift test
swift package plugin --allow-writing-to-package-directory swiftlint --strict
```

Optional local Xcode agent skills (`swiftui-specialist`, `swiftui-whats-new-27`, `device-interaction`, `modernize-tests`, `xctrace`) are intentionally excluded from git under Apple's Xcode license; export them locally on macOS with `xcrun agent skills export --output-dir <dir>` and copy any you want into `.agents/skills/` (with symlinks in `.claude/skills/`).

## License

Licensed under the [MIT License](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party dependency and skill notices.

See [AGENTS.md](AGENTS.md) for repository conventions and agent setup.
