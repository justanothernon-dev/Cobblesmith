import Foundation
import GrannyCore

extension RemindersWriteService {
    public func setListPinned(
        target: String,
        account: String? = nil,
        pinned: Bool,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        let writes = publicWrites
        try await writes.requireAccess()
        let list = try await writes.scopedList(target, account: account)
        return try await writes.container(
            pinned ? "list-pin" : "list-unpin", capability: .listsAndGroups,
            dryRun: dryRun
        ) { store, result in
            if !dryRun { try store.setListPinned(id: list.id, pinned: pinned) }
            return result.receipt(id: list.id, title: list.title)
        }
    }

    public func createSection(
        title: String,
        list: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        try await publicWrites.section(
            "section-create", title: title, target: nil, scope: (list, account), placement: nil, dryRun: dryRun)
    }

    public func renameSection(
        target: String,
        list: String,
        newTitle: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        try await publicWrites.section(
            "section-rename", title: newTitle, target: target, scope: (list, account), placement: nil,
            dryRun: dryRun)
    }

    public func deleteSection(
        target: String,
        list: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        try await publicWrites.section(
            "section-delete", title: nil, target: target, scope: (list, account), placement: nil, dryRun: dryRun)
    }

    public func reorderSection(
        target: String,
        list: String,
        placement: ReminderPlacementSpec,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        try await publicWrites.section(
            "section-reorder", title: nil, target: target, scope: (list, account), placement: placement,
            dryRun: dryRun)
    }
}
