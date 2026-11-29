# GrannySwift

An agent-first, Swift-first macOS and Apple integration layer for people and coding agents, built on reliable open-source packages and native Apple frameworks with System Integrity Protection left enabled.

## Where it stands

Wave 1 core is implemented: `GrannyCore`, the lazy `ContactResolver`, the on-demand `Granny.app` Permission Host, `granny doctor`, `granny authorize`, `scripts/install-macos.sh`, and the `.claude-plugin` with its `granny-setup` skill. The repository also holds macOS CI, post-edit checks, repository and Apple Notes skills, the `photos` skill, and the platform architecture in [GLOSSARY.md](GLOSSARY.md) and [`docs/adr/`](docs/adr/). Local file transcription is available through `granny transcribe`.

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

## Transcribe local files

```bash
granny transcribe recording.m4a
granny transcribe --words --offline interview.mov
granny transcribe --diarize --words conversation.m4a
```

The command accepts WAV, M4A, QTA, CAF, MP4, and MOV files and returns compact JSON with the text and timed segments. Use `--words` to include word-level timestamps. Parakeet Ultra runs on-device without requiring macOS privacy grants or `Granny.app`. Use `--diarize` to add anonymous speaker labels such as `SPEAKER_00` to segments and any included words. Diarization uses the Nemotron 3 model on-device. The first run with each model downloads it to the local cache. Use `--offline` once the models you need are cached to disable downloads.

## Browse and export Voice Memos

```bash
granny memos list --folder Work --since 2026-01-01 --limit 20
granny memos search "project notes"
granny memos transcript 42
granny memos export 42 --out ./recording.m4a
```

Use `--deleted` with list or search to browse Recently Deleted. Transcript and export accept a recording ID or its cross-device UUID. Embedded transcripts are tagged `apple_tsrp`. Export copies the original audio to a new file and keeps the original filename when given an existing directory. Download iCloud-only recordings in Voice Memos before requesting a transcript or export.

These commands use the read-only Voice Memos store and require Full Disk Access for `Granny.app`. With `--direct`, grant Full Disk Access to the calling terminal.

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
