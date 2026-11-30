# GrannySwift

An agent-first, Swift-first macOS and Apple integration layer for people and coding agents, built on reliable open-source packages and native Apple frameworks with System Integrity Protection left enabled.

## Where it stands

One `granny` executable uses `GrannyCore` for shared Contact Resolution, JSON envelopes, and one unified, auto-expiring warm `Granny.app` Permission Host over `$HOME/.local/state/granny/permission-host.sock`. The Permission Host starts on demand, shares Contacts, Calendar, Reminders, Photos, and Messages privacy grants and read/watch state across calls, expires after two idle hours (`hostIdleTimeout`, default `"2h"`), and releases any spawned secondary `Messages.app` instance after 30 idle minutes (`messages.secondaryIdleTimeout`, default `"30m"`).

- `GrannyMessages` provides passive reads and watches and verified SIP-on writes through `granny messages`. See the [texting Shipped Skill](skills/texting/SKILL.md).
- `GrannyTranscription` provides on-device transcription and diarization through `granny transcribe`, plus read-only Voice Memos browsing, embedded transcripts, and export through `granny memos`. See the [transcribe Shipped Skill](skills/transcribe/SKILL.md).
- `GrannyCalendar` provides Apple Calendar inventory, agenda and search reads, and previewable Event writes through `granny calendar`. See the [calendar Shipped Skill](skills/calendar/SKILL.md).
- `GrannyContacts` provides Apple Contacts search, duplicate detection, and previewable card writes through `granny contacts`. See the [contacts Shipped Skill](skills/contacts/SKILL.md).
- `GrannyReminders` (with `CReminderKit`) provides read-only SQLite window/search/container queries and previewable two-phase `EventKit` + `ReminderKit` writes through `granny reminders`. See the [reminders Shipped Skill](skills/reminders/SKILL.md).
- `GrannyPhotos` provides read-only `SQLite3` Photo Library discovery and rich search plus PhotoKit exports, duplicate-checked imports, metadata edits, and user Album curation on macOS 26+ through `granny photos`. See the [photos Shipped Skill](skills/photos/SKILL.md).

Both install routes deliver the Shipped Skills `calendar`, `contacts`, `photos`, `reminders`, `texting`, `transcribe`, and `granny-setup`. See the [glossary](GLOSSARY.md) and [architecture decisions](docs/adr/).

`granny messages unread` and `owe` hide automated senders by default and keep manually marked-unread Conversations. Pass `--include-automated` to include all senders. `recent` includes them by default and accepts `--no-automated`. The response includes `meta.automatedHidden` when at least one Conversation was hidden.

`mark-read`, `mark-unread`, `mute` and `unmute` have a 15-second per-target timeout and continue after a target times out. Use `granny stop-host` to stop the warm Permission Host early (`granny stop-host --force` for a wedged host and its secondary Messages instances). Add `--restart-messages` to quit and reopen primary Messages.app.

<!-- markdownlint-disable MD033 -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/wave1-stack-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/wave1-stack-light.svg" />
  <img alt="GrannySwift Wave 1 architecture overview" src="docs/assets/wave1-stack-light.svg" />
</picture>
<!-- markdownlint-enable MD033 -->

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

Then run `granny authorize` in an interactive terminal. It requests Contacts access, Calendars and Reminders Full Access, and Photos Read/Write access when macOS has yet to record a decision. It requests Accessibility access when needed and lists remaining System Settings steps.

Run `granny doctor` to check the install, privacy grants, and Reminders runtime selector health without prompting. Calendar commands and Reminders writes need Full Access. For a `write_only` or `denied` grant, follow the reported remediation. For an `add_only` or `denied` Photos grant, enable Full Access in System Settings > Privacy & Security > Photos. Photos and Reminders SQLite reads use Full Disk Access, as do Messages and Voice Memos reads. Reminders falls back to EventKit when Full Disk Access is absent.

Compare the reported `version` with the checkout and the reported `commit` with `git rev-parse --short=12 HEAD`.

## Read and manage Reminders

```bash
granny reminders today
granny reminders now
granny reminders lists
granny reminders create --title "Review stage plot" --list "Projects" --due tomorrow --tag ops --url "https://example.com/plot" --dry-run
```

Reads return canonical 36-character uppercase UUIDs, inline `notes` up to 500 characters, and inline open `subtasks`. Pass `--dry-run` on `create`, `update`, `move`, or container commands to inspect resolved containers and `changes` before saving.

## Read Calendar and Contacts

```bash
granny calendar calendars
granny calendar today
granny calendar events --from 2030-01-14 --to 2030-01-20 --all-calendars
granny contacts find "Example Organization" --limit 10
granny contacts duplicates
```

Give `get` an ID copied from the corresponding results. For an Event in a recurring series, use the full Occurrence ID. Check Calendar coverage before relying on an agenda, and use `--dry-run` to review Calendar or Contacts changes before saving.

## Browse, export, and curate Photos

```bash
granny photos libraries
granny photos query --text "harbor" --favorite --limit 10
granny photos query --scope personal --min-bytes 1000000 --sort size --limit 10
granny photos get <asset-id>
granny photos duplicates --verify-hash --limit 10
granny photos export <asset-id> --variant preview --out ./previews
granny photos import ./incoming --album "Review" --dry-run
```

Reads need Full Disk Access. Use `libraries --search-root` to discover Photo Libraries and `libraries --library <path>` to inspect a specific bundle. `query`, `get`, `albums`, `people`, and `duplicates` also accept `--library`. `export`, `import`, `edit`, and `album` need Photos Read/Write access and Full Disk Access to verify the System Photo Library. There is no `delete`; gather candidates in a user Album and delete them in Apple Photos. See `granny photos --help` for subcommands.

`query` includes all asset scopes by default. Use `--scope` for one scope, `--shared` for Shared Album and syndicated assets, or `--no-shared` for personal assets. `--min-bytes` and `--max-bytes` include their endpoints and require a known original file size. `--sort size` lists the largest originals first and assets with unknown size last. Pass `meta.nextCursor` to `--cursor` with the same query options to fetch the next page.

`duplicates` looks for matching original sizes, displayed dimensions, media kinds, and video durations in visible personal Media Assets by default. `--verify-hash` confirms byte equality by hashing local originals, with unavailable originals reported in warnings. `--include-perceptual` adds Apple Photos matches where the Photo Library records them. The byte total sums estimates across all matching groups, including groups beyond `--limit`. Overlapping groups can count the same bytes more than once. Use `--all` to return every group.

`granny photos people` lists named Persons by default. Use `granny photos people --include-unnamed --min-faces 3 --samples 2` to find recurring Face Clusters and see representative Media Asset IDs. Pass a cluster's UUID to `granny photos query --person <uuid>` to find its Media Assets. The detections in `granny photos get <id>` include `clusterId` when Photos has grouped the face.

Add `--export-crops ./crops` to save deduplicated face crops from the verified System Photo Library. Crop export requires Photos Read/Write access and Full Disk Access. It uses local previews by default and reports any sample shortfall in `meta.warnings`. Use `--download` to allow iCloud downloads, `--timeout` to set the per-preview limit, and `--include-context` to save the full preview beside each crop.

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
