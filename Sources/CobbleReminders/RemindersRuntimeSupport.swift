import CReminderKit
import Dispatch
import Foundation
import SmithCore

/// Dedicated serial-queue-backed actor confining the non-Sendable `CRKReminderBridge`.
public actor RemindersSerialActor {
    private static let specificKey = DispatchSpecificKey<UUID>()
    private let queue: DispatchSerialQueue
    private let queueToken = UUID()

    public init(label: String = "dev.cobblesmith.reminders.serial") {
        let serial = DispatchSerialQueue(label: label)
        serial.setSpecific(key: Self.specificKey, value: queueToken)
        self.queue = serial
    }

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    /// Synchronously confines non-Sendable `CRKReminderBridge` read paths onto this serial queue.
    public nonisolated func performBlocking<T: Sendable>(_ body: @Sendable () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.specificKey) == queueToken {
            return try body()
        }
        return try queue.sync(execute: body)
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
        candidates: [SmithCandidate]
    ) throws -> String {
        let query = try Query(raw)
        let match = try query.resolve(in: candidates, id: \.id, nativeId: { _ in nil }, candidate: { $0 })
        return normalizeUUID(match.id) ?? match.id
    }

    struct Query {
        let exact: String?
        /// Uppercase hex digits, dashes removed; checked to be hex unless `exact` is set.
        let prefix: String

        init(_ raw: String) throws {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            exact = normalizeUUID(text)
            let compact = text.replacingOccurrences(of: "-", with: "")
            prefix = compact.uppercased()
            guard exact != nil || (compact.count >= 8 && compact.allSatisfy { $0.isASCII && $0.isHexDigit }) else {
                throw SmithError(code: "invalid_identifier", message: "Expected a UUID or at least eight hex digits.",
                                  exitCode: .usageError)
            }
        }

        func matches(_ raw: String?) -> Bool {
            guard let raw, let uuid = normalizeUUID(raw) else { return false }
            if let exact { return uuid == exact }
            return uuid.replacingOccurrences(of: "-", with: "").hasPrefix(prefix)
        }

        func resolve<T>(in records: [T], id: KeyPath<T, String>, nativeId: (T) -> String?,
                        candidate: (T) -> SmithCandidate) throws -> T {
            let found = records.filter { matches($0[keyPath: id]) || matches(nativeId($0)) }
            guard let first = found.first else {
                throw RemindersNotFound.reminder("No Reminder matches that identifier.")
            }
            guard found.count == 1 else {
                throw SmithError(code: "ambiguous_target", message: "Multiple Reminders identifiers match.",
                                  exitCode: .ambiguousTarget, candidates: found.map(candidate))
            }
            return first
        }
    }
}

/// Adapter translating `CReminderKit` selector probes, Objective-C exceptions, and runtime errors.
public enum RemindersRuntimeBridge {
    public static func probeHealth() -> RemindersRuntimeHealth {
        let dto = CRKReminderBridge.probeRuntimeHealth()
        let probes = dto.probes.map {
            RemindersSelectorProbe(capability: $0.capabilityName, className: $0.className,
                                   selectorName: $0.selectorName, isClassMethod: $0.isClassMethod,
                                   available: $0.available, optional: $0.optionalProbe)
        }
        let missing = probes.filter { !$0.available }
        let unavailable = Set(missing.map(\.capability))
        return RemindersRuntimeHealth(
            frameworkLoaded: dto.frameworkLoaded,
            frameworkPath: dto.frameworkPath,
            capabilities: Set(probes.map(\.capability)).subtracting(unavailable).sorted(),
            missingRequired: Set(missing.filter { !$0.optional }.map(\.capability)).sorted(),
            missingOptional: Set(missing.filter(\.optional).map(\.capability)).sorted(),
            probes: probes
        )
    }

    #if DEBUG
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
    #endif

    public static func translateError(_ error: any Error) -> SmithError {
        if let smithError = error as? SmithError {
            return smithError
        }
        let error = error as NSError
        let classification: (String, SmithExitCode)
        switch error.domain == CRKErrorDomain ? CRKError.Code(rawValue: error.code) : nil {
        case .frameworkLoadFailed, .classUnavailable, .selectorUnavailable, .signatureMismatch:
            classification = ("capability_unavailable", .runtimeOrUncertainFailure)
        case .objectNotFound:
            classification = ("not_found", .notFound)
        case .preconditionFailed:
            classification = ("precondition_failed", .usageError)
        case .saveFailed:
            classification = ("save_failed", .runtimeOrUncertainFailure)
        case .verificationMismatch:
            classification = ("verification_mismatch", .runtimeOrUncertainFailure)
        case .objCException:
            classification = ("objc_exception", .runtimeOrUncertainFailure)
        default:
            classification = ("reminders_runtime_error", .runtimeOrUncertainFailure)
        }
        let message: String
        if classification.0 == "save_failed", let native = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            message = "\(native.localizedDescription) [\(native.domain) (\(native.code))]"
        } else {
            message = error.localizedDescription
        }
        return SmithError(code: classification.0, message: message, exitCode: classification.1)
    }
}

/// Resolved street-confirmed geofence coordinate produced before any store write.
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

/// Async pre-write geocoding seam (backed by 10s-bounded `MKGeocodingRequest` in production).
public protocol RemindersGeocoder: Sendable {
    func resolveGeofence(_ input: ReminderLocationInput) async throws -> ResolvedGeofence
}

/// Exact not-found errors every Reminders lookup throws (exit 3), matching the Reminders Shipped Skill.
enum RemindersNotFound {
    static func reminder(_ message: String = "No matching Reminder.") -> SmithError {
        SmithError(code: "reminder_not_found", message: message, exitCode: .notFound)
    }

    static func list(_ message: String = "No matching Reminder List.") -> SmithError {
        SmithError(
            code: "list_not_found", message: message, exitCode: .notFound,
            hint: "Run cobble reminders lists to see list names."
        )
    }

    static func section(_ message: String = "No matching Section in this Reminder List.") -> SmithError {
        SmithError(
            code: "section_not_found", message: message, exitCode: .notFound,
            hint: "Run cobble reminders sections --list <list> to see Section names."
        )
    }

    static func group(_ message: String = "No matching List Group.") -> SmithError {
        SmithError(
            code: "group_not_found", message: message, exitCode: .notFound,
            hint: "Run cobble reminders groups to see List Group names."
        )
    }

    static func account(_ name: String) -> SmithError {
        SmithError(
            code: "account_not_found", message: "No Reminders account is named '\(name)'.", exitCode: .notFound,
            hint: "Run cobble reminders lists to see account names."
        )
    }
}
