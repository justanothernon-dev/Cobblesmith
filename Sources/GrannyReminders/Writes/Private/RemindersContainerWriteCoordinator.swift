import CReminderKit
import Foundation
import GrannyCore

struct NativeUncertainWrite: Error {
    let id: String
    let failure: GrannyError
}

struct ContainerReceipt {
    let action: String
    let dryRun: Bool

    func receipt(
        id: String? = nil, title: String? = nil, order: [String]? = nil,
        deleted: Bool? = nil, changes: [ReminderFieldChange] = []
    ) -> ReminderWriteReceipt {
        .init(
            action: action, status: dryRun ? "dry_run" : "verified", id: id, title: title, dryRun: dryRun,
            deleted: deleted, orderedIds: order, changes: changes)
    }
}

extension RemindersPublicWriteCoordinator {
    func container(
        _ action: String, capability: ReminderKitCapabilities, dryRun: Bool,
        _ body: @escaping @Sendable (any RemindersPrivateStore, ContainerReceipt) throws -> ReminderWriteReceipt
    )
        async throws -> RemindersWriteOutput {
        try await requireAccess()
        guard let privateStore else { throw RemindersPhase0.privateWriteUnavailable([action]) }
        return try await actor.runSynchronously {
            do {
                try privateStore.preflightCapabilities(capability.union(.coreStoreReads))
                let receipt = try body(privateStore, ContainerReceipt(action: action, dryRun: dryRun))
                return output(action, [receipt], dryRun: dryRun)
            } catch let uncertainWrite as NativeUncertainWrite {
                return uncertain(action: action, id: uncertainWrite.id, committed: [], failed: [action],
                                 error: uncertainWrite.failure)
            } catch { throw RemindersRuntimeBridge.translateError(error) }
        }
    }

    func section(
        _ action: String, title: String? = nil, target: String? = nil, scope: (String, String?),
        placement: ReminderPlacementSpec? = nil, dryRun: Bool
    ) async throws -> RemindersWriteOutput {
        let name = try title.map(RemindersPhase0.title)
        try placement?.validate()
        try await requireAccess()
        let listId = try await scopedList(scope.0, account: scope.1).id
        return try await container(action, capability: .sections, dryRun: dryRun) { store, result in
            guard let target else {
                guard let name else { throw RemindersPhase0.usage("title_required", "Pass a section title.") }
                let section = dryRun ? nil : try store.createSection(title: name, listId: listId)
                return result.receipt(id: section?.id, title: name)
            }
            let siblings = try store.sections(listId: listId)
            let section = try Self.match(target, in: siblings, id: \.id, title: \.title)
            if let placement {
                let resolved = try placement.resolving(target: section.id, in: siblings, id: \.id, title: \.title)
                if dryRun {
                    let before = siblings.map(\.id)
                    let after = try resolved.order(moving: section.id, in: before)
                    return result.receipt(id: section.id, title: section.title, order: after,
                                          changes: [.order("orderedIds", before: before, after: after)])
                }
                let rows = try store.reorderSection(id: section.id, listId: listId, placement: resolved)
                return result.receipt(id: section.id, title: section.title, order: rows.map(\.id))
            }
            if dryRun { return result.receipt(id: section.id, title: name ?? section.title) }
            if let name {
                let updated = try store.renameSection(id: section.id, listId: listId, title: name)
                return result.receipt(id: updated.id, title: updated.title)
            }
            try store.deleteSection(id: section.id, listId: listId)
            return result.receipt(id: section.id, title: section.title, deleted: true)
        }
    }
}

extension ReminderFieldChange {
    static func order(_ field: String, before: [String], after: [String]) -> Self {
        .init(field: field, before: before.joined(separator: ", "), after: after.joined(separator: ", "))
    }
}

extension ReminderPlacementSpec {
    func order(moving target: String, in siblings: [String]) throws -> [String] {
        var order = siblings.filter { $0 != target }
        let index: Int
        if let anchor = beforeId ?? afterId {
            guard let position = order.firstIndex(of: anchor) else {
                throw RemindersPhase0.usage("invalid_placement", "Choose another sibling in the list.")
            }
            index = beforeId == nil ? position + 1 : position
        } else {
            index = first ? 0 : order.count
        }
        order.insert(target, at: index)
        return order
    }
}
