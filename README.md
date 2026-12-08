# Cobblesmith

An agent-first, Swift-first macOS and Apple integration layer for people and coding agents, built on reliable open-source packages and native Apple frameworks with System Integrity Protection left enabled.

## Where it stands

One `cobble` executable builds on zero-dependency `SmithCore` (JSON envelopes, `DomainRegistry`, and Permission Host v2), `SmithIdentity` (shared **Contact Resolution**), `SmithSQLite` (shared read-only WAL-aware SQLite), `SmithVision` (bounded Apple Vision document recognition), and `SmithSubprocess` (deadline-bounded external launches), backed by one unified, auto-expiring warm `Cobblesmith.app` Permission Host over `$HOME/.local/state/cobble/permission-host.sock`. The Permission Host starts on demand, verifies both socket peers with `LOCAL_PEERTOKEN` + `Security.framework`, serializes mutations on independent per-domain **Write Lanes** while reads and `watch` streams run concurrently, enforces optional per-agent **Scope Tokens** (`COBBLE_SCOPE_TOKEN`), expires after two idle hours (`hostIdleTimeout`, default `"2h"`), and releases any spawned secondary `Messages.app` instance after 30 idle minutes (`messages.secondaryIdleTimeout`, default `"30m"`).

- `CobbleMessages` provides passive reads and watches and verified SIP-on writes through `cobble messages`. See the [texting Shipped Skill](skills/texting/SKILL.md).
- `CobbleVoiceMemos` provides read-only Voice Memos browsing, embedded transcripts, and export through `cobble memos`, plus Apple Speech transcription. `cobble transcribe` runs its default engine (Parakeet Ultra, with optional diarization) in the separate `cobble-ml` executable, so `cobble` and the Permission Host link no ML code. See the [transcribe Shipped Skill](skills/transcribe/SKILL.md) and [ADR 0013](docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md).
- The opt-in `cobble-ml` runtime also serves `cobble search` (zero-plaintext meaning search across all seven Apple domains), `cobble speak` (text-to-speech, built only with the `MLAudioTTS` trait), `cobble photos score` (SigLIP 2 **Label Scores**), `cobble classify` (Decision 3.0 mini), and `cobble ml` (model warming, pruning, and the on-demand **Model Listener**). See the [search Shipped Skill](skills/search/SKILL.md) and [Speak, score, and classify with local models](#speak-score-and-classify-with-local-models).
- `CobbleCalendar` provides Apple Calendar inventory, agenda and search reads, and previewable Event writes through `cobble calendar`. See the [calendar Shipped Skill](skills/calendar/SKILL.md).
- `CobbleContacts` provides Apple Contacts search, duplicate detection, and previewable card writes through `cobble contacts`. See the [contacts Shipped Skill](skills/contacts/SKILL.md).
- `CobbleReminders` (with `CReminderKit`) provides read-only SQLite window/search/container queries and previewable two-phase `EventKit` + `ReminderKit` writes through `cobble reminders`. See the [reminders Shipped Skill](skills/reminders/SKILL.md).
- `CobbleNotes` (with `CNotesScriptingBridge`) provides passive Apple Notes reads, search, and attachment export, guarded writes owned by Notes.app, and opt-in Shortcuts rich operations through `cobble notes`. See the [notes Shipped Skill](skills/notes/SKILL.md) and [ADR 0014](docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md).
- `CobblePhotos` provides read-only `SQLite3` Photo Library discovery, rich search with scope and size filters, duplicate audits, and named Person and unnamed Face Cluster listings, plus PhotoKit exports, deduplicated face crop exports, duplicate-checked imports, metadata edits, and user Album curation through `cobble photos`. See the [photos Shipped Skill](skills/photos/SKILL.md).
- `CobbleMaps` provides Apple Maps place search, geocoding, walking, driving, and cycling directions, travel-time estimates, and headless map and street-level image export, plus keyless live NYC Subway, LIRR, and Metro-North arrivals and service alerts and opt-in Google Routes **Transit Itineraries**, through `cobble maps`. Every command runs in the caller's process with no macOS privacy grant and no Permission Host; `maps:r` covers the free commands and `maps:paid` gates `cobble maps transit`, which reads `GOOGLE_ROUTES_API_KEY` from the calling environment. See the [maps Shipped Skill](skills/maps/SKILL.md) and [ADR 0015](docs/adr/0015-outbound-network-and-env-keys-for-maps.md).
- `CobbleMail` provides strictly passive read-only Apple Mail Account, Mailbox, Email, Email Thread, Draft, and cached attachment reads over WAL-aware `SmithSQLite`, `.emlx`/`.partial.emlx` MIME decoding with `--wrap-untrusted`, a Keychain-keyed contentless FTS5 local full-body search index, and mandatory Permission Host v2 per-account Scope Token isolation (`--direct` refused) through `cobble mail`. See the [mail Shipped Skill](skills/mail/SKILL.md) and [ADR 0011](docs/adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md).
- `CobblePhone` provides strictly passive read-only macOS Call History reads (cellular, FaceTime Audio, and FaceTime Video) over WAL-aware `SmithSQLite`, with passive Contact Resolution and `calls:r` Scope Token isolation (`--direct` refused), through `cobble calls`, plus read-only Voicemail reads, bounded resumable search, Apple Embedded Transcripts, byte-copy audio export, and `cobble transcribe --voicemail` under a separate `voicemail:r` grant through `cobble voicemail`. See the [phone Shipped Skill](skills/phone/SKILL.md).
- `CobbleScreen` provides window discovery, single-window **Screen Snapshots** with optional `SmithVision` text, table, list, and barcode extraction, video-only **Window Recordings** of up to 30 seconds, and a **Replay Buffer** that exports a window's last 15 seconds on demand, through `cobble screen`. Every command runs in the Permission Host (`--direct` refused) under `screen:r`, any window is capturable by default, and `screen.excludeApps` or a per-token bundle-ID allowlist narrows that. `--audio` is refused because macOS mixes other apps' audio into a single-window capture, and the microphone is never recorded. See the [screen Shipped Skill](skills/screen/SKILL.md).

Both install routes deliver the Shipped Skills `calendar`, `contacts`, `mail`, `maps`, `photos`, `phone`, `notes`, `reminders`, `screen`, `search`, `texting`, `transcribe`, and `cobblesmith-setup`. See the [glossary](GLOSSARY.md) and [architecture decisions](docs/adr/).

`cobble messages unread` and `owe` hide automated senders by default and keep manually marked-unread Conversations. Pass `--include-automated` to include all senders. `recent` includes them by default and accepts `--no-automated`. The response includes a top-level `automatedHidden` count when at least one Conversation was hidden.

`mark-read`, `mark-unread`, `mute` and `unmute` have a 15-second per-target timeout and continue after a target times out. Use `cobble stop-host` to stop the warm Permission Host early (`cobble stop-host --force` for a wedged host and its secondary Messages instances). Add `--restart-messages` to quit and reopen primary Messages.app.

<!-- markdownlint-disable MD033 -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/cobblesmith-architecture-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/cobblesmith-architecture-light.svg" />
  <img alt="Cobblesmith architecture overview across seven Apple domains, Permission Host v2, SmithCore, and the cobble CLI" src="docs/assets/cobblesmith-architecture-light.svg" />
</picture>
<!-- markdownlint-enable MD033 -->

## Install

Prerequisites: macOS 27 or later on Apple silicon, the macOS 27 SDK, and Swift 6.4 or later from Xcode 27 or a healthy Command Line Tools install. The installer runs a `swift build --version` preflight to catch broken Command Line Tools toolchains early; if it fails, select Xcode with `xcode-select` or `DEVELOPER_DIR`, or reinstall Command Line Tools.

Choose one route (see [ADR 0006](docs/adr/0006-install-and-skill-delivery.md)):

```bash
# Standalone: installs Cobblesmith.app, cobble and cobble-ml, and links the shipped skills
bash scripts/install-macos.sh

# Plugin-guided: the Claude Code plugin delivers the skills, so skip linking
bash scripts/install-macos.sh --no-link-skills
```

For the plugin route, install the `cobble` plugin from this repository's Claude Code marketplace and ask the agent to run `cobblesmith-setup` (replace `<owner>/<repo>` with this repository):

```text
/plugin install cobble --marketplace <owner>/<repo>
# or in two steps:
/plugin marketplace add <owner>/<repo>
/plugin install cobble@cobblesmith
```

The installer signs `Cobblesmith.app` with a persistent local certificate named `Cobblesmith Local Code Signing`. Trust it for Code Signing when Keychain Access asks, so macOS privacy grants survive rebuilds.

Then run `cobble authorize` in an interactive terminal. It requests Contacts access, Calendars and Reminders Full Access, and Photos Read/Write access when macOS has yet to record a decision. It requests Accessibility access when needed and lists remaining System Settings steps.

Run `cobble doctor` to check the install, privacy grants, Mail store readiness, and Reminders runtime selector health without prompting. Calendar commands and Reminders writes need Full Access. For a `write_only` or `denied` grant, follow the reported remediation. For an `add_only` or `denied` Photos grant, enable Full Access in System Settings > Privacy & Security > Photos. Mail, Notes, Photos, and Reminders SQLite reads use Full Disk Access, as do Messages and Voice Memos reads. Reminders falls back to EventKit when Full Disk Access is absent.

Compare the reported `version` with the checkout and the reported `commit` with `git rev-parse --short=12 HEAD`.

## Scope Tokens, JSON output, and schemas

Owner shells without `COBBLE_SCOPE_TOKEN` have full access with zero extra setup. To restrict a specific coding agent or automation run to selected domains, capability levels, or accounts, create a **Scope Token** stored as a SHA-256 digest in `~/.config/cobble/scopes.json` (`0600`, cached in memory with zero runtime Keychain prompts):

```bash
cobble scope setup
cobble scope create agent-triage --allow messages:r,calendar:rw,contacts:r
COBBLE_SCOPE_TOKEN=cbl_... cobble calendar today
cobble scope list
cobble scope revoke agent-triage
```

Lists, lookups, and writes emit one JSON document with top-level `results` and one item per line. Fields such as `warnings` and `nextCursor` appear at the top level when present. Commands such as `doctor`, `mail index status`, and `search index status` emit a single flat JSON object. `messages watch` emits one JSON object per frame.

Use `--view summary` or `--view full` on commands with detail views. Absent fields follow the defaults documented by `cobble schema`. Explicit `false` and empty strings carry information, such as unavailable local audio and a silent recording.

A batch that has failed items exits `5` with per-item results. A fatal error returns a top-level `error` object. On exit `5`, check which key is present before retrying.

```bash
cobble doctor --view full
cobble schema --list
cobble schema config
cobble schema scopes
cobble schema doctor
cobble schema memos transcript --view summary
```

## Read Mail

```bash
cobble mail accounts
cobble mail mailboxes --all-accounts
cobble mail search --account work "is:unread has:attachment"
cobble mail get V10:42 --account work --wrap-untrusted
cobble mail thread 701 --account work --wrap-untrusted
cobble mail drafts list --account personal
cobble mail attachments save V10:42 --account work --out ./attachments/report.pdf
cobble mail index status
cobble mail index sync
```

Mail reads require Full Disk Access for `Cobblesmith.app`, always route through Permission Host v2 (`--direct` is refused outright), and never launch Mail.app. Configure account aliases under `mail.accounts` in `~/.config/cobble/config.json`, scope agents with explicit Mail Account aliases (`cobble scope create mail-reader --allow mail:r:work`), and pass `--account <alias>` or `--all-accounts` whenever more than one Mail Account is accessible. Server-only operations (body search over un-downloaded server history, server-side label administration/filters, provider-only settings/reactions, and uncached attachments) stay on Mail.app or a provider-native mail connector.

## Read and write Notes

```bash
cobble notes accounts
cobble notes list --limit 10
cobble notes search "venue" --has checklists
cobble notes get <note-id> --wrap-untrusted
cobble notes create --title "Load-in plan" --body "Doors at 7" --dry-run
cobble notes shortcuts status
```

Reads need Full Disk Access for `Cobblesmith.app`, never launch Notes.app, and refuse the body of a Locked Note. Basic writes also need Automation access to Notes. Markdown, pinning, attachments, checklists, tables, tags, Note Links, and PDF export need the helper Shortcut, which you install yourself with `cobble notes shortcuts install`. See the [notes Shipped Skill](skills/notes/SKILL.md).

## Read Call History

`cobble calls list` returns recent Calls newest first (cellular, FaceTime Audio, and FaceTime Video) and `cobble calls get <id>` returns one Call in full view. Reads run only inside the Permission Host under Full Disk Access, need a `calls:r` Scope Token when Scope Tokens are in use, and refuse `--direct`. See the [phone Shipped Skill](skills/phone/SKILL.md).

```bash
cobble calls list --direction missed --since 7d --limit 25
cobble calls list --contact "+14155550101" --view full
cobble calls get A1B2C3D4-E5F6-4789-ABCD-0123456789AB
```

`cobble voicemail list|search|get|transcript|export` reads synced Voicemails, their Apple Embedded Transcripts, and local audio assets under a `voicemail:r` Scope Token, also refusing `--direct`. `search` is resumable: when line 1 carries `stoppedEarly: true`, pass `nextCursor` to `--cursor`. `voicemail_store_not_ready` (exit `5`) means Phone.app or FaceTime.app must be opened once. Pass `--wrap-untrusted` whenever reading transcripts or search snippets, so caller speech arrives fenced as untrusted content, and run `cobble transcribe --voicemail <uuid>` (also under `voicemail:r`) when Apple stored no Embedded Transcript.

```bash
cobble voicemail list --unread --limit 20
cobble voicemail search "appointment" --wrap-untrusted
cobble voicemail transcript A1B2C3D4-E5F6-4789-ABCD-0123456789AB --wrap-untrusted
cobble voicemail export A1B2C3D4-E5F6-4789-ABCD-0123456789AB --out ./voicemail.amr
cobble transcribe --voicemail A1B2C3D4-E5F6-4789-ABCD-0123456789AB
```

## Search across domains by meaning

```bash
cobble search index sync
cobble search "dentist receipt" --since 90d --limit 10
cobble search "sprint recap" --account work --no-sync
cobble search "did the landlord confirm the repair date" --since 30d --rerank
cobble search index status
cobble search index sync --domain memos,photos --include-media
cobble search index rebuild
```

`cobble search` ranks items across all seven Apple domains (`mail`, `messages`, `memos`, `photos`, `calendar`, `reminders`, and `contacts`) against a plain-words query using the **Semantic Index** at `~/.local/state/cobble/semantic-index.sqlite` (owner-only `0600`, excluded from backups). The index holds vectors, slice IDs, timestamps, and content hashes only: no Email, Message, transcript, or caption text is ever written to it. Vectors come from the opt-in `cobble-ml` runtime, and every result is read live through the Permission Host, so an item deleted since the last sync is dropped instead of shown. See the [search Shipped Skill](skills/search/SKILL.md).

- **Sync once, then search directly.** `cobble search index sync` indexes all seven permitted domains by default (skipping any domain without macOS permission during a default sync with a warning, and failing closed when explicitly requested via `--domain`): full **Conversation** history (leaving out self-chats and any Conversation listed in `ml.searchExcludeConversations`) sliced on 3-hour pauses / ~900 characters (hydrating the matching **Turns** within `[spanStart, spanEnd]` and tracking `cursor:messages` for incremental updates), downloaded local `.emlx` **Email** bodies (retrying incomplete **Emails** during explicit sync), Voice Memo embedded transcripts with automatic in-memory Parakeet Ultra transcription for untitled/untranscribed local recordings, enriched **Media Asset** metadata (captions, keywords, named **Persons**, **Albums**, places, scene/document labels, and Apple Photos Live Text OCR), **Events**, **Reminders**, and **Contact Cards**. Once initialized, `cobble search` automatically runs an incremental catch-up sync across already-synced domains whenever a searched domain is older than `ml.searchAutoSyncAfterMinutes` (default `15`; pass `--no-sync` to skip), filters timestamps in SQLite with `--since` and `--before`, returns `search_index_not_ready` if no index exists yet, and warns when older than `ml.searchStaleAfterHours` (default `24`). Run `cobble search index sync --domain mail,memos` to retry incomplete bodies or transcripts for unchanged records.
- **Reranking is opt-in.** `--rerank` hydrates the top `3 × --limit` hits (at least 20, at most 50), asks Decision 3.0 mini whether each answers the query, adds `rerankScore`, and orders by it while `score` stays the vector similarity. It never downloads the model; if the classifier is uncached, fails, or passes `ml.searchRerankTimeoutSeconds` (default `30`), the command exits `0` with vector-ordered results and a `warnings` entry.
- **Media is opt-in.** `--include-media` on `cobble search index sync` or `rebuild` also embeds Voice Memos audio and `512 px` Media Asset previews with the EmbeddingGemma 2 Audio and Vision encoders (on the GPU, in the same vector space as text), so a recording with no transcript or a photo with no caption is found by a plain-words query. Media is staged into owner-only temporary directories that are removed after each batch; only the vector and a SHA-256 digest reach the index. An item with both text and media is ranked by the normalized mean of its two vectors. `cobble ml warm --models embeddings-media` downloads these models ahead of time; a default `warm` leaves them out.
- **Scope Tokens apply.** Under `COBBLE_SCOPE_TOKEN`, search, sync, and status cover only the domains and accounts the token grants at `r`; naming an ungranted `--domain` or `--account` returns `scope_denied`. `cobble search index rebuild` is owner-only.
- **After a model update,** `search_index_vector_space_mismatch` means the stored vectors came from a different model revision: run `cobble search index rebuild`.
- The domain commands `cobble mail search`, `cobble messages search`, and `cobble photos query` stay exact and live; they take no semantic flags.

## Read and manage Reminders

```bash
cobble reminders today
cobble reminders now
cobble reminders lists
cobble reminders create --title "Review stage plot" --list "Projects" --due tomorrow --tag ops --url "https://example.com/plot" --dry-run
```

Reads return canonical 36-character uppercase UUIDs. Summary responses clip `notes` to 500 characters and report `openSubtaskCount` when available. Use `--view full` for full notes and inline `subtasks`. Pass `--dry-run` on `create`, `update`, `move`, or container commands to inspect resolved containers and `changes` before saving.

## Read Calendar and Contacts

```bash
cobble calendar calendars
cobble calendar today
cobble calendar events --from 2030-01-14 --to 2030-01-20 --all-calendars
cobble contacts find "Example Organization" --limit 10
cobble contacts duplicates
```

Give `get` an ID copied from the corresponding results. For an Event in a recurring series, use the full Occurrence ID. Check Calendar coverage before relying on an agenda, and use `--dry-run` to review Calendar or Contacts changes before saving.

## Browse, export, and curate Photos

```bash
cobble photos libraries
cobble photos query --text "harbor" --favorite --limit 10
cobble photos query --scope personal --min-bytes 1000000 --sort size --limit 10
cobble photos get <asset-id>
cobble photos duplicates --verify-hash --limit 10
cobble photos export <asset-id> --variant preview --out ./previews
cobble photos import ./incoming --album "Review" --dry-run
```

Reads need Full Disk Access. Use `libraries --search-root` to discover Photo Libraries and `libraries --library <path>` to inspect a specific bundle. `query`, `get`, `albums`, `people`, and `duplicates` also accept `--library`. `export`, `import`, `edit`, `album`, and `people --export-crops` need Photos Read/Write access and Full Disk Access to verify the System Photo Library. There is no `delete`; gather candidates in a user Album and delete them in Apple Photos. See `cobble photos --help` for subcommands.

`query` includes all asset scopes by default. Use `--scope` for one scope, `--shared` for Shared Album and syndicated assets, or `--no-shared` for personal assets. `--min-bytes` and `--max-bytes` are inclusive and skip assets of unknown size. `--sort size` lists the largest originals first. Pass the top-level `nextCursor` to `--cursor` with the same options for the next page.

`duplicates` groups visible personal Media Assets by matching original size, dimensions, media kind, and video duration. `--verify-hash` confirms byte equality by hashing local originals, and `--include-perceptual` adds uncovered near-duplicate groups Apple Photos records without double-counting exact matches. The byte total covers every matching group, including those beyond `--limit` (`--all` returns them).

`cobble photos people` lists named Persons by default. Add `--include-unnamed` (both named and unnamed) or `--unnamed-only` (Face Clusters only) with `--min-faces 3 --samples 2` to list recurring unnamed Face Clusters with representative Media Asset IDs, then pass a cluster UUID to `query --person <uuid>`. Face detections in `get <id>` include `clusterId` when Photos has grouped the face.

Add `--export-crops ./crops` to save deduplicated face crops from the verified System Photo Library. Offline, it skips degraded local thumbnails and reports any sample shortfall in top-level `warnings`. `--download` allows iCloud downloads, `--timeout` sets the per-preview limit, and `--include-context` saves the full preview beside each crop.

Pipe results from search, query, scoring, or photo classification to `cobble photos album add "Review" --stdin --dry-run` to preview membership changes for an existing user Album. After reviewing the Media Assets in Photos, preview per-asset metadata changes with `cobble photos edit --jsonl edits.jsonl --dry-run`. See the [photos Shipped Skill](skills/photos/SKILL.md#review-model-results-in-an-album).

## Transcribe audio and video

```bash
cobble transcribe recording.m4a
cobble transcribe recording.m4a --view full --words
cobble transcribe --diarize --format srt --out-dir ./captions interview.mov conversation.m4a
cobble transcribe --memo 42
cobble transcribe --voicemail A1B2C3D4-E5F6-4789-ABCD-0123456789AB
```

`cobble transcribe` accepts macOS-supported audio and video files (including AMR, WAV, M4A, MP3, FLAC, CAF, QTA, MP4, and MOV) and runs Parakeet Ultra on-device by default. Add `--engine apple` to use Apple's on-device SpeechTranscriber in the Mac's current language. `--diarize` uses the default engine. Local files require no macOS privacy grants. `--memo` resolves a Voice Memo under `memos:r`, while `--voicemail` resolves a Voicemail UUID through the Permission Host under `voicemail:r` (`--direct` refused). The default engine runs in `cobble-ml`, which `scripts/install-macos.sh` installs beside `cobble` unless you pass `--no-ml`; without it, `cobble transcribe` returns `capability_not_built` and `--engine apple` still works. The first run can download the selected engine's models. `--offline` requires them to be present locally. See `cobble transcribe --help` for output formats and model options.

Inline output defaults to `summary`. Use `--view full` for timed `segments` and `--words` for word-level timestamps in either view. Caption exports and cached transcripts retain the segments in either view.

With the **Model Listener** installed (`cobble ml listener install`), a plain `cobble transcribe` sends each file's bytes to the listener's warm Parakeet Ultra and prints the same results, exports, and spill receipts. Runs with `--diarize` or `--offline`, and files over 100 MB, use a one-shot `cobble-ml` process instead.

## Speak, score, and classify with local models

```bash
cobble speak --out reply.wav "Your order is ready."
cobble speak --model kokoro-v3 --voice af_heart --out reply.caf --text-file script.txt
cobble photos score --labels "a photo of a receipt,a photo of a whiteboard" --since 30d --threshold 0.2
cobble classify --schema choice --options '["receipt","invoice","note"]' --text "Total due 42.00"
cobble ml warm --models asr,tts
cobble ml listener install
```

Every model runs on-device in `cobble-ml`, never in `cobble` or `Cobblesmith.app` ([ADR 0013](docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md)). The first use of a model downloads it to this Mac; `cobble ml warm` does that ahead of time, `cobble ml prune` removes model revisions the installed runtime no longer uses, and `--offline` on any of these commands refuses to download.

- **`cobble speak`** writes speech to `--out` as 16-bit PCM `wav` or Opus in a `caf` container (the default for a `.caf` path) and prints a receipt with `path`, `format`, `model`, `voice`, `durationSeconds`, and `bytes`. Audio never goes to stdout, and `mp3` and `aac` are refused. The default model is Phonon 31m; `--model kokoro-v3` selects Kokoro v3. `--kokoro-folded` (or `"ml": {"kokoroFoldedGenerator": true}` in `~/.config/cobble/config.json`) asks for Kokoro's folded generator; the pinned FluidAudio `0.18.5` has none, so the request runs on standard Kokoro v3.
- **Text-to-speech is opt-in.** Build it with `bash scripts/install-macos.sh --with-tts` or `swift build -c release --product cobble-ml --traits MLAudioTTS`. The trait turns on FluidAudio's `TTS` trait, which links `LuxTtsG2pResources` (pronunciation data under GPL-3.0-or-later and CC-BY-SA-4.0) into `cobble-ml` alone. A default build contains none of it, and `cobble speak` then returns `capability_not_built` with the rebuild command; `cobble schema speak` works in every build.
- **`cobble photos score`** prints one read-only **Label Score** per Media Asset and label from SigLIP 2 and changes nothing in the Photo Library. See the [photos Shipped Skill](skills/photos/SKILL.md).
- **`cobble classify`** answers a `choice`, `noul` (yes or no), or `score` question with Decision 3.0 mini and prints every option's probability. Use `--photo-id <id>` to classify Media Assets from the System Photo Library. This mode requires `photos:r` when using a Scope Token and returns a Media Asset ID with each result.
- **`cobble ml listener install|uninstall|status`** manages the **Model Listener**, a loopback-only service on `127.0.0.1:30000` that macOS starts when a local client connects and that exits when idle. It serves `POST /v1/embeddings`, `POST /v1/audio/speech`, `POST /v1/audio/transcriptions` (multipart upload, 100 MB cap), and `POST /v1/classify`. `cobble classify` sends text or image bytes, including preview bytes for `--photo-id`. `cobble speak` and plain `cobble transcribe` also reuse its loaded models. No command needs it: without a listener each run starts a one-shot `cobble-ml`.

The models are downloaded at runtime and are not part of this repository. Their licenses, as listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md#runtime-downloaded-model-licenses):

| Model | Used by | License of the weights |
| --- | --- | --- |
| Parakeet Ultra | `cobble transcribe`, `/v1/audio/transcriptions` | CC-BY-4.0 |
| Nemotron 3 | `cobble transcribe --diarize` | NVIDIA Open Model License |
| Phonon 31m (`MLAudioTTS`) | `cobble speak`, `/v1/audio/speech` | Apache-2.0 |
| Kokoro v3 (`MLAudioTTS`) | `cobble speak --model kokoro-v3` | Apache-2.0 |
| EmbeddingGemma 2 | `/v1/embeddings` | Apache-2.0 per its model cards |
| SigLIP 2 Base-256 | `cobble photos score` | Apache-2.0 |
| Decision 3.0 mini | `cobble classify` | Apache-2.0 |

## Browse and export Voice Memos

```bash
cobble memos list --limit 20
cobble memos search "meeting"
cobble memos list --all --view full
cobble memos transcript 42 --view summary
cobble memos export 42 --out ./recording.m4a
```

`memos list` and `memos search` return up to 25 recordings by default. Use `--limit` to change the cap or `--all` for all matches. Use `--view full` to include `uniqueId` when available.

`memos transcript` reads Apple's embedded transcript, tagged `apple_tsrp`. It defaults to `full` with timed `segments`. The summary view gives you the transcript text without segments. Transcript and export accept a recording ID or UUID. Download iCloud-only recordings in Voice Memos before using commands that need their audio. Voice Memos commands require Full Disk Access for `Cobblesmith.app`, or for the calling terminal with `--direct`. See `cobble memos --help` for subcommands.

## Development

Build, test, and lint from the repository root on macOS:

```bash
swift build
swift test
swiftlint lint --strict
```

Optional local Xcode agent skills (`swiftui-specialist`, `swiftui-whats-new-27`, `device-interaction`, `modernize-tests`, `xctrace`) are intentionally excluded from git under Apple's Xcode license; export them locally on macOS with `xcrun agent skills export --output-dir <dir>` and copy any you want into `.agents/skills/` (with symlinks in `.claude/skills/`).

## License

Licensed under the [MIT License](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party dependency and skill notices.

See [AGENTS.md](AGENTS.md) for repository conventions and agent setup.
