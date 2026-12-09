import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct PlacementFlags: ParsableArguments {
        @Flag(help: "Move to first position.") var first = false
        @Flag(help: "Move to last position.") var last = false
        @Option(help: "Place before this item UUID.") var before: String?
        @Option(help: "Place after this item UUID.") var after: String?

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

    struct Create: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Create a Reminder.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "Reminder title.") var title: String
        @Option(help: "Destination Reminder List title or UUID.") var list: String?
        @Option(help: "Account name.") var account: String?
        @Option(help: "Section title or UUID.") var section: String?
        @Option(help: "Parent Reminder UUID for creating a Subtask.") var parentId: String?
        @Option(help: "Short actionable notes.") var notes: String?
        @Option(help: "Due date or timestamp.") var due: String?
        @Option(help: "Start date or timestamp.") var start: String?
        @Option(help: "Priority: none, low, medium, high.") var priority: String?
        @Flag(inversion: .prefixedNo, help: "Set or clear flagged state.") var flagged: Bool?
        @Flag(inversion: .prefixedNo, help: "Set or clear urgent alert state.") var urgent: Bool?
        @Option(help: "Early Reminder offset: 15m, 1h, 1d, 1w, 1mo.") var earlyReminder: String?
        @Option(name: .customLong("alarm"), help: "Alarm offset or timestamp.") var alarms: [String] = []
        @Option(name: .customLong("repeat"), help: "Recurrence expression.") var recurrence: String?
        @Option(help: "Recurrence end date.") var repeatUntil: String?
        @Option(help: "Recurrence count.") var repeatCount: Int?
        @OptionGroup var location: LocationFlags
        @Option(name: .customLong("url"), help: "Rich link URL.") var urls: [String] = []
        @Option(name: .customLong("tag"), help: "Synced tag.") var tags: [String] = []
        @Option(name: .customLong("subtask"), help: "Child Subtask title or JSON.") var subtasks: [String] = []
        @Option(name: .customLong("image"), help: "Image file path to attach.") var images: [String] = []
        @Option(help: "Sharee or me.") var assign: String?
        @Option(help: "Contact Card or Handle for When Messaging.") var messagingContact: String?
        @OptionGroup var placement: PlacementFlags

        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            var request = ReminderCreateRequest(title: title)
            (request.list, request.account, request.section, request.parentId) = (list, account, section, parentId)
            (request.notes, request.due, request.start, request.priority) = (notes, due, start, priority)
            (request.flagged, request.urgent, request.earlyReminder) = (flagged, urgent, earlyReminder)
            (request.alarms, request.recurrence) = (alarms, recurrence)
            (request.recurrenceUntil, request.recurrenceCount) = (repeatUntil, repeatCount)
            (request.location, request.urls, request.tags) = (location.input, urls, tags)
            request.subtasks = try subtasks.map(ReminderSubtaskDraft.parse)
            request.imagePaths = images.map { WarmHostInvocation.resolvePath($0, host: host) }
            (request.assign, request.messagingContact) = (assign, messagingContact)
            request.placement = placement.spec.isSpecified ? placement.spec : nil
            return try await service.create(request)
        }
    }

    struct Update: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Update an existing Reminder.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder UUID, URI, or hex prefix.") var id: String?
        @Option(help: "Exact open Reminder title when omitting ID.") var title: String?
        @Option(help: "New title.") var newTitle: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        @Option(help: "Account name.") var account: String?
        @Option(help: "Updated notes.") var notes: String?
        @Flag(help: "Clear notes.") var clearNotes = false
        @Option(help: "Updated due date or timestamp.") var due: String?
        @Flag(help: "Clear due date.") var clearDue = false
        @Option(help: "Updated start date or timestamp.") var start: String?
        @Flag(help: "Clear start date.") var clearStart = false
        @Option(help: "Priority: none, low, medium, high.") var priority: String?
        @Flag(inversion: .prefixedNo, help: "Set or clear flagged state.") var flagged: Bool?
        @Flag(inversion: .prefixedNo, help: "Set or clear urgent alert state.") var urgent: Bool?
        @Option(help: "Early Reminder offset or clear.") var earlyReminder: String?
        @Option(name: .customLong("alarm"), help: "Replace date alarms.") var alarms: [String] = []
        @Flag(help: "Remove all alarms.") var clearAlarms = false
        @Option(name: .customLong("repeat"), help: "Recurrence expression.") var recurrence: String?
        @Option(help: "Recurrence end date.") var repeatUntil: String?
        @Option(help: "Recurrence count.") var repeatCount: Int?
        @Flag(help: "Clear recurrence.") var clearRepeat = false
        @OptionGroup var location: LocationFlags
        @Flag(help: "Clear location trigger.") var clearLocation = false
        @Option(help: "Assign to Section title or UUID.") var section: String?
        @Flag(help: "Remove from current Section.") var noSection = false
        @Option(help: "Nest beneath parent Reminder UUID.") var parentId: String?
        @Flag(help: "Promote Subtask to top-level Reminder.") var topLevel = false
        @Option(name: .customLong("url"), help: "Add rich link URL.") var urls: [String] = []
        @Option(name: .customLong("set-url"), help: "Replace all rich link URLs.") var setURLs: [String] = []
        @Flag(help: "Remove all rich link URLs.") var clearUrls = false
        @Option(name: .customLong("tag"), help: "Add synced tag.") var tags: [String] = []
        @Option(name: .customLong("set-tags"), parsing: .upToNextOption, help: "Replace all tags.")
        var setTags: [String] = []
        @Option(name: .customLong("remove-tag"), help: "Remove synced tag.") var removeTags: [String] = []
        @Flag(help: "Clear all synced tags.") var clearTags = false
        @Option(name: .customLong("subtask"), help: "Add child Subtask.") var subtasks: [String] = []
        @Option(name: .customLong("image"), help: "Add image attachment.") var images: [String] = []
        @Option(help: "Assign sharee or me.") var assign: String?
        @Flag(help: "Clear shared-list assignment.") var unassign = false
        @Option(help: "Set When Messaging contact or Handle.") var messagingContact: String?
        @Flag(help: "Clear When Messaging trigger.") var clearMessagingContact = false

        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            var request = ReminderUpdateRequest()
            (request.targetId, request.matchTitle, request.list, request.account) = (id, title, list, account)
            (request.newTitle, request.notes, request.clearNotes) = (newTitle, notes, clearNotes)
            (request.priority, request.flagged, request.urgent) = (priority, flagged, urgent)
            (request.section, request.clearSection) = (section, noSection)
            (request.parentId, request.promoteToTopLevel) = (parentId, topLevel)
            (request.assign, request.unassign) = (assign, unassign)
            (request.messagingContact, request.clearMessagingContact) = (messagingContact, clearMessagingContact)
            applySchedule(to: &request)
            applyLinksAndTags(to: &request)
            request.subtasks = try subtasks.map(ReminderSubtaskDraft.parse)
            request.imagePaths = images.map { WarmHostInvocation.resolvePath($0, host: host) }
            return try await service.update(request)
        }

        private func applySchedule(to request: inout ReminderUpdateRequest) {
            (request.due, request.clearDue) = (due, clearDue)
            (request.start, request.clearStart) = (start, clearStart)
            (request.earlyReminder, request.alarms, request.clearAlarms) = (earlyReminder, alarms, clearAlarms)
            (request.recurrence, request.clearRecurrence) = (recurrence, clearRepeat)
            (request.recurrenceUntil, request.recurrenceCount) = (repeatUntil, repeatCount)
            (request.location, request.clearLocation) = (location.input, clearLocation)
        }

        private func applyLinksAndTags(to request: inout ReminderUpdateRequest) {
            (request.addURLs, request.clearURLs) = (urls, clearUrls)
            request.replaceURLs = setURLs.isEmpty ? nil : setURLs
            (request.addTags, request.removeTags, request.clearTags) = (tags, removeTags, clearTags)
            request.replaceTags = setTags.isEmpty ? nil : setTags
        }
    }

    struct Complete: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Mark one or more Reminders completed.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder IDs.") var ids: [String] = []
        @Option(help: "Exact open Reminder title when omitting IDs.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.setCompleted(targets: ids, matchTitle: title, list: list, completed: true)
        }
    }

    struct Uncomplete: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Reopen one or more completed Reminders.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder IDs.") var ids: [String] = []
        @Option(help: "Exact Reminder title when omitting IDs.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.setCompleted(
                targets: ids, matchTitle: title, list: list, completed: false
            )
        }
    }

    struct Delete: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Delete one or more Reminders.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder IDs.") var ids: [String] = []
        @Option(help: "Exact open Reminder title when omitting IDs.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.delete(targets: ids, matchTitle: title, list: list)
        }
    }
}
