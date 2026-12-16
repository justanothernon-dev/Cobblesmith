import Foundation
import SmithCore

/// Custom Smart List create, update (with pin), and delete.
extension RemindersWriteService {
    public func createSmartList(
        title: String,
        account: String? = nil,
        filter: ReminderSmartListFilterInput,
        appearance: ReminderListAppearanceInput? = nil
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(title)
        try ReminderAppearanceCatalog.validate(appearance)
        let data = try await filterData(filter)
        return try await container("smart-list create") { store in
            let record = try store.createSmartList(
                title: name, account: account, filterData: data, appearance: appearance)
            return ReminderWriteReceipt(action: "smart-list create", id: record.id, title: name)
        }
    }

    public func updateSmartList(
        target: String,
        newTitle: String? = nil,
        filter: ReminderSmartListFilterInput? = nil,
        replaceRules: Bool = false,
        appearance: ReminderListAppearanceInput? = nil
    ) async throws -> RemindersWritePage {
        let name = try newTitle.map(RemindersChecks.title)
        guard name != nil || filter != nil || appearance != nil else {
            throw RemindersChecks.usage("no_changes", "Pass a title, appearance or rule.")
        }
        // A rule edit rewrites the whole native filter, so a partial edit must not silently drop existing rules.
        guard (filter != nil) == replaceRules else {
            throw RemindersChecks.usage(
                "replace_rules_required",
                filter == nil ? "--replace-rules needs at least one rule flag."
                    : "Rule flags replace every existing rule; pass --replace-rules with the complete rule set."
            )
        }
        try ReminderAppearanceCatalog.validate(appearance)
        let data: Data? = if let filter { try await filterData(filter) } else { nil }
        return try await container("smart-list update") { store in
            let row = try smartList(target, in: store)
            let saved = try store.updateSmartList(id: row.id, title: name, filterData: data, appearance: appearance)
            return ReminderWriteReceipt(action: "smart-list update", id: saved.id, title: name ?? saved.title)
        }
    }

    public func deleteSmartList(target: String) async throws -> RemindersWritePage {
        try await container("smart-list delete") { store in
            let row = try smartList(target, in: store)
            try store.deleteSmartList(id: row.id)
            return ReminderWriteReceipt(action: "smart-list delete", id: row.id, title: row.title, deleted: true)
        }
    }

    public func setSmartListPinned(target: String, pinned: Bool) async throws -> RemindersWritePage {
        let action = pinned ? "smart-list pin" : "smart-list unpin"
        return try await container(action) { store in
            let row = try smartList(target, in: store)
            try store.setSmartListPinned(id: row.id, pinned: pinned)
            return ReminderWriteReceipt(action: action, id: row.id, title: row.title)
        }
    }

    private func smartList(_ target: String, in store: any RemindersStore) throws -> ReminderSmartListRecord {
        try RemindersChecks.match(
            target, in: store.smartLists().map(\.record).filter { $0.kind == "custom" }, id: \.id, title: \.title)
    }

    /// Validates the filter, resolves its list and place, and encodes the native `filterData`.
    private func filterData(_ filter: ReminderSmartListFilterInput) async throws -> Data {
        try SmartListFilterCodec.validatePreAccess(filter)
        try requireAccess()
        var spec = filter
        let (included, excluded) = (filter.includeLists, filter.excludeLists)
        (spec.includeLists, spec.excludeLists) = try await run { store in
            (try listIds(included, account: nil, in: store), try listIds(excluded, account: nil, in: store))
        }
        if let input = spec.location, input.latitude == nil {
            guard let alarm = try await resolveLocation(input) else { throw SmartListFilterCodec.invalid }
            spec.location = .init(
                title: alarm.locationTitle, latitude: alarm.latitude, longitude: alarm.longitude,
                radiusMeters: alarm.radiusMeters, proximity: alarm.proximity)
        }
        return try SmartListFilterCodec.encode(spec)
    }
}
