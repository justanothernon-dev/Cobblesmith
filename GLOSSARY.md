# Cobblesmith

Cobblesmith is an agent-first, Swift-first macOS integration layer for Apple apps and media, operating with System Integrity Protection enabled.

## Platform & Identity

**Contact Card**:
A saved person or organization record in Apple Contacts carrying display names and one or more **Handles**.
_Avoid_: Entry, profile

**Contact Resolution**:
Matching a **Handle** to a **Contact Card** display name, or matching a name query to candidate **Contact Cards** and their normalized **Handles**, without guessing when multiple cards match.
_Avoid_: Enrichment, fuzzy match

**Permission Host**:
The signed macOS application bundle that owns privacy approvals on behalf of `cobble` so behavior does not depend on which terminal or agent launched the command.
_Avoid_: Wrapper app, daemon, Write host

**Write Lane**:
An independent, per-domain serial execution queue inside the **Permission Host** that orders writes for one Apple app domain without blocking reads, watches, or writes to other Apple apps.
_Avoid_: Global write lock, mutex, write host

**Scope Token**:
An opaque `cbl_`-prefixed credential passed in `COBBLE_SCOPE_TOKEN` whose SHA-256 digest in `~/.config/cobble/scopes.json` (`0600`) restricts an agent or session to declared domains, capability levels, and optional accounts.
_Avoid_: API key, bearer token, session cookie

**Shipped Skill**:
An agent skill that this repository distributes with `cobble`, kept in `skills/` and installed beside the **Permission Host** so it always matches the installed binary. Opening this repository does not load it as a project skill.
_Avoid_: Project skill, bundled skill

**Write Receipt**:
The structured evidence returned for each item in a `cobble` write, reporting whether the change was proven, left as an **Uncertain Write**, previewed, or skipped.
_Avoid_: Confirmation, ack

**Uncertain Write**:
A write that reached an Apple app or system store whose final state could not be proven cleanly (such as an unverified readback, a partially applied write, a reply attached to the wrong **Thread Root**, or an **Email** left in Outbox or filed under the wrong **Mail Account**), which must be inspected before retrying.
_Avoid_: Failed send, retryable error

**Handle**:
A raw phone number or email address used to address a person in Apple Messages, Apple Mail, Phone, or FaceTime before **Contact Resolution**.
_Avoid_: Address, raw sender

## Messages

**Conversation**:
A one-to-one or group messaging channel in Apple Messages.
_Avoid_: Thread, chat, room

**Message**:
A single sent or received entry inside a **Conversation**.
_Avoid_: Text, item, row

**Turn**:
A contiguous sequence of **Messages** from one sender inside a **Conversation** with no intervening message from another sender.
_Avoid_: Burst, run, group

**Thread Root**:
The earliest **Message** that started a reply chain inside a **Conversation**; nested replies anchor to the **Thread Root**.
_Avoid_: Grandparent, master message

**Reaction**:
An emoji or standard tapback response attached to one specific **Message**.
_Avoid_: Tapback

## Calendar

**Calendar Source**:
The backing account or store (such as iCloud, Google, or local Mac) that owns one or more **Calendars**, used to tell identically named **Calendars** apart.
_Avoid_: Provider, profile

**Calendar**:
A named collection of **Events** inside a **Calendar Source**.
_Avoid_: Account, list

**Event**:
A scheduled item on a **Calendar** with a start and end time or an all-day date range.
_Avoid_: Appointment, meeting, entry

**Occurrence**:
One concrete dated instance of a recurring **Event**, addressable on its own apart from the rest of its series.
_Avoid_: Instance, copy, slot

## Photos

**Photo Library**:
A library bundle managed by Apple Photos that stores **Media Assets**, **Albums**, and recognized **Persons**.
_Avoid_: Database, catalog, folder

**System Photo Library**:
The single **Photo Library** designated in Apple Photos settings that syncs with iCloud Photos and accepts exports and edits through macOS system services.
_Avoid_: Default library, active library

**Media Asset**:
A single capture in a **Photo Library** (such as a still image, video, Live Photo, or RAW+JPEG shot), which may comprise more than one underlying file such as a paired motion clip, RAW alternate, or edited render.
_Avoid_: Photo, item, file, row

**Album**:
A named user album (including its folder path) or iCloud Shared Album in a **Photo Library** that groups **Media Assets**, excluding rule-based Smart Albums.
_Avoid_: Folder, smart album, collection

**Person**:
A named human or pet recognized across **Media Assets** in a **Photo Library**, distinct from a **Contact Card** and excluding unnamed face detections.
_Avoid_: Contact, face, tag

