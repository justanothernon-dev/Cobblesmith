import Foundation
import SmithCore

/// Template create, apply, and delete.
extension RemindersWriteService {
    public func createTemplate(
        title: String,
        fromList: String,
        account: String? = nil
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(title)
        return try await container("template create") { store in
            let list = try scopedList(fromList, account: account, in: store)
            let saved = try store.createTemplate(title: name, fromListId: list.id)
            return ReminderWriteReceipt(action: "template create", id: saved.id, title: name)
        }
    }

    public func applyTemplate(
        target: String,
        newListTitle: String,
        account: String? = nil
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(newListTitle)
        try policy.requireAllowed(.init(id: "", title: name, account: account))
        return try await container("template apply") { store in
            let row = try RemindersChecks.match(target, in: store.templates(), id: \.id, title: \.title)
            let saved = try store.applyTemplate(id: row.id, newListTitle: name, account: account)
            return ReminderWriteReceipt(action: "template apply", id: saved.id, title: name)
        }
    }

    public func deleteTemplate(target: String) async throws -> RemindersWritePage {
        try await container("template delete") { store in
            let row = try RemindersChecks.match(target, in: store.templates(), id: \.id, title: \.title)
            try store.deleteTemplate(id: row.id)
            return ReminderWriteReceipt(action: "template delete", id: row.id, title: row.title, deleted: true)
        }
    }
}
