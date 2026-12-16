import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct PlacementFlags: ParsableArguments {
        @Flag(help: "Move to first position.") var first = false
        @Flag(help: "Move to last position.") var last = false
        @Option(help: "Place before this sibling ID.") var before: String?
        @Option(help: "Place after this sibling ID.") var after: String?

        var spec: ReminderPlacementSpec {
            ReminderPlacementSpec(first: first, last: last, beforeId: before, afterId: after)
        }
    }

    struct LocationFlags: ParsableArguments {
        @Option(help: "Location title.") var locationTitle: String?
        @Option(help: "Street address for geofence.") var locationAddress: String?
        @Option(help: "Geofence latitude.") var latitude: Double?
        @Option(help: "Geofence longitude.") var longitude: Double?
        @Option(help: "Geofence radius in meters.") var radius: Double?
        @Option(help: "Geofence proximity: arriving or leaving.") var proximity: String?

        var input: ReminderLocationInput? {
            guard locationTitle != nil || locationAddress != nil || latitude != nil || longitude != nil
                    || radius != nil || proximity != nil else {
                return nil
            }
            return ReminderLocationInput(
                title: locationTitle, address: locationAddress, latitude: latitude,
                longitude: longitude, radiusMeters: radius, proximity: proximity
            )
        }
    }

    struct AppearanceFlags: ParsableArguments {
        @Option(help: "Symbolic color name or #RRGGBB hex.") var color: String?
        @Option(help: "Official Apple Reminders emblem identifier.") var emblem: String?
        @Option(help: "Emoji badge.") var emoji: String?

        var input: ReminderListAppearanceInput? {
            if color == nil && emblem == nil && emoji == nil { return nil }
            return ReminderListAppearanceInput(color: color, emblem: emblem, emoji: emoji)
        }
    }

    /// Schedule, trigger, and content flags shared by `create` and `update`.
    struct ReminderFieldFlags: ParsableArguments {
        @Option(help: "Short actionable notes.") var notes: String?
        @Option(help: "Due date or timestamp.") var due: String?
        @Option(help: "Start date or timestamp.") var start: String?
        @Option(help: "Priority: none, low, medium, high.") var priority: String?
        @Flag(inversion: .prefixedNo, help: "Set or clear flagged state.") var flagged: Bool?
        @Flag(inversion: .prefixedNo, help: "Set or clear urgent alert state.") var urgent: Bool?
        @Option(help: "Early Reminder offset before the due date: 15m, 1h, 1d, 1w, 1mo.") var earlyReminder: String?
        @Option(name: .customLong("alarm"), help: "Time alarm: offset (-15m) or timestamp.") var alarms: [String] = []
        @Option(name: .customLong("repeat"), help: "Recurrence rule, such as 'weekly fri'.") var recurrence: String?
        @Option(help: "Recurrence end date.") var repeatUntil: String?
        @Option(help: "Recurrence occurrence count.") var repeatCount: Int?
        @OptionGroup var location: LocationFlags
        @Option(help: "Section title or UUID.") var section: String?
        @Option(help: "Parent Reminder ID: nest as a Subtask.") var parent: String?
        @Option(name: .customLong("url"), help: "Rich link URL to add.") var urls: [String] = []
        @Option(name: .customLong("subtask"), help: "Child Subtask title or JSON object.") var subtasks: [String] = []
        @Option(name: .customLong("image"), help: "Image file path to attach.") var images: [String] = []
        @Option(help: "Sharee ID or me.") var assign: String?
        @Option(help: "Contact Card or Handle for a When Messaging trigger.") var messagingContact: String?
    }

    struct Create: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Create a Reminder.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "Reminder title.") var title: String
        @Option(help: "Destination Reminder List title or UUID.") var list: String?
        @Option(help: "Account name.") var account: String?
        @OptionGroup var fields: ReminderFieldFlags
        @Option(name: .customLong("tag"), help: "Synced tag.") var tags: [String] = []
        @OptionGroup var placement: PlacementFlags

        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            var request = ReminderCreateRequest(title: title)
            (request.list, request.account, request.section, request.parentId) = (list, account, fields.section,
                                                                                    fields.parent)
            (request.notes, request.due, request.start) = (fields.notes, fields.due, fields.start)
            (request.priority, request.flagged, request.urgent) = (fields.priority, fields.flagged, fields.urgent)
            (request.earlyReminder, request.alarms, request.recurrence) = (fields.earlyReminder, fields.alarms,
                                                                           fields.recurrence)
            (request.recurrenceUntil, request.recurrenceCount) = (fields.repeatUntil, fields.repeatCount)
            (request.location, request.urls, request.tags) = (fields.location.input, fields.urls, tags)
            request.subtasks = try fields.subtasks.map(ReminderSubtaskDraft.parse)
            request.imagePaths = fields.images.map { WarmHostInvocation.resolvePath($0, host: host) }
            (request.assign, request.messagingContact) = (fields.assign, fields.messagingContact)
            request.placement = placement.spec.isSpecified ? placement.spec : nil
            return try await service.create(request)
        }
    }

    struct Update: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change, complete, or reopen one or more Reminders.",
            discussion: """
            --title, --notes, --subtask, and --image apply to one Reminder only. --completed true|false runs on \
            its own. Repeat --clear to remove fields; --clear tags or --clear urls with --add-tag or --url replaces.
            """
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder UUIDs, URIs, or >=8-char hex prefixes.") var ids: [String]
        @Option(help: "New title.") var title: String?
        @Option(help: "true completes; false reopens.") var completed: Bool?
        @OptionGroup var fields: ReminderFieldFlags
        @Option(name: .customLong("add-tag"), help: "Synced tag to add.") var addTags: [String] = []
        @Option(name: .customLong("remove-tag"), help: "Synced tag to remove.") var removeTags: [String] = []
        @Option(name: .customLong("clear"), help: """
        Field to remove: notes, due, start, alarms, early-reminder, repeat, location, section, parent, urls, \
        tags, assignee, messaging-contact.
        """) var clear: [ReminderClearField] = []

        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.update(targets: ids, changes(host: host), completed: completed)
        }

        func changes(host: WarmHostInvocation?) throws -> ReminderUpdateRequest {
            let clears = Set(clear)
            if clears.contains(.earlyReminder), fields.earlyReminder != nil {
                throw SmithError(
                    code: "conflicting_flags", message: "Pass either --early-reminder or --clear early-reminder.",
                    exitCode: .usageError
                )
            }
            var request = ReminderUpdateRequest()
            (request.newTitle, request.notes, request.clearNotes) = (title, fields.notes, clears.contains(.notes))
            (request.priority, request.flagged, request.urgent) = (fields.priority, fields.flagged, fields.urgent)
            (request.section, request.clearSection) = (fields.section, clears.contains(.section))
            (request.parentId, request.promoteToTopLevel) = (fields.parent, clears.contains(.parent))
            (request.assign, request.unassign) = (fields.assign, clears.contains(.assignee))
            (request.messagingContact, request.clearMessagingContact) = (fields.messagingContact,
                                                                         clears.contains(.messagingContact))
            (request.due, request.clearDue) = (fields.due, clears.contains(.due))
            (request.start, request.clearStart) = (fields.start, clears.contains(.start))
            (request.alarms, request.clearAlarms) = (fields.alarms, clears.contains(.alarms))
            request.earlyReminder = clears.contains(.earlyReminder) ? "clear" : fields.earlyReminder
            (request.recurrence, request.clearRecurrence) = (fields.recurrence, clears.contains(.repeat))
            (request.recurrenceUntil, request.recurrenceCount) = (fields.repeatUntil, fields.repeatCount)
            (request.location, request.clearLocation) = (fields.location.input, clears.contains(.location))
            if clears.contains(.urls), !fields.urls.isEmpty {
                request.replaceURLs = fields.urls
            } else {
                (request.addURLs, request.clearURLs) = (fields.urls, clears.contains(.urls))
            }
            if clears.contains(.tags), !addTags.isEmpty {
                (request.replaceTags, request.removeTags) = (addTags, removeTags)
            } else {
                (request.addTags, request.removeTags, request.clearTags) = (addTags, removeTags, clears.contains(.tags))
            }
            request.subtasks = try fields.subtasks.map(ReminderSubtaskDraft.parse)
            request.imagePaths = fields.images.map { WarmHostInvocation.resolvePath($0, host: host) }
            return request
        }
    }

    struct Move: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move Reminders to another Reminder List, or restore Recently Deleted ones into it.",
            discussion: "A full UUID from cobble reminders deleted restores that Reminder into --list."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder IDs, or Recently Deleted Reminder UUIDs.") var ids: [String]
        @Option(help: "Destination Reminder List title or UUID.") var list: String
        @Option(help: "Destination account.") var account: String?
        @Option(help: "Destination Section title or UUID.") var section: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.move(targets: ids, toList: list, account: account, section: section)
        }
    }

    struct Reorder: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Reorder a Reminder among its siblings.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder UUID, URI, or hex prefix.") var id: String
        @OptionGroup var placement: PlacementFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            var request = ReminderReorderRequest(placement: placement.spec)
            request.targetId = id
            return try await service.reorder(request)
        }
    }

    struct Delete: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete Reminders into Recently Deleted (recover with move)."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder IDs.") var ids: [String]
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.delete(targets: ids)
        }
    }
}
