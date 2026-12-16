# Cobblesmith

An agent-first, Swift-first macOS and Apple integration layer for people and coding agents, built on reliable open-source packages and native Apple frameworks with System Integrity Protection left enabled.

## Where it stands

One `cobble` executable builds on zero-dependency `SmithCore` (JSON envelopes, `DomainRegistry`, and Permission Host v2), `SmithIdentity` (shared **Contact Resolution**), `SmithSQLite` (shared read-only WAL-aware SQLite), `SmithVision` (bounded Apple Vision document recognition), and `SmithSubprocess` (deadline-bounded external launches), backed by one unified, auto-expiring warm `Cobblesmith.app` Permission Host over `$HOME/.local/state/cobble/permission-host.sock`. The Permission Host starts on demand, verifies both socket peers with `LOCAL_PEERTOKEN` + `Security.framework`, serializes mutations on independent per-domain **Write Lanes** while reads and `watch` streams run concurrently, expires after two idle hours (`hostIdleTimeout`, default `"2h"`), and releases any spawned secondary `Messages.app` instance after two idle hours (`messages.secondaryIdleTimeout`, default `"2h"`).

- `CobbleMessages` provides passive reads and watches and verified SIP-on writes through `cobble messages`. See the [messages Shipped Skill](skills/messages/SKILL.md).
- `CobbleVoiceMemos` provides read-only Voice Memos browsing, embedded transcripts, and export through `cobble memos`. `cobble` also runs Apple Speech transcription and Apple Foundation Models classification without third-party model downloads. See the [transcribe Shipped Skill](skills/transcribe/SKILL.md) and [ADR 0017](docs/adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md).
- The separate `cobble-ml` executable runs Parakeet Ultra transcription, neural voices via the opt-in `MLAudioTTS` trait, embeddings for `cobble search` (zero-plaintext meaning and exact-word search across five Apple domains: `messages`, `memos`, `photos`, `calendar`, and `reminders`), SigLIP 2 **Label Scores**, and Decision 3.0 mini classification. `cobble ml` manages downloaded models and the on-demand Mach XPC **Model Listener**. See the [search Shipped Skill](skills/search/SKILL.md) and [Speak, score, and classify with local models](#speak-score-and-classify-with-local-models).
- `CobbleCalendar` provides Apple Calendar inventory, agenda and search reads, and Event writes through `cobble calendar`. See the [calendar Shipped Skill](skills/calendar/SKILL.md).
- `CobbleContacts` provides Apple Contacts listing, filtering, duplicate detection, full-card reads, and card writes through `cobble contacts`. Successful deletes return a readable pre-delete `card` snapshot. See the [contacts Shipped Skill](skills/contacts/SKILL.md).
- `CobbleReminders` (with `CReminderKit`) provides read-only SQLite `list`, `get`, and `sidebar` queries and single-save `ReminderKit` writes through `cobble reminders`. See the [reminders Shipped Skill](skills/reminders/SKILL.md).
- `CobbleNotes` (with `CNotesScriptingBridge`) provides passive Apple Notes reads, search, and attachment export, guarded writes owned by Notes.app, and opt-in Shortcuts rich operations through `cobble notes`. See the [notes Shipped Skill](skills/notes/SKILL.md) and [ADR 0014](docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md).
- `CobblePhotos` provides read-only `SQLite3` System Photo Library browsing with scope and size filters, named Person and unnamed Face Cluster listings, plus PhotoKit exports, duplicate-checked imports, metadata updates, and user Album curation through `cobble photos`. See the [photos Shipped Skill](skills/photos/SKILL.md).
- `CobbleMaps` provides five `cobble maps` commands over Apple Maps: `search`, `get`, `directions` (transit by default, or walking, driving, and cycling, with up to 3 routes and a clickable `mapsUrl`), `departures`, and `look-around` street-level images. Its `CGeoServices` bridge supplies live station departures and free door-to-door transit directions where Apple Maps has coverage. Every `cobble maps` command runs in the caller's process without API keys, a macOS privacy grant, or a Permission Host connection. See the [maps Shipped Skill](skills/maps/SKILL.md) and [ADR 0019](docs/adr/0019-native-maps-transit-and-domain-pruning.md).
- `CobblePhone` provides strictly passive read-only macOS Call History reads (cellular, FaceTime Audio, and FaceTime Video) over WAL-aware `SmithSQLite`, with passive Contact Resolution and mandatory Permission Host routing (`--direct` refused), plus read-only Voicemail reads, bounded resumable search, Apple Embedded Transcripts, byte-copy audio export, and `cobble transcribe --voicemail`, through `cobble phone calls` and `cobble phone voicemail`. See the [phone Shipped Skill](skills/phone/SKILL.md).
- `CobbleScreen` discovers on-screen and offscreen windows by default and captures, records, or buffers them without changing focus. `screen capture` targets a window ID or `--app`/`--title` (capturing all matching windows), runs `SmithVision` OCR by default (`--no-ocr` to skip), and auto-saves into `$TMPDIR/cobble-screen/` when `--out` is omitted. `screen record` captures video-only clips up to 30 seconds, and `screen buffer` manages 15-second replay exports (`--stop` to export and stop in one shot). Commands run in the Permission Host; use `screen windows --on-screen` for visible-only windows and `screen.excludeApps` to exclude sensitive apps. See the [screen Shipped Skill](skills/screen/SKILL.md).

Both install routes deliver the Shipped Skills `calendar`, `contacts`, `maps`, `messages`, `photos`, `phone`, `notes`, `reminders`, `screen`, `search`, `transcribe`, and `cobblesmith-setup`. See the [architecture guide](docs/architecture.md), [glossary](GLOSSARY.md), and [architecture decisions](docs/adr/).

`cobble messages` has four reads (`list`, `get`, `search`, `watch`) and seven writes (`send`, `new`, `react`, `edit`, `unsend`, `update`, `load-attachment`). `cobble messages list` returns the newest 15 Conversations with their latest 3 Turns; `--unread`, `--owe`, `--with`, `--no-groups`, `--since` and `--before` combine, and `--owe` skips automated 1:1 senders, reporting the count in `warnings`. Time windows are half-open: `--before` is exclusive and a date-only `--before` includes that day. Every page holds at most 50 Messages per Conversation; `get ID --limit N` asks for more Turns. When a `list` preview is truncated, pass its `olderCursor` to `cobble messages get 'ID' --cursor` to continue.

Writes to an existing Conversation take its exact Conversation ID. `update ID... --read true|false` or `--muted true|false` sets one field per call, one Write Receipt per ID, and stops at the first outcome it cannot prove. `cobble messages load-attachment 'ID' --message 'MSG'` downloads an offloaded attachment. Use `cobble stop-host` to stop the warm Permission Host early (`cobble stop-host --force` for a wedged host and its secondary Messages instances). Add `--restart-messages` to quit and reopen primary Messages.app.

<!-- markdownlint-disable MD033 -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/cobblesmith-architecture-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/cobblesmith-architecture-light.svg" />
  <img alt="Cobblesmith architecture overview across Apple domains, Permission Host v2, SmithCore, and the cobble CLI" src="docs/assets/cobblesmith-architecture-light.svg" />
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

Run `cobble doctor` to check the install, privacy grants, and Reminders runtime selector health without prompting. Calendar commands and Reminders writes need Full Access. For a `write_only` or `denied` grant, follow the reported remediation. For an `add_only` or `denied` Photos grant, enable Full Access in System Settings > Privacy & Security > Photos. Notes, Photos, and Reminders SQLite reads use Full Disk Access, as do Messages and Voice Memos reads. Reminders writes and `reminders deleted` need Reminders Full Access instead.

Compare the reported `version` with the checkout and the reported `commit` with `git rev-parse --short=12 HEAD`.

## JSON output

Every local caller runs as the Mac owner over the verified same-user Unix domain socket (`LOCAL_PEERTOKEN` + `Security.framework`).

Lists, lookups, and writes emit one JSON document with top-level `results` and one item per line. Fields such as `warnings` and `nextCursor` appear at the top level when present. Commands such as `doctor` and `search index status` emit a single flat JSON object. `messages watch` emits one JSON object per frame.

Every command emits one fixed JSON shape per verb (`list` returns compact fields; `get` returns full detail). Missing booleans mean `false`, missing arrays mean `[]`, and missing optional keys mean absent (`nil`). Explicit `false` and empty strings carry information, such as unavailable local audio and a silent recording.

A batch that has failed items exits `5` with per-item results. A fatal error returns a top-level `error` object. On exit `5`, check which key is present before retrying.

## Read and write Notes

```bash
cobble notes accounts
cobble notes list --limit 10
cobble notes list --query "venue" --has checklists
cobble notes get <note-id> --wrap-untrusted
cobble notes create --title "Load-in plan" --body "Doors at 7"
cobble notes shortcuts status
```

Reads need Full Disk Access for `Cobblesmith.app`, never launch Notes.app, and refuse the body of a Locked Note. Basic writes also need Automation access to Notes. Markdown (including tables and Note Links), pinning, attachments, checklists, tags, and PDF export need the v2 helper Shortcut, which you install yourself with `cobble notes shortcuts install`. See the [notes Shipped Skill](skills/notes/SKILL.md).

## Read Call History

`cobble phone calls list` returns recent Calls newest first (cellular, FaceTime Audio, and FaceTime Video) and `cobble phone calls get <id>` returns one Call with location and blocking details. Reads run only inside the Permission Host under Full Disk Access and refuse `--direct`. See the [phone Shipped Skill](skills/phone/SKILL.md).

```bash
cobble phone calls list --direction missed --since 7d --limit 25
cobble phone calls list --contact "+14155550101"
cobble phone calls get A1B2C3D4-E5F6-4789-ABCD-0123456789AB
```

`cobble phone voicemail list|get|export` reads synced Voicemails, their inline Apple Embedded Transcripts, and local audio assets through the Permission Host, also refusing `--direct`. Search is folded into `cobble phone voicemail list --query` and is resumable: when line 1 carries `stoppedEarly: true`, pass `nextCursor` to `--cursor`. `voicemail_store_not_ready` (exit `5`) means Phone.app or FaceTime.app must be opened once. Pass `--wrap-untrusted` whenever reading transcripts or search snippets, so caller speech arrives fenced as untrusted content, and run `cobble transcribe --voicemail <uuid>` when Apple stored no Embedded Transcript.

```bash
cobble phone voicemail list --unread --limit 20
cobble phone voicemail list --query "appointment" --wrap-untrusted
cobble phone voicemail get A1B2C3D4-E5F6-4789-ABCD-0123456789AB --wrap-untrusted
cobble phone voicemail export A1B2C3D4-E5F6-4789-ABCD-0123456789AB --out ./voicemail.amr
cobble transcribe --voicemail A1B2C3D4-E5F6-4789-ABCD-0123456789AB
```

## Search across domains by meaning

```bash
cobble search index sync
cobble search "dentist receipt" --since 90d --limit 10
cobble search "sprint recap" --domain messages --no-sync
cobble search "did the landlord confirm the repair date" --since 30d --rerank
cobble search index status
cobble search index sync --domain memos,photos --include-media
cobble search index rebuild
```

`cobble search` ranks items across five Apple domains (`messages`, `memos`, `photos`, `calendar`, and `reminders`; use `cobble contacts list` for **Contact Cards**). The **Semantic Index** at `~/.local/state/cobble/semantic-index.sqlite` (owner-only `0600`, excluded from backups) combines vectors from `cobble-ml` with Keychain-keyed exact-word tokens in contentless FTS5. The index stores zero plaintext source content. Results are read live through the Permission Host, so deleted items drop out. See the [search Shipped Skill](skills/search/SKILL.md).

- **Sync once, then search directly.** `cobble search index sync` indexes all five permitted domains by default (skipping any domain without macOS permission during a default sync with a warning, and failing closed when explicitly requested via `--domain`): full **Conversation** history (leaving out self-chats and any Conversation listed in `ml.searchExcludeConversations`) sliced on 3-hour pauses / ~900 characters (hydrating the matching **Turns** within `[spanStart, spanEnd]` and tracking `cursor:messages` for incremental updates), Voice Memo embedded transcripts with automatic in-memory Parakeet Ultra transcription for untitled/untranscribed local recordings, enriched **Media Asset** metadata (captions, keywords, named **Persons**, **Albums**, places, scene/document labels, and Apple Photos Live Text OCR), **Events**, and **Reminders**. Once initialized, `cobble search` automatically runs an incremental catch-up sync across already-synced domains whenever a searched domain is older than `ml.searchAutoSyncAfterMinutes` (default `15`; pass `--no-sync` to skip), filters timestamps in SQLite with `--since` and `--before`, returns `search_index_not_ready` if no index exists yet, and warns when older than `ml.searchStaleAfterHours` (default `24`). Run `cobble search index sync --domain memos` to retry incomplete transcripts for unchanged records.
- **Exact words contribute to the default ranking.** Schema v4 boosts slices that contain all query words. JSON `score` remains cosine similarity. When the exact-word key is locked or mismatched, a v4 query returns meaning-ranked results with a `warnings` entry. Sync checks the key before rebuilding a v3 index, so a locked Keychain leaves the old index intact. Run `cobble search index rebuild` with an unlocked Keychain to migrate explicitly. Add `--include-media` to restore audio and image coverage.
- **Reranking is opt-in.** `--rerank` hydrates the top `3 × --limit` hits (at least 20, at most 50), asks Decision 3.0 mini whether each answers the query, adds `rerankScore`, and orders by it while `score` stays cosine similarity. Reranking uses the cached model. Unavailability, failure, or a timeout at `ml.searchRerankTimeoutSeconds` (default `30`) returns the default order with a `warnings` entry.
- **Media is opt-in.** `--include-media` on `cobble search index sync` or `rebuild` also embeds Voice Memos audio and `512 px` Media Asset previews with the EmbeddingGemma 2 Audio and Vision encoders (on the GPU, in the same vector space as text), so a recording with no transcript or a photo with no caption is found by a plain-words query. Media is staged into owner-only temporary directories that are removed after each batch; only the vector and a SHA-256 digest reach the index. An item with both text and media is ranked by the normalized mean of its two vectors. `cobble ml warm --models embeddings-media` downloads these models ahead of time; a default `warm` leaves them out.
- **After a model update,** `search_index_vector_space_mismatch` means the stored vectors came from a different model revision: run `cobble search index rebuild`.
- The domain commands `cobble messages search` and `cobble photos list` stay exact and live; they take no semantic flags.

## Read and manage Reminders

```bash
cobble reminders list --overdue
cobble reminders list --window today --created-today
cobble reminders sidebar
cobble reminders create --title "Review stage plot" --list "Projects" --due tomorrow --tag ops --url "https://example.com/plot"
cobble reminders update 1A2B3C4D --completed true
```

Eleven commands cover Reminders: `list`, `get`, `tags`, `deleted`, `sharees`, `create`, `update`, `move`, `reorder`, `delete`, and `sidebar` (Reminder Lists, Sections, List Groups, Smart Lists, and Templates). `list` takes every filter and date window (`--window today|tomorrow|now|<N>d|<N>h`, `--overdue`, `--from`/`--to`) and returns one compact shape: notes clipped to 500 characters and open `subtasks` inline, 25 per page with `nextCursor`. `get` returns the full Reminder. Reads return canonical 36-character uppercase UUIDs. Writes apply immediately and return the verified record and its `changes`.

## Read Calendar and Contacts

```bash
cobble calendar calendars
cobble calendar list --from 2030-01-14 --to 2030-01-20 --all-calendars
cobble contacts list --query "Example Organization" --limit 10
cobble contacts duplicates
```

Give `get` an ID copied from the corresponding results. For an Event in a recurring series, use the full Occurrence ID. Check Calendar coverage before relying on an agenda; Calendar writes save immediately. For Contacts, inspect the card with `get` before updating or deleting it. Contacts writes have no `--dry-run` option.

## Browse, export, and curate Photos

```bash
cobble photos list --text "harbor" --favorite --limit 10
cobble photos list --scope personal --min-bytes 1000000 --sort size --limit 10
cobble photos get <asset-id>
cobble photos export <asset-id> --variant preview --out ./previews
```

All commands operate on the System Photo Library. Reads (`list`, `get`, `people`, `album list`) need Full Disk Access. `export`, `score`, `import`, `update`, and `album create|add|remove` need Photos Read/Write access (and `import` duplicate checks also need Full Disk Access). Gather deletion candidates in a user Album and let the owner review and delete them in Apple Photos. See `cobble photos --help` for subcommands.

`list` includes all asset scopes by default and returns compact pages (`originalFilename`, `sizeBytes`, `durationSeconds` on videos). Use `--scope` for one scope (`personal`, `shared_album`, or `syndicated`), `--min-bytes` / `--max-bytes` for inclusive size bounds, `--sort size` for largest originals first, and `--include-search-labels` for keywords, albums, named Persons, places, and search labels. Pass the top-level `nextCursor` to `--cursor` with the same options for the next page.

`cobble photos people` lists named Persons by default (`--kind named`). Pass `--kind unnamed` (Face Clusters only) or `--kind all` (both) with `--min-faces 3 --samples 2` to list recurring unnamed Face Clusters with representative Media Asset IDs, then pass a cluster UUID to `list --person <uuid>`. Face detections in `get <id>` include `clusterId` when Photos has grouped the face.

Inspect results from search, list, scoring, or photo classification and save the selected IDs. When asked to write, add the reviewed set to an existing user Album with `cobble photos album add "Review" --ids-from reviewed-ids.txt`. Save `get` output for each target before bulk `update --jsonl`. See the [photos Shipped Skill](skills/photos/SKILL.md#review-model-results-in-an-album).

## Transcribe audio and video

```bash
cobble transcribe recording.m4a
cobble transcribe --engine apple --language en-US --offline recording.m4a
cobble transcribe recording.m4a --timestamps --words
cobble transcribe --diarize --format srt --out-dir ./captions interview.mov conversation.m4a
cobble transcribe --memo 42
cobble transcribe --voicemail A1B2C3D4-E5F6-4789-ABCD-0123456789AB
```

`cobble transcribe` accepts macOS-supported audio and video, including AMR, WAV, M4A, MP3, FLAC, CAF, QTA, MP4, and MOV. Parakeet Ultra (`--engine fluid`) runs in `cobble-ml` by default and supports `--diarize`. `--engine apple` reads the original asset with Apple's on-device SpeechTranscriber and works with `--no-ml` installs. It uses the Mac's language unless you pass Apple-only `--language <bcp47>`. `--offline` requires a local Parakeet cache or an installed Apple speech language asset. Local files require no macOS privacy grants. `--memo` and `--voicemail` resolve recordings through the Permission Host. See `cobble transcribe --help` for output formats and model options.

Inline output returns plain `text` plus metadata (`file`, `durationSeconds` rounded to 1 decimal, and optional `memoId`, `voicemailId`, `title`). Pass `--timestamps` (or `--diarize`) for timed `segments` and `--words` for word-level timestamps. Caption exports and cached transcripts retain the segments.

With the **Model Listener** installed, plain Parakeet transcription sends up to 100 MB of audio bytes per file over Mach XPC, including offline requests. Diarization and larger audio files use a one-shot `cobble-ml` process.

## Speak, score, and classify with local models

```bash
cobble speak --out reply.wav "Your order is ready."
cobble speak --voice en_us_Miles --temperature 0.6 --out reply.caf --text-file script.txt
cobble photos score --labels "a photo of a receipt,a photo of a whiteboard" --since 30d --threshold 0.2
cobble classify --engine apple --schema choice --options '["receipt","invoice","note"]' --text "Total due 42.00"
cobble ml warm --models asr,tts
cobble ml listener install
```

Apple engines use macOS system assets. Third-party models live in the internal `CobbleMLRuntime` target and execute in `cobble-ml`. `cobble ml warm` downloads models ahead of time, `cobble ml prune` removes unused revisions, and `--offline` on model requests uses the local cache. See [ADR 0017](docs/adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md).

- **`cobble speak`** writes 16-bit PCM WAV or Opus CAF (to `--out` or a default `$TMPDIR/cobble-speak/speech-<timestamp>.<wav|caf>` file) using Phonon 31m (`en_us_Miles` default) and prints a receipt with `path`, `format`, `model`, `voice`, `durationSeconds`, and `bytes`. Pass `--voice <id>` to switch voices and `--temperature <float>` to tune sampling liveliness (defaults to the pack's `0.8`). Kokoro and native Apple TTS were retired, and the old `ml.kokoroFoldedGenerator` config key is ignored.
- **Neural text-to-speech is opt-in.** Build it with `bash scripts/install-macos.sh --with-tts` or `swift build -c release --product cobble-ml --traits MLAudioTTS`. The trait links FluidAudio's `LuxTtsG2pResources` (GPL-3.0-or-later and CC-BY-SA-4.0 pronunciation data) into `cobble-ml` alone. Neural voices return `capability_not_built` with the rebuild command on a default build.
- **`cobble photos score`** prints one read-only **Label Score** per Media Asset and label from SigLIP 2 and changes nothing in the Photo Library. See the [photos Shipped Skill](skills/photos/SKILL.md).
- **`cobble classify`** answers a `choice`, `noul` (yes or no), or `score` question. Decision 3.0 mini (`--engine d3`, the default) returns probabilities. `--engine apple` uses the Mac's available on-device Foundation Models system model and returns the winner without probability, bucket, or model revision fields. Both accept `--photo-id <id>` and `--jsonl`.
- **`cobble ml listener install|uninstall|status`** manages the **Model Listener**, a certificate-authenticated Mach XPC service that macOS starts on demand and that exits when idle. It keeps embeddings, neural voices, Parakeet Ultra, and Decision 3.0 mini warm. Ad-hoc installs use one-shot `cobble-ml` and return `listener_signing_required` if you request the listener. Upgrading with ad-hoc signing or `--no-ml` removes the previous listener job and plist. `cobble doctor` and `cobble ml listener status` check job status without waking a dormant service. The previous HTTP endpoints and port were retired.

The models are downloaded at runtime and are not part of this repository. Their licenses, as listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md#runtime-downloaded-model-licenses):

| Model | Used by | License of the weights |
| --- | --- | --- |
| Parakeet Ultra | `cobble transcribe --engine fluid` | CC-BY-4.0 |
| Nemotron 3 | `cobble transcribe --diarize` | NVIDIA Open Model License |
| Phonon 31m (`MLAudioTTS`) | `cobble speak` (`phonon31m`) | Apache-2.0 |
| EmbeddingGemma 2 | `cobble search` | Apache-2.0 per its model cards |
| SigLIP 2 Base-256 | `cobble photos score` | Apache-2.0 |
| Decision 3.0 mini | `cobble classify` | Apache-2.0 |

## Browse and export Voice Memos

```bash
cobble memos list --limit 20
cobble memos list --query "meeting"
cobble memos get 42
cobble memos export 42
cobble memos export 42 --out ./recording.m4a
```

`memos list` returns up to 25 recordings by default (filter with `--query`, `--folder`, `--since`, `--deleted`, `--limit`, or `--all`), reporting `durationSeconds`, `local`, and `hasTranscript`.

`memos get` reads recording metadata plus Apple's inline **Embedded Transcript** (`transcript`, omitted when unavailable or empty) without running local STT; run `cobble transcribe --memo <id|query>` when you need local STT. `memos export` copies the original audio read-only (`--out` is optional and defaults to `$TMPDIR/cobble-memos/<id>-<sanitized-title>.m4a`, returning `path` and `bytes`). Get and export accept a recording ID or UUID. Download iCloud-only recordings in Voice Memos before using commands that need their audio. Voice Memos commands require Full Disk Access for `Cobblesmith.app`, or for the calling terminal with `--direct`. See `cobble memos --help` for subcommands.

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
