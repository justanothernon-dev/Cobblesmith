import CReminderKit
import Dispatch
import Foundation
import GrannyCore

/// Dedicated serial-queue-backed actor confining non-Sendable `EKEventStore` and `CRKReminderBridge`.
public actor RemindersSerialActor {
    private let queue: DispatchSerialQueue

    public init(label: String = "dev.grannyswift.reminders.serial") {
        self.queue = DispatchSerialQueue(label: label)
    }

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    /// Verifies that the caller is executing strictly on the dedicated `DispatchSerialQueue`.
    public func checkQueueIsolation() -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return true
    }

    /// Runs one synchronous operation block on the serial actor with zero internal suspension points.
    public func runSynchronously<T: Sendable>(_ body: @Sendable () throws -> T) rethrows -> T {
        dispatchPrecondition(condition: .onQueue(queue))
        return try body()
    }
}

/// Canonical UUID, deep-link URI, and hex-prefix normalization for Reminders entities.
public enum RemindersIdentifier {
    public static func normalizeUUID(_ raw: String) -> String? {
        CRKReminderBridge.normalizeBareUUID(raw)
    }

    public static func reminderDeepLink(for uuid: String) -> String {
        "x-apple-reminderkit://REMCDReminder/\(uuid.uppercased())"
    }

    public static func resolveTarget(
        _ raw: String,
        candidates: [GrannyCandidate]
    ) throws -> String {
        throw GrannyError(code: "unimplemented", message: "resolveTarget is not yet implemented.")
    }
}

/// Adapter translating `CReminderKit` selector probes, Objective-C exceptions, and runtime errors.
public enum RemindersRuntimeBridge {
    public static func probeHealth() -> RemindersRuntimeHealth {
        let dto = CRKReminderBridge.probeRuntimeHealth()
        return RemindersRuntimeHealth(
            frameworkLoaded: dto.frameworkLoaded,
            frameworkPath: dto.frameworkPath,
            remStoreInstantiated: dto.remStoreInstantiated,
            saveCalled: dto.saveCalled
        )
    }

    public static func verifySelector(
        _ selectorName: String,
        onClass className: String,
        isClassMethod: Bool = false,
        expectedReturnPrefix: String? = nil,
        expectedArgumentCount: Int = 2
    ) throws {
        do {
            try CRKReminderBridge.verifySelectorNamed(
                selectorName,
                onClassNamed: className,
                isClassMethod: isClassMethod,
                expectedReturnPrefix: expectedReturnPrefix,
                expectedArgumentCount: expectedArgumentCount
            )
        } catch {
            throw translateError(error)
        }
    }

    public static func simulateException(name: String, reason: String) throws {
        do {
            try CRKReminderBridge.simulateExceptionNamed(name, reason: reason)
        } catch {
            throw translateError(error)
        }
    }

    public static func translateError(_ error: any Error) -> GrannyError {
        if let grannyError = error as? GrannyError {
            return grannyError
        }
        return GrannyError(code: "unimplemented", message: error.localizedDescription)
    }
}

/// Resolved street-confirmed geofence coordinate produced in Phase 0 before store writes.
public struct ResolvedGeofence: Codable, Sendable, Equatable {
    public let title: String
    public let formattedAddress: String?
    public let latitude: Double
    public let longitude: Double
    public let radiusMeters: Double
    public let proximity: String

    public init(
        title: String,
        formattedAddress: String? = nil,
        latitude: Double,
        longitude: Double,
        radiusMeters: Double = 100,
        proximity: String = "arriving"
    ) {
        self.title = title
        self.formattedAddress = formattedAddress
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.proximity = proximity
    }
}

/// Async Phase 0 geocoding seam (backed by 10s-bounded `CLGeocoder` in production).
public protocol RemindersGeocoder: Sendable {
    func resolveGeofence(_ input: ReminderLocationInput) async throws -> ResolvedGeofence
}

/// Degraded EventKit read seam used when Full Disk Access is unavailable.
public protocol RemindersEventKitFallbackReading: Sendable {
    func fetchLists() throws -> [ReminderListRecord]
    func fetchReminders(includeCompleted: Bool) throws -> [ReminderRecord]
}

/// Recently Deleted reader seam backed by `REMStore` under Reminders Full Access.
public protocol RemindersDeletedReading: Sendable {
    func fetchDeletedReminders() throws -> [DeletedReminderRecord]
}
