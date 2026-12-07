# Upstream Donors

`CobbleReminders` and `CReminderKit` adapt MIT-licensed query, serialization, `EventKit`, and `ReminderKit` patterns directly onto Apple system frameworks with zero external SwiftPM dependencies added for Reminders (see [CODING_STANDARDS.md](CODING_STANDARDS.md) and [ADR 0008](docs/adr/0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md)). Full license texts are preserved in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Pinned Donor Commits and Source Map

| Upstream Repository | License | Pinned Commit | Upstream Files / Symbols | Target Files in `Cobblesmith` | Adaptation Summary |
| --- | --- | --- | --- | --- | --- |
| [`viticci/remctl`](https://github.com/viticci/remctl) | MIT | `074c9e63682f9225682c5ba3f4fed5870a8836bf` | `remctl` (`L500-2892`, `L5371-5595`), `remctl_serialization.py` (`L1-523`), `remctl_smart_lists.py` (`L1-656`), `remctl_images.py` (`L64-158`), `remctl_runtime.py` (`L202-308`), `remctl-bridge.swift` (`L145-1036`), `remctl-private.m` (`L909-2770`, excluding grocery categorization) | `Sources/CReminderKit/CReminderKitBridge.m`, `Sources/CReminderKit/REMPrivateOperations.m`, `Sources/CobbleReminders/Reads/{RemindersSQLiteReader,RemindersSQLiteMetadata,RemindersAttachmentResolver,SmartListFilterCodec+Decoding,LimitedEventKitReader}.swift`, `Sources/CobbleReminders/Writes/Public/{EventKitReminderMapping,EventKitRecurrenceMapping,RecurrenceBuilder,LocationTriggerResolver}.swift`, `Sources/CobbleReminders/Writes/Private/{SmartListFilterCodec,ReminderURLValidator,RemindersThreePhaseCoordinator,RemindersMoveCoordinator,ReminderAppearanceCatalog}.swift` | Ported SQLite codecs, `SHA-512` 16 MiB attachment verification, Smart List UTF-8 JSON / keyed-archive filter codec, URL scheme/host validator, `EventKit` ordinal recurrence & `CLGeocoder` checks, degraded `EventKit` fallback, `ReminderKit` private mutations, partial-create receipts, and clone-verify-delete moves behind `Sendable` Swift types and `NSError **` boundaries. |
| [`omarshahine/apple-pim`](https://github.com/omarshahine/apple-pim) | MIT | `ac0bcb57edc43c36242a73df81045ecac934cfb0` | `swift/Sources/ReminderCLI/ReminderStore.swift` (`L35-719`), `swift/Sources/ReminderCLI/PrivateWrites.swift` (`L1-626`), `swift/Sources/ReminderKitShim/`, `swift/Sources/PIMConfig/` | `Sources/CReminderKit/include/CReminderKitBridge.h`, `Sources/SmithCore/SmithConfig.swift`, `Sources/CobbleReminders/Reads/{RemindersSQLiteDatabase,RemindersSQLiteContainers,RemindersAccessPolicy}.swift`, `Sources/CobbleReminders/Writes/Private/{ReminderPrivatePlan,LiveCRKRemindersPrivateStore}.swift` | Adapted read-only `SQLite3` connection wrapper (`SQLITE_OPEN_READONLY`, `PRAGMA query_only = 1`), dynamic `Z_PRIMARYKEY` entity & relationship column discovery, `REMMembership` resolution, fail-closed list allow/block scoping, and single-level Subtask / single-save preflight checks. |
| [`johnmatthewtennant/reminderkit-cli`](https://github.com/johnmatthewtennant/reminderkit-cli) | MIT | `00dca1caae350fcfb59ee4a6dfc6b93017b198ff` | `remkit-inspect.m` (`L1-186`), `reminderkit-generated.m` (`L823-826`, `L1543-1545`, `L1829-1883`, `L1977-1979`), `reminderkit-handwritten.m` (`L85-182`) | `Sources/CReminderKit/CReminderKitBridge.m`, `Sources/CReminderKit/REMPrivateOperations.m`, `Sources/CobbleReminders/RemindersRuntimeSupport.swift`, `Sources/CobbleReminders/Writes/Private/{RemindersContainerWriteCoordinator,RemindersWriteService+Groups}.swift` | Adapted metadata-only runtime selector inspector, canonical UUID normalization, ordinary `startDateComponents` read/write, ordinary **Section** container reorder (`cmdMoveSection`), and **List Group** container reorder/deletion (`cmdMoveGroup`, `cmdDeleteGroup`). |
| [`openclaw/remindctl`](https://github.com/openclaw/remindctl) | MIT | `7cae240978216c871bfc4e2127e5256c8903baa6` | `Sources/RemindCore/RemindersAuthorization.swift` (`L1-46`), `ReminderAlarmMutation.swift` (`L1-26`), `AsyncTimeout.swift` (`L1-190`), `EventKitStore.swift` (`L1-346`), `DateParsing.swift` | `Sources/SmithCore/LiveSystemEnvironment.swift`, `Sources/CobbleReminders/Writes/Public/{AsyncTimeout,ReminderAlarmMutation,LiveEventKitRemindersStore,RemindersDateParser}.swift` | Adapted Reminders TCC status mapping, targeted preservation of relative/geofence `EKAlarm`s during due-date edits, bounded async geocoder/store timeouts, and `-3002` shared-move / `calendar == nil` post-save guards. |
| [mattt/iMCP](https://github.com/mattt/iMCP/tree/7afac2669d005fa37351c498ec8bdf04e9d1b7c5) | MIT, Copyright (c) 2025 Mattt | `7afac2669d005fa37351c498ec8bdf04e9d1b7c5` | `App/Services/Phone.swift`, `App/Services/Voicemail.swift`, and `App/Services/VoicemailStore.swift` | `Sources/CobblePhone/` | Adapted Call History and Voicemail store reference patterns. |

### iMCP License

```text
Copyright 2025 Mattt (https://mat.tt)

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

## CobbleNotes Donors

`CobbleNotes` and `CNotesScriptingBridge` adapt MIT-licensed patterns with zero external SwiftPM dependencies added for Notes (see [ADR 0014](docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md)). The target files are filled in by the read and write slices of [the design](docs/designs/cobble-notes.md).

| Upstream Repository | License | Pinned Commit | Target Files in `Cobblesmith` | Adaptation Summary |
| --- | --- | --- | --- | --- |
| [`mattt/TopoText`](https://github.com/mattt/TopoText) (`0.4.1`) | MIT | `2d0172dd480c43da0f0ce4eab5d37e7dd8a2d13c` | `Sources/CobbleNotes/Decoding/{NotesProtobufWire,NotesGzip,NotesDocumentDecoder,NotesTableDecoder,NotesMarkdownRenderer}.swift`, `Sources/CobbleNotes/SQLite/NotesSchemaResolver.swift` | Wire protobuf reader, gzip inflation, UTF-16 attribute-run, checklist and style decoding, CRDT table ordering, and dynamic schema checks, without its SQLite opener, unconditional `immutable=1` fallback, or experimental editor. |
| [`Ehrax/notes-cli`](https://github.com/Ehrax/notes-cli) | MIT | `29dfcf2d40f2194e859db6e817052c2849510590` | `Sources/CNotesScriptingBridge/{CNotesScriptingBridge.m,Internal/NotesSDEFDeclarations.h,include/CNotesScriptingBridge.h}` | `ScriptingBridge` note creation that avoids the lazy-folder crash and the folder-move deletion hazard, with exact object ID lookups, non-interactive sends, a bounded timeout, and error capture. |
| [`sweetrb/apple-notes-mcp`](https://github.com/sweetrb/apple-notes-mcp) | MIT | `9afde30ad9e656059732df0fb6c9adc1482e5ee6` | `Sources/CobbleNotes/Decoding/NotesAudioTranscriptDecoder.swift`, `Sources/CobbleNotes/Reads/{NotesAttachmentResolver,NotesSearchEngine}.swift` | Audio recording word-segment transcript decoding, inline hashtag and note-link attachment handling, and `Media`, `FallbackImages`, `FallbackPDFs` and `Previews` attachment path resolution, rewritten in Swift with no-follow containment inside the Notes container. |
| [`mattt/iMCP`](https://github.com/mattt/iMCP) | MIT | `7afac2669d005fa37351c498ec8bdf04e9d1b7c5` | `Sources/CobbleNotes/Reads/NotesSearchEngine.swift`, `Sources/CobbleNotes/Writes/NotesHTMLFormatter.swift` | Search scan budgets with early-stop reporting, three-state link status, and plain-text-to-HTML escaping. |