**Face Cluster**:
An unnamed group of recurring face or pet detections in a **Photo Library**, addressable by its cluster UUID for filtering and crop export, distinct from a named **Person**.
_Avoid_: Unnamed person, face group, unknown face

## Reminders

**Reminder List**:
A named container in Apple Reminders within an account (such as iCloud or local Mac) that owns **Reminders** and optional **Sections**, and may sit inside a **List Group**.
_Avoid_: Calendar, folder, queue, smart list

**List Group**:
A named sidebar container in Apple Reminders that groups **Reminder Lists** within the same account.
_Avoid_: Folder, category, collection

**Section**:
A named heading inside a **Reminder List** (or custom **Smart List**) that groups **Reminders** by area without changing which **Reminder List** owns them.
_Avoid_: Bucket, column, group, tag

**Smart List**:
A saved filter view in Apple Reminders (built-in or custom) that dynamically surfaces matching **Reminders** across **Reminder Lists** rather than owning them.
_Avoid_: Saved search, dynamic list, view

**Reminder**:
An actionable task owned by a **Reminder List**, carrying completion state and optional dates, notes, priority, flag, urgent state, **Early Reminder**, alarms, recurrence, rich links, tags, or attachments.
_Avoid_: Todo, item, row, event

**Subtask**:
A child **Reminder** indented one level beneath a parent **Reminder** in the same **Reminder List**.
_Avoid_: Checklist item (for a Reminders Subtask; see Notes Checklist Item), step, nested thread

**Early Reminder**:
An advance-notice offset anchored to a **Reminder**'s due date in Apple Reminders, distinct from standalone time or location alarms.
_Avoid_: Pre-alarm, snooze, lead time

## Mail

**Mail Account**:
An account configured in Apple Mail (such as iCloud, Google, Exchange, or IMAP) that owns **Mailboxes** and sends **Emails** under its own identity.
_Avoid_: Profile, provider, inbox, Calendar Source

**Mailbox**:
A named container of **Emails** inside a **Mail Account** or stored locally on the Mac, including Inbox, Drafts, Sent, Archive, Trash, Outbox, and server-synced label containers.
_Avoid_: Folder, label, list, Album

**Email**:
A single sent or received item in a **Mailbox**, carrying headers, an optional locally downloaded body, and optional attachments.
_Avoid_: Message, mail, item, row

**Email Thread**:
A group of **Emails** linked into one conversation by Apple Mail, which may span multiple **Mailboxes**.
_Avoid_: Conversation, Thread Root, chain

**Draft**:
An unsent **Email** stored in a **Mail Account**'s Drafts **Mailbox** that leaves the Mac only when explicitly sent.
_Avoid_: Preview, unsent message, pending send

**Message-ID**:
The globally unique RFC header value that identifies one **Email** across servers and **Mailboxes**, used to link replies and verify sent **Emails**.
_Avoid_: Message id, GUID, row ID

**Sender**:
The **Handle** an **Email** is sent from.
_Avoid_: From address, raw sender, author

**Recipient**:
A **Handle** an **Email** is addressed to in its To, Cc, or Bcc fields.
_Avoid_: Address, participant, contact

## Phone

**Call**:
A cellular, FaceTime Audio, or FaceTime Video call record in macOS Call History (`ZCALLRECORD`), identified by its `ZUNIQUE_ID` string when present (or a local-only `pk-<n>` fallback excluded from cross-device indexing) and carrying direction (`incoming`, `outgoing`, or `missed`), duration, timestamp, service, and one or more remote **Handles**.
_Avoid_: Call log entry, recent

**Voicemail**:
A carrier voicemail or FaceTime audio or video message synced to the Mac (`ZSTOREDMESSAGE`), identified by its uppercase 36-character `ZRECORDUUID` UUID and carrying a sender **Handle**, timestamp, duration, read state, kind (`carrier`, `facetime_audio`, `facetime_video`, or `unknown`), **Voicemail Mailbox**, an optional local audio file, and an optional Apple **Embedded Transcript**.
_Avoid_: Voice message, visual voicemail, voice memo

**Voicemail Mailbox**:
The Phone app bucket holding a **Voicemail** (`inbox`, `blocked`, or `deleted`), distinct from an Apple Mail **Mailbox**.
_Avoid_: Folder, voicemail box

**Embedded Transcript**:
Speech text stored locally by Apple inside a media container or SQLite archive, carrying an explicit `source` key: `apple_tsrp` for Voice Memos, `apple_notes` for Apple Notes audio attachments, and `apple_voicemail` for macOS **Voicemails**.
_Avoid_: Caption, subtitle, generated transcript

## Local ML Runtime

