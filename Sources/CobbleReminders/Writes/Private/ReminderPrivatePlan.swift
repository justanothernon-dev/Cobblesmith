import CReminderKit
import Foundation
import SmithCore
import SmithIdentity
import ImageIO
import UniformTypeIdentifiers

extension ReminderCreateRequest {
    func privatePlan(listId: String) -> PrivateReminderMutationPlan {
        .init(
            reminderId: "", listId: listId, flagged: flagged, urgent: urgent,
            earlyReminder: earlyReminder == "clear" ? nil : earlyReminder,
            clearEarlyReminder: earlyReminder == "clear",
            sectionId: section, parentId: parentId, subtasks: subtasks,
            addTags: tags, addURLs: urls, imagePaths: imagePaths, assignShareeId: assign, placement: placement)
    }
}

extension ReminderUpdateRequest {
    func privatePlan(target: ReminderRecord) -> PrivateReminderMutationPlan {
        .init(
            reminderId: target.id, listId: target.listId, flagged: flagged, urgent: urgent,
            earlyReminder: earlyReminder == "clear" ? nil : earlyReminder,
            clearEarlyReminder: earlyReminder == "clear",
            sectionId: section, clearSection: clearSection, parentId: parentId,
            promoteToTopLevel: promoteToTopLevel,
            subtasks: subtasks, addTags: addTags, replaceTags: replaceTags, removeTags: removeTags,
            clearTags: clearTags,
            addURLs: addURLs, replaceURLs: replaceURLs, clearURLs: clearURLs, imagePaths: imagePaths,
            assignShareeId: assign, clearAssignment: unassign, clearMessagingContact: clearMessagingContact)
    }
}

extension PrivateReminderMutationPlan {
    var webURL: String? {
        (replaceURLs ?? addURLs).first { ["http", "https"].contains(URL(string: $0)?.scheme?.lowercased() ?? "") }
    }

    var capabilities: ReminderKitCapabilities {
        let rules: [(Bool, ReminderKitCapabilities)] = [
            (flagged != nil || subtasks.contains { $0.flagged != nil }, .flagged),
            (urgent != nil, .urgentAlarms), (earlyReminder != nil || clearEarlyReminder, .earlyReminders),
            (sectionId != nil || clearSection, [.sections, .sectionMembership]),
            (parentId != nil || promoteToTopLevel || !subtasks.isEmpty, .subtasks),
            (
                !addTags.isEmpty || replaceTags != nil || !removeTags.isEmpty || clearTags
                    || subtasks.contains { !$0.tags.isEmpty }, .hashtags
            ),
            (!addURLs.isEmpty || replaceURLs != nil || clearURLs, .richURLs),
            (!imagePaths.isEmpty, .imageAttachments), (assignShareeId != nil || clearAssignment, .assignments),
            (!messagingPhones.isEmpty || !messagingEmails.isEmpty || clearMessagingContact, .messagingTriggers),
            (placement != nil, .manualOrdering)
        ]
        return rules.reduce(into: .coreStoreReads) { if $1.0 { $0.formUnion($1.1) } }
    }

    private static func tagNames(_ tags: [String]) throws -> [String] {
        try tags.map { raw in
            try RemindersChecks.title(String(raw.drop(while: { $0 == "#" })))
        }
    }

    mutating func validate(hasDue: Bool, now: Date, zone: TimeZone) throws {
        try placement?.validate()
        try RemindersChecks.conflict(
            [
                (sectionId != nil, clearSection), (parentId != nil, promoteToTopLevel),
                (assignShareeId != nil, clearAssignment),
                (
                    !messagingPhones.isEmpty || !messagingEmails.isEmpty,
                    clearMessagingContact
                ),
                (clearURLs, replaceURLs != nil || !addURLs.isEmpty),
                (clearTags, replaceTags != nil || !addTags.isEmpty || !removeTags.isEmpty)
            ], "private fields")
        if let earlyReminder {
            guard hasDue, Int(earlyReminder.prefix(while: \.isNumber)) != nil,
                  earlyReminder.range(of: #"^[1-9][0-9]*(m|h|d|w|mo)$"#, options: .regularExpression) != nil
            else {
                throw RemindersChecks.usage(
                    "invalid_early_reminder", "An Early Reminder needs a due date and offset.")
            }
        }
        addTags = try Self.tagNames(addTags)
        replaceTags = try replaceTags.map(Self.tagNames)
        removeTags = try Self.tagNames(removeTags)
        for url in (replaceURLs ?? []) + addURLs { _ = try ReminderURLValidator.validate(url) }
        images = try imagePaths.map(ReminderImageInput.init(path:))
        childDueComponents = try subtasks.map { child in
            try child.due.map { try RemindersDateParser.parse($0, now: now, timeZone: zone).components }
        }
        subtasks = try subtasks.map { child in
            let due = try child.due.map { try RemindersDateParser.parse($0, now: now, timeZone: zone).formatted }
            return .init(
                title: try RemindersChecks.title(child.title), notes: child.notes, due: due,
                priority: try RemindersChecks.priority(child.priority),
                flagged: child.flagged, tags: try Self.tagNames(child.tags))
        }
    }
}

struct ReminderImageInput: Equatable, Sendable {
    let data: Data
    let uti: String
    let width: Int
    let height: Int

