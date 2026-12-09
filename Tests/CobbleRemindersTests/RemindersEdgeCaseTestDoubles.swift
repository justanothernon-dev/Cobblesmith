import CobbleReminders
import Foundation
import SmithCore
import Testing

func writeService(
    _ store: FakeRemindersStore,
    config: CobbleRemindersConfig? = nil,
    access: RemindersAccessStatus = .granted
) -> RemindersWriteService {
    RemindersWriteService(
        store: store, permissions: { access }, geocoder: FakeGeocoder(), config: config,
        timeZone: TimeZone(secondsFromGMT: 0) ?? .current,
        now: { Date(timeIntervalSince1970: 1_796_134_800) }
    )
}

struct FakeGeocoder: RemindersGeocoder {
    func resolveGeofence(_ input: ReminderLocationInput) async throws -> ResolvedGeofence {
        ResolvedGeofence(
            title: input.title ?? "Depot", latitude: input.latitude ?? 40.75, longitude: input.longitude ?? -73.98,
            radiusMeters: input.radiusMeters ?? 125.5, proximity: input.proximity ?? "arriving"
        )
    }
}

func reminderError(
    _ code: String, _ exit: SmithExitCode, _ body: () async throws -> Void,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    await #expect(throws: SmithError.self, sourceLocation: sourceLocation) {
        try await body()
    }.map { error in
        #expect(error.code == code && error.exitCode == exit, sourceLocation: sourceLocation)
    }
}

extension ReminderCreateRequest {
    init(
        title: String, list: String? = nil, account: String? = nil, parentId: String? = nil,
        recurrence: String? = nil, location: ReminderLocationInput? = nil
    ) {
        self.init(title: title)
        self.list = list
        self.account = account
        self.parentId = parentId
        self.recurrence = recurrence
        self.location = location
    }
}

extension ReminderUpdateRequest {
    init(
        targetId: String, newTitle: String? = nil, list: String? = nil, account: String? = nil,
        clearDue: Bool = false, recurrence: String? = nil, alarms: [String] = [], clearLocation: Bool = false
    ) {
        self.init()
        self.targetId = targetId
        self.newTitle = newTitle
        self.list = list
        self.account = account
        self.clearDue = clearDue
        self.recurrence = recurrence
        self.alarms = alarms
        self.clearLocation = clearLocation
    }
}

extension ReminderMoveRequest {
    init(targetId: String, toList: String, toAccount: String? = nil, toSection: String? = nil) {
        self.init(toList: toList)
        self.targetId = targetId
        self.toAccount = toAccount
        self.toSection = toSection
    }
}