**Model Listener**:
The opt-in loopback service inside `cobble-ml` that macOS starts on demand for embeddings, speech, transcription, and single or batch classification of text or image bytes (`POST /v1/classify`). It exits when idle, holds no macOS privacy approvals, and never serves Apple app data or file paths.
_Avoid_: **Permission Host**, model server, daemon, embedding server

**Semantic Index**:
The local store that `cobble` keeps of vectors, canonical keys, and metadata for meaning-based search across domains, holding no **Email** or **Message** body text. Readable results are fetched live through the **Permission Host** under the caller's **Scope Token**. `cobble search --rerank` can reorder them by a local model's `rerankScore`, which is never stored.
_Avoid_: Vector database, search cache, body index, embeddings store

**Label Score**:
A read-only number saying how strongly one **Media Asset** matches one text label, produced by a local model for the caller to act on. It changes nothing in the **Photo Library** and grants no access by itself.
_Avoid_: Tag, classification, keyword, **Scope Token**, confidence

## Notes

**Notes Account**:
A backing Apple Notes store (such as iCloud or local "On My Mac") that owns **Notes Folders** and **Notes**, addressed by its stable identifier or an optional configured alias.
_Avoid_: Mail Account, Calendar Source, profile

**Notes Folder**:
A named container inside a **Notes Account** that owns **Notes**, including system folders such as the default Notes folder and Recently Deleted.
_Avoid_: Mailbox, Album, Reminder List, directory

**Smart Folder**:
A saved tag or filter query in Apple Notes that surfaces matching **Notes** without owning them.
_Avoid_: Smart List, Smart Album, saved search

**Note**:
A rich document inside a **Notes Folder**, identified permanently across devices by its identifier.
_Avoid_: Memo, document, row, Reminder notes field

**Locked Note**:
A password-protected **Note** whose metadata `cobble` lists while refusing access to its body or attachments and any change to it.
_Avoid_: Encrypted note, private note, hidden note

**Note Section**:
A heading-delimited block inside a **Note** that content can be appended to.
_Avoid_: Section (a Reminders **Section**), paragraph, chapter

**Note Tag**:
An inline hashtag that is present in a **Note**'s body.
_Avoid_: Label, keyword, Person

**Note Link**:
An inline reference from one **Note** to another, resolved as found, missing, or unknown.
_Avoid_: Backlink, URL, hyperlink

**Checklist Item**:
A checkbox paragraph inside a **Note** with its own identifier and checked state.
_Avoid_: Subtask, Reminder, todo

**Note Attachment**:
A table, media file, scanned document, or drawing embedded in a **Note**.
_Avoid_: Media Asset, file, Email attachment

## Maps & Transit

**Place**:
A named point of interest or postal location returned by Apple `MapKit` (`MKMapItem`), carrying coordinates, compact address strings, and an optional reloadable **Place ID**.
_Avoid_: POI, venue

**Place ID**:
A reloadable Apple Maps identifier (`MKMapItem.Identifier.rawValue`, optionally prefixed with `place:` on location flags) that reloads one **Place** through `MKMapItemRequest`.
_Avoid_: Map ID, MUID, UUID

**Directions Result**:
A calculated walking, driving, or cycling itinerary between an explicit `--origin` and `--destination` returned by `MapKit` `MKDirections`, carrying resolved endpoints, distance, expected travel time, and turn-by-turn steps.
_Avoid_: Path, trip, route

**Transit Itinerary**:
A door-to-door public transit journey combining walking steps and scheduled transit legs (line, headsign, departure and arrival stops, times, and stop count), computed by opt-in Google Routes API v2 under `maps:paid`.
_Avoid_: Transit path, schedule

**Transit Feed**:
A keyless NYC MTA General Transit Feed Specification Realtime (GTFS-RT) protobuf feed (`api-endpoint.mta.info`) carrying live Subway, LIRR, or Metro-North arrivals or service alerts, resolved against cached static GTFS stop and station-complex data.
_Avoid_: Subway API, live stream, timetable

## Screen

**Capture Target**:
One macOS window selected by its window ID for a **Screen Snapshot**, **Window Recording**, or **Replay Buffer**.
_Avoid_: Display, full screen

**Screen Snapshot**:
A single JPEG or PNG image of a **Capture Target** published atomically to disk.
_Avoid_: Frame dump, screen grab

**Window Recording**:
A video-only recording of one **Capture Target** lasting up to 30 seconds.
_Avoid_: Screen cast, display video

**Replay Buffer**:
A **Permission Host** session that keeps up to 15 seconds of recent footage from one **Capture Target** for export while buffering continues.
_Avoid_: Live stream, continuous recording