    init(path: String) throws {
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let source = CGImageSourceCreateWithData(bytes as CFData, nil),
            let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Int,
            let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else {
            throw RemindersChecks.usage("invalid_image", "Expected a readable local image file.")
        }
        data = bytes
        uti = type
        self.width = width
        self.height = height
    }
}

extension RemindersPublicWriteCoordinator {
    func prepare(
        _ raw: PrivateReminderMutationPlan, fields: [String], contact: String?, hasDue: Bool,
        target: ReminderRecord?
    ) async throws -> PrivateReminderMutationPlan? {
        guard !fields.isEmpty else { return nil }
        guard let privateStore else { throw RemindersChecks.privateWriteUnavailable(fields) }
        var input = raw
        if let contact {
            let handles = try messagingHandles(contact)
            input.messagingPhones = handles.0
            input.messagingEmails = handles.1
        }
        try input.validate(hasDue: hasDue, now: now(), zone: timeZone)
        let validated = input
        return try await run { store in
            var plan = validated
            try privateStore.preflightCapabilities(plan.capabilities)
            if let raw = plan.sectionId {
                let sections = try privateStore.sections(listId: plan.listId)
                plan.sectionId = try Self.match(raw, in: sections, id: \.id, title: \.title).id
            }
            if let assign = plan.assignShareeId {
                let sharees = try privateStore.sharees(listId: plan.listId)
                guard let origin = sharees.first(where: { $0.currentUser == true }) else {
                    throw RemindersChecks.usage("sharee_required", "No current user on this shared list.")
                }
                let addressed = sharees.filter { sharee in
                    sharee.address?.replacingOccurrences(of: "mailto:", with: "").caseInsensitiveCompare(assign)
                        == .orderedSame
                }
                plan.assignOriginatorId = origin.id
                plan.assignShareeId =
                    assign == "me"
                    ? origin.id
                    : try Self.match(
                        addressed.count == 1 ? addressed[0].id : assign, in: sharees,
                        id: \.id, title: \.name
                    ).id
            }
            try validateHierarchy(&plan, target: target, publicStore: store, privateStore: privateStore)
            return plan
        }
    }

    private func validateHierarchy(
        _ plan: inout PrivateReminderMutationPlan, target: ReminderRecord?,
        publicStore: any RemindersPublicStore, privateStore: any RemindersPrivateStore
    ) throws {
        guard plan.parentId != nil || !plan.subtasks.isEmpty || plan.placement != nil else { return }
        let existing = try target.map(privateStore.checkedDetails)
        let items = try publicStore.reminders(includeCompleted: true)
        if let raw = plan.parentId {
            var index = RemindersSplitIdentityIndex(items: items.filter { $0.listId == plan.listId },
                                                     privateStore: privateStore)
            let parentTarget = try index.reminder(id: raw)
            let parent = try privateStore.checkedDetails(parentTarget.nativeRecord)
            guard parent.parentId == nil, parent.id != existing?.id,
                parent.listId == plan.listId,
                plan.subtasks.isEmpty, existing?.subtasks?.isEmpty != false, (existing?.openSubtaskCount ?? 0) == 0
            else {
                throw RemindersChecks.usage("subtask_depth", "A parent must be top-level in the same list.")
            }
            plan.parentId = parent.id
        }
        if !plan.subtasks.isEmpty && existing?.parentId != nil && !plan.promoteToTopLevel {
            throw RemindersChecks.usage("subtask_depth", "A Subtask cannot own Subtasks.")
        }
        if let placement = plan.placement {
            plan.placement = try normalizedPlacement(placement, item: target?.id, parent: plan.parentId,
                                                     listId: plan.listId, items: items)
        }
    }

    private func messagingHandles(_ contact: String) throws -> ([String], [String]) {
        let email = contact.contains("@") && !contact.contains(where: \.isWhitespace)
        let phone = contact.hasPrefix("+") && contact.count > 1 && contact.dropFirst().allSatisfy(\.isNumber)
        if email || phone {
            let handle = try contactResolver?.resolveHandle(contact).normalizedHandle ?? contact
            return phone ? ([handle], []) : ([], [handle])
        }
        guard let contactResolver else {
            throw RemindersChecks.usage("handle_required", "Supply a phone or email.")
        }
        let card = try contactResolver.resolveByName(contact)
        guard !card.phoneHandles.isEmpty || !card.emailHandles.isEmpty else {
            throw RemindersChecks.usage("handle_required", "This contact has no phone or email.")
        }
        return (card.phoneHandles, card.emailHandles)
    }

    static func match<T>(_ raw: String, in records: [T], id: KeyPath<T, String>, title: KeyPath<T, String>) throws
        -> T {
        let matches = records.filter {
            $0[keyPath: id].caseInsensitiveCompare(raw) == .orderedSame
                || $0[keyPath: title].caseInsensitiveCompare(raw) == .orderedSame
        }
        guard let match = matches.first else {
            throw SmithError(code: "not_found", message: "No matching target.", exitCode: .notFound)
        }
        guard matches.count == 1 else {
            throw SmithError(
                code: "ambiguous_target", message: "Pass the target UUID.", exitCode: .ambiguousTarget)
        }
        return match
    }
}
