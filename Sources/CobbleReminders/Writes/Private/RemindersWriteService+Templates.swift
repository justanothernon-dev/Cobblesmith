import Foundation
import SmithCore

extension RemindersWriteService {
    public func createTemplate(
        title: String,
        fromList: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(title)
        let writes = publicWrites
        try await writes.requireAccess()
        let list = try await writes.scopedList(fromList, account: account)
        return try await writes.container("template create", capability: .templates,
                                          dryRun: dryRun) { store, result in
            let saved = dryRun ? nil : try store.createTemplate(title: name, fromListId: list.id)
            return result.receipt(id: saved?.id, title: name)
        }
    }

    public func applyTemplate(
        target: String,
        newListTitle: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(newListTitle)
        let writes = publicWrites
        try writes.policy.requireAllowed(.init(id: "", title: name, account: account))
        return try await writes.container("template apply", capability: .templates,
                                          dryRun: dryRun) { store, result in
            let row = try RemindersPublicWriteCoordinator.match(
                target, in: store.templates(), id: \.id, title: \.title)
            let saved = dryRun ? nil : try store.applyTemplate(id: row.id, newListTitle: name, account: account)
            return result.receipt(id: saved?.id, title: name)
        }
    }

    public func deleteTemplate(target: String, dryRun: Bool = false) async throws -> RemindersWritePage {
        try await publicWrites.container("template delete", capability: .templates,
                                          dryRun: dryRun) { store, result in
            let row = try RemindersPublicWriteCoordinator.match(
                target, in: store.templates(), id: \.id, title: \.title)
            if !dryRun { try store.deleteTemplate(id: row.id) }
            return result.receipt(id: row.id, title: row.title, deleted: !dryRun)
        }
    }

    public func restore(
        id: String,
        toList: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        guard let uuid = RemindersIdentifier.normalizeUUID(id) else {
            throw RemindersChecks.usage("invalid_identifier", "Supply the deleted Reminder UUID.")
        }
        let writes = publicWrites
        try await writes.requireAccess()
        let list = try await writes.scopedList(toList, account: account)
        return try await writes.container("restore", capability: .recentlyDeleted,
                                          dryRun: dryRun) { store, result in
            let trashed = try RemindersPublicWriteCoordinator.match(
                uuid, in: store.deletedReminders(), id: \.id, title: \.title
            )
            try writes.policy.requireAllowedDeleted(trashed)
            if let account, let sourceAccount = trashed.account,
               sourceAccount.caseInsensitiveCompare(account) != .orderedSame {
                throw SmithError(
                    code: "cross_account_restore_unsupported",
                    message: "Deleted Reminder belongs to a different account.",
                    exitCode: .usageError
                )
            }
            if dryRun {
                return result.receipt(id: trashed.id, title: trashed.title)
            }
            let saved = try store.restoreDeletedReminder(id: uuid, toListId: list.id)
            return result.receipt(id: uuid, title: saved.title)
        }
    }
}
