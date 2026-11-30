import ArgumentParser
import Foundation
import GrannyCore
import GrannyReminders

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

    struct AppearanceFlags: ParsableArguments {
        @Option(help: "Symbolic color name or #RRGGBB hex.") var color: String?
        @Option(help: "Official Apple Reminders emblem identifier.") var emblem: String?
        @Option(help: "Emoji badge.") var emoji: String?

        var input: ReminderListAppearanceInput? {
            if color == nil && emblem == nil && emoji == nil { return nil }
            return ReminderListAppearanceInput(color: color, emblem: emblem, emoji: emoji)
        }
    }

    struct Create: RemindersWriteCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Create a Reminder.")
        @OptionGroup var options: GrannyOptions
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
        @Option(help: "Location title.") var locationTitle: String?
        @Option(help: "Street address for geofence.") var locationAddress: String?
        @Option(help: "Geofence latitude.") var latitude: Double?
        @Option(help: "Geofence longitude.") var longitude: Double?
        @Option(help: "Geofence radius in meters.") var radius: Double?
        @Option(help: "Geofence proximity: arriving or leaving.") var proximity: String?
        @Option(name: .customLong("url"), help: "Rich link URL.") var urls: [String] = []
        @Option(name: .customLong("tag"), help: "Synced tag.") var tags: [String] = []
        @Option(name: .customLong("subtask"), help: "Child Subtask title or JSON.") var subtasks: [String] = []
        @Option(name: .customLong("image"), help: "Image file path to attach.") var images: [String] = []
        @Option(help: "Sharee or me.") var assign: String?
        @Option(help: "Contact Card or Handle for When Messaging.") var messagingContact: String?
        @OptionGroup var placement: PlacementFlags
        @Flag(help: "Preview without saving.") var dryRun = false

        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            let resolvedImages = images.map { WarmHostInvocation.resolvePath($0, host: host) }
            let location = (locationTitle != nil || locationAddress != nil || latitude != nil || longitude != nil)
                ? ReminderLocationInput(title: locationTitle, address: locationAddress, latitude: latitude,
                                        longitude: longitude, radiusMeters: radius, proximity: proximity)
                : nil
            let parsedSubtasks = subtasks.map { ReminderSubtaskDraft(title: $0) }
            return try await service.create(ReminderCreateRequest(
                title: title, list: list, account: account, section: section, parentId: parentId, notes: notes,
                due: due, start: start, priority: priority, flagged: flagged, urgent: urgent,
                earlyReminder: earlyReminder, alarms: alarms, recurrence: recurrence, recurrenceUntil: repeatUntil,
                recurrenceCount: repeatCount, location: location, urls: urls, tags: tags, subtasks: parsedSubtasks,
                imagePaths: resolvedImages, assign: assign, messagingContact: messagingContact,
                placement: placement.spec.isSpecified ? placement.spec : nil, dryRun: dryRun
            ))
        }
    }

    struct Update: RemindersWriteCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Update an existing Reminder.")
        @OptionGroup var options: GrannyOptions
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
        @Option(help: "Location title.") var locationTitle: String?
        @Option(help: "Street address for geofence.") var locationAddress: String?
        @Option(help: "Geofence latitude.") var latitude: Double?
        @Option(help: "Geofence longitude.") var longitude: Double?
        @Option(help: "Geofence radius in meters.") var radius: Double?
        @Option(help: "Geofence proximity: arriving or leaving.") var proximity: String?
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
        @Flag(help: "Preview without saving.") var dryRun = false

        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            let resolvedImages = images.map { WarmHostInvocation.resolvePath($0, host: host) }
            let location = (locationTitle != nil || locationAddress != nil || latitude != nil || longitude != nil)
                ? ReminderLocationInput(title: locationTitle, address: locationAddress, latitude: latitude,
                                        longitude: longitude, radiusMeters: radius, proximity: proximity)
                : nil
            return try await service.update(ReminderUpdateRequest(
                targetId: id, matchTitle: title, list: list, account: account, newTitle: newTitle, notes: notes,
                clearNotes: clearNotes, due: due, clearDue: clearDue, start: start, clearStart: clearStart,
                priority: priority, flagged: flagged, urgent: urgent, earlyReminder: earlyReminder, alarms: alarms,
                clearAlarms: clearAlarms, recurrence: recurrence, recurrenceUntil: repeatUntil,
                recurrenceCount: repeatCount, clearRecurrence: clearRepeat, location: location,
                clearLocation: clearLocation, section: section, clearSection: noSection, parentId: parentId,
                promoteToTopLevel: topLevel, addURLs: urls, replaceURLs: setURLs.isEmpty ? nil : setURLs,
                clearURLs: clearUrls, addTags: tags, replaceTags: setTags.isEmpty ? nil : setTags,
                removeTags: removeTags, clearTags: clearTags,
                subtasks: subtasks.map { ReminderSubtaskDraft(title: $0) }, imagePaths: resolvedImages,
                assign: assign, unassign: unassign, messagingContact: messagingContact,
                clearMessagingContact: clearMessagingContact, dryRun: dryRun
            ))
        }
    }

    struct Complete: RemindersWriteCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Mark one or more Reminders completed.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Target Reminder IDs.") var ids: [String] = []
        @Option(help: "Exact open Reminder title when omitting IDs.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        @Flag(help: "Preview without saving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.setCompleted(targets: ids, matchTitle: title, list: list, completed: true, dryRun: dryRun)
        }
    }

    struct Uncomplete: RemindersWriteCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Reopen one or more completed Reminders.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Target Reminder IDs.") var ids: [String] = []
        @Option(help: "Exact Reminder title when omitting IDs.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        @Flag(help: "Preview without saving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.setCompleted(
                targets: ids, matchTitle: title, list: list, completed: false, dryRun: dryRun
            )
        }
    }

    struct Delete: RemindersWriteCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Delete one or more Reminders.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Target Reminder IDs.") var ids: [String] = []
        @Option(help: "Exact open Reminder title when omitting IDs.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        @Flag(help: "Preview without deleting.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.delete(targets: ids, matchTitle: title, list: list, dryRun: dryRun)
        }
    }
}
