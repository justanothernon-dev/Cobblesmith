import Foundation
import GrannyCore

extension RemindersWriteService {
    public func createSmartList(
        title: String,
        account: String? = nil,
        filter: ReminderSmartListFilterInput,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        let name = try RemindersPhase0.title(title)
        try ReminderAppearanceCatalog.validate(appearance)
        let writes = publicWrites
        let data = try await writes.filterData(filter)
        return try await writes.container("smart-list create", capability: .smartLists,
                                          dryRun: dryRun) { store, result in
            let record =
                dryRun
                ? nil
                : try store.createSmartList(
                    title: name, account: account, filterData: data,
                    appearance: appearance)
            return result.receipt(id: record?.id, title: name)
        }
    }

    public func updateSmartList(
        target: String,
        newTitle: String? = nil,
        filter: ReminderSmartListFilterInput? = nil,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        let name = try newTitle.map(RemindersPhase0.title)
        guard name != nil || filter != nil || appearance != nil else {
            throw RemindersPhase0.usage("no_changes", "Pass a title, appearance or filter.")
        }
        try ReminderAppearanceCatalog.validate(appearance)
        let writes = publicWrites
        var encoded: Data?
        if let filter { encoded = try await writes.filterData(filter) }
        let data = encoded
        return try await writes.container("smart-list update", capability: .smartLists,
                                          dryRun: dryRun) { store, result in
            let row = try writes.smartList(target, store: store)
            let saved =
                dryRun
                ? row
                : try store.updateSmartList(
                    id: row.id, title: name, filterData: data,
                    appearance: appearance)
            return result.receipt(id: saved.id, title: name ?? saved.title)
        }
    }

    public func deleteSmartList(target: String, dryRun: Bool = false) async throws -> RemindersWriteOutput {
        let writes = publicWrites
        return try await writes.container("smart-list delete", capability: .smartLists,
                                          dryRun: dryRun) { store, result in
            let row = try writes.smartList(target, store: store)
            if !dryRun { try store.deleteSmartList(id: row.id) }
            return result.receipt(id: row.id, title: row.title, deleted: !dryRun)
        }
    }

    public func setSmartListPinned(
        target: String,
        pinned: Bool,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        let writes = publicWrites
        let action = pinned ? "smart-list pin" : "smart-list unpin"
        return try await writes.container(action, capability: .smartLists, dryRun: dryRun) { store, result in
            let row = try writes.smartList(target, store: store)
            if !dryRun { try store.setSmartListPinned(id: row.id, pinned: pinned) }
            return result.receipt(id: row.id, title: row.title)
        }
    }
}

extension RemindersPublicWriteCoordinator {
    func smartList(_ target: String, store: any RemindersPrivateStore) throws -> ReminderSmartListRecord {
        try Self.match(
            target, in: store.smartLists().map(\.record).filter { $0.kind == "custom" },
            id: \.id, title: \.title)
    }

    func filterData(_ filter: ReminderSmartListFilterInput) async throws -> Data {
        try await requireAccess()
        guard filter.includeLists.count <= 1, filter.excludeLists.isEmpty, filter.relativeRange == nil,
              !filter.untagged else { throw SmartListFilterEncoder.invalid }
        var spec = filter
        spec.includeLists = try await listIds(filter.includeLists, account: nil)
        if let input = spec.location, input.latitude == nil {
            guard let alarm = try await resolveLocation(input) else { throw SmartListFilterEncoder.invalid }
            spec.location = .init(
                title: alarm.locationTitle, latitude: alarm.latitude, longitude: alarm.longitude,
                radiusMeters: alarm.radiusMeters, proximity: alarm.proximity)
        }
        return try SmartListFilterCodec.encode(spec)
    }
}
