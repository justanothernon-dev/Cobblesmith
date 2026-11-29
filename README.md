# GrannySwift

An agent-first, Swift-first macOS and Apple integration layer for people and coding agents, built on reliable open-source packages and native Apple frameworks with System Integrity Protection left enabled.

## Where it stands

Wave 1 core, Messages, and Transcription/Voice Memos are implemented: `GrannyCore` (lazy `ContactResolver`, compacted JSON envelopes, on-demand `Granny.app` Permission Host, `granny doctor`, `granny authorize`, `scripts/install-macos.sh`, and `.claude-plugin`); `GrannyMessages` (`granny messages`: 7 passive read/watch verbs `unread`, `recent`, `owe`, `thread`, `search`, `who`, `watch`, 12 SIP-on write verbs `send`, `reply`, `react`, `unreact`, `edit`, `undo-send`, `new`, `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`, and `stop-host` backed by a warm Unix-socket write host and truthful Write Receipts); and `GrannyTranscription` (`granny transcribe` for on-device Parakeet Ultra + Nemotron 3 diarization, and `granny memos` for read-only Apple Voice Memos browsing, embedded `apple_tsrp` transcripts, and export). Both install routes deliver the Shipped Skills (`texting`, `transcribe`, `photos`, and `granny-setup`). See [GLOSSARY.md](GLOSSARY.md), the [texting skill](skills/texting/SKILL.md), the [transcribe skill](skills/transcribe/SKILL.md), and [`docs/adr/`](docs/adr/).

`granny messages unread` and `owe` hide automated senders by default and keep manually marked-unread Conversations. Pass `--include-automated` to include all senders. `recent` includes them by default and accepts `--no-automated`. The response includes `meta.automatedHidden` when at least one Conversation was hidden.

`mark-read`, `mark-unread`, `mute` and `unmute` have a 15-second per-target timeout and continue after a target times out. Use `granny messages stop-host --force` to stop a wedged host and its secondary Messages instances. Add `--restart-messages` to quit and reopen primary Messages.app.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/wave1-stack-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/wave1-stack-light.svg" />
  <img alt="GrannySwift Wave 1 architecture overview" src="docs/assets/wave1-stack-light.svg" />
</picture>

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

## Transcribe audio and video

```bash
granny transcribe recording.m4a
granny transcribe --diarize --format srt --out-dir ./captions interview.mov conversation.m4a
granny transcribe --memo 42
```

`granny transcribe` accepts macOS-supported audio and video files (including WAV, M4A, MP3, FLAC, CAF, QTA, MP4, and MOV) and runs Parakeet Ultra on-device. Local files require no macOS privacy grants. The `--memo` example uses a recording ID and shares the Voice Memos permissions below. The first run downloads the models it needs. See `granny transcribe --help` for output formats and model options.

## Browse and export Voice Memos

```bash
granny memos list --limit 20
granny memos search "meeting"
granny memos transcript 42
granny memos export 42 --out ./recording.m4a
```

`memos transcript` reads Apple's embedded transcript, tagged `apple_tsrp`. Transcript and export accept a recording ID or UUID. Download iCloud-only recordings in Voice Memos before using commands that need their audio. Voice Memos commands require Full Disk Access for `Granny.app`, or for the calling terminal with `--direct`. See `granny memos --help` for subcommands.

## Development

Build, test, and lint from the repository root on macOS:

```bash
swift build
swift test
swiftlint --strict
# or without a globally installed swiftlint:
# swift package plugin --allow-writing-to-package-directory swiftlint --strict
```

Optional local Xcode agent skills (`swiftui-specialist`, `swiftui-whats-new-27`, `device-interaction`, `modernize-tests`, `xctrace`) are intentionally excluded from git under Apple's Xcode license; export them locally on macOS with `xcrun agent skills export --output-dir <dir>` and copy any you want into `.agents/skills/` (with symlinks in `.claude/skills/`).

## License

Licensed under the [MIT License](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party dependency and skill notices.

See [AGENTS.md](AGENTS.md) for repository conventions and agent setup.
