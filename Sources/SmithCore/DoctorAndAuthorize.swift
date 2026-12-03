import Foundation

/// Classification of the active binary or Permission Host code signature.
public enum SignatureKind: String, Codable, Sendable, Equatable {
    case localCertificate = "local_certificate"
    case developerID = "developer_id"
    case adhoc
    case unsigned
}

/// Read-only status of a macOS privacy grant without triggering OS prompts.
public enum TCCGrantState: String, Codable, Sendable, Equatable {
    case granted
    case notDetermined = "not_determined"
    case denied
    case restricted
    case unknown
    case onDemand = "on_demand"
}

/// Execution mode reported by `cobble doctor`.
public enum DoctorExecutionMode: String, Codable, Sendable, Equatable {
    case permissionHost = "permission_host"
    case direct
}

/// Read-only authorization state for Apple Contacts access without triggering OS prompts.
public enum ContactsAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// Read-only authorization state for Apple Calendars access without triggering OS prompts.
public enum CalendarsAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case writeOnly = "write_only"
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// Read-only authorization state for Apple Photos Read/Write access without triggering OS prompts.
public enum PhotosAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case limited
    case addOnly = "add_only"
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// Dynamic map of privacy grant states across base macOS TCC domains and registered Apple apps.
public struct PermissionSummary: Codable, Sendable, Equatable {
    public private(set) var entries: [String: String]

    public init(_ entries: [String: String] = [:]) {
        self.entries = entries
    }

    public init(
        contacts: ContactsAccessStatus = .granted,
        calendars: CalendarsAccessStatus? = nil,
        photos: PhotosAccessStatus? = nil,
        fullDiskAccess: TCCGrantState = .granted,
        accessibility: TCCGrantState = .granted,
        automation: TCCGrantState = .onDemand,
        extra: [String: String] = [:]
    ) {
        var map = extra
        map["contacts"] = contacts.rawValue
        if let calendars { map["calendars"] = calendars.rawValue }
        if let photos { map["photos"] = photos.rawValue }
        map["fullDiskAccess"] = fullDiskAccess.rawValue
        map["accessibility"] = accessibility.rawValue
        map["automation"] = automation.rawValue
        self.entries = map
    }

    public subscript(_ key: String) -> String? {
        get { entries[key] }
        set { entries[key] = newValue }
    }

    public func merging(_ other: [String: String]) -> PermissionSummary {
        var copy = entries
        for (key, value) in other {
            copy[key] = value
        }
        return PermissionSummary(copy)
    }

    public var contacts: ContactsAccessStatus {
        entries["contacts"].flatMap(ContactsAccessStatus.init(rawValue:)) ?? .notDetermined
    }

    public var calendars: CalendarsAccessStatus? {
        entries["calendars"].flatMap(CalendarsAccessStatus.init(rawValue:))
    }

    public var photos: PhotosAccessStatus? {
        entries["photos"].flatMap(PhotosAccessStatus.init(rawValue:))
    }

    public var fullDiskAccess: TCCGrantState {
        entries["fullDiskAccess"].flatMap(TCCGrantState.init(rawValue:)) ?? .unknown
    }

    public var accessibility: TCCGrantState {
        entries["accessibility"].flatMap(TCCGrantState.init(rawValue:)) ?? .denied
    }

    public var automation: TCCGrantState {
        entries["automation"].flatMap(TCCGrantState.init(rawValue:)) ?? .onDemand
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.entries = try container.decode([String: String].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        for key in entries.keys.sorted() {
            if let value = entries[key] {
                try container.encode(value, forKey: DynamicCodingKey(key))
            }
        }
    }
}

/// Point-in-time read-only snapshot inspected by `DoctorService` and `AuthorizeService`.
public struct SystemSnapshot: Codable, Sendable, Equatable {
    public let bundleIdentifier: String?
    public let appBundlePath: String?
    public let executionMode: DoctorExecutionMode
    public let signatureKind: SignatureKind
    public let signingIdentity: String?
    public let entitlements: [String]
    public let permissions: PermissionSummary
    public let phoneNumberMetadataReady: Bool
    public let bundledSkills: [String]

    public init(
        bundleIdentifier: String?,
        appBundlePath: String?,
        executionMode: DoctorExecutionMode,
        signatureKind: SignatureKind,
        signingIdentity: String?,
        entitlements: [String],
        permissions: PermissionSummary,
        phoneNumberMetadataReady: Bool,
        bundledSkills: [String]
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appBundlePath = appBundlePath
        self.executionMode = executionMode
        self.signatureKind = signatureKind
        self.signingIdentity = signingIdentity
        self.entitlements = entitlements
        self.permissions = permissions
        self.phoneNumberMetadataReady = phoneNumberMetadataReady
        self.bundledSkills = bundledSkills
    }
}

/// Seam abstracting read-only macOS environment probes and interactive permission authorization.
public protocol SystemEnvironment: Sendable {
    var isInteractiveTTY: Bool { get }
    var isLiveEnvironment: Bool { get }
    func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot
    func requestContactsAccess() throws -> ContactsAccessStatus
    /// Shows the system Accessibility prompt; only `cobble authorize` may call this.
    func requestAccessibilityAccess() -> TCCGrantState
    func fixturePermissionStatus(for key: String) -> String?
    func requestFixturePermission(for key: String) throws -> String?
}

public extension SystemEnvironment {
    var isLiveEnvironment: Bool { true }
    func fixturePermissionStatus(for key: String) -> String? { nil }
    func requestFixturePermission(for key: String) throws -> String? { nil }
}

/// Structured result emitted by `cobble doctor`.
public struct DoctorReport: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = [
        "healthy", "phoneNumberMetadataReady", "frameworkLoaded",
        "remStoreInstantiated", "saveCalled", "available", "shmPresent", "walMode", "storePresent", "present"
    ]
    public let executionMode: DoctorExecutionMode
    public let bundleIdentifier: String?
    public let appBundlePath: String?
    public let signatureKind: SignatureKind
    public let signingIdentity: String?
    public let entitlements: [String]
    public let permissions: PermissionSummary
    public let phoneNumberMetadataReady: Bool
    public let bundledSkills: [String]
    public let domainDiagnostics: [String: Data]
    public let orphanedMessagesPids: [Int32]
    public let version: String
    public let commit: String
    public let healthy: Bool
    public let remediations: [String]

    public init(
        snapshot: SystemSnapshot,
        permissions: PermissionSummary? = nil,
        domainDiagnostics: [String: Data] = [:],
        orphanedMessagesPids: [Int32] = [],
        version: String = SmithCore.version,
        commit: String = SmithCore.buildCommit,
        healthy: Bool,
        remediations: [String]
    ) {
        self.executionMode = snapshot.executionMode
        self.bundleIdentifier = snapshot.bundleIdentifier
        self.appBundlePath = snapshot.appBundlePath
        self.signatureKind = snapshot.signatureKind
        self.signingIdentity = snapshot.signingIdentity
        self.entitlements = snapshot.entitlements
        self.permissions = permissions ?? snapshot.permissions
        self.phoneNumberMetadataReady = snapshot.phoneNumberMetadataReady
        self.bundledSkills = snapshot.bundledSkills
        self.domainDiagnostics = domainDiagnostics
        self.orphanedMessagesPids = orphanedMessagesPids
        self.version = version
        self.commit = commit
        self.healthy = healthy
        self.remediations = remediations
    }

    public func diagnostic<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = domainDiagnostics[key] else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case executionMode
        case bundleIdentifier
        case appBundlePath
        case signatureKind
        case signingIdentity
        case entitlements
        case permissions
        case phoneNumberMetadataReady
        case bundledSkills
        case orphanedMessagesPids
        case version
        case commit
        case healthy
        case remediations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        executionMode = try container.decode(DoctorExecutionMode.self, forKey: .executionMode)
        bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        appBundlePath = try container.decodeIfPresent(String.self, forKey: .appBundlePath)
        signatureKind = try container.decode(SignatureKind.self, forKey: .signatureKind)
        signingIdentity = try container.decodeIfPresent(String.self, forKey: .signingIdentity)
        entitlements = try container.decodeIfPresent([String].self, forKey: .entitlements) ?? []
        permissions = try container.decode(PermissionSummary.self, forKey: .permissions)
        phoneNumberMetadataReady = try container.decode(Bool.self, forKey: .phoneNumberMetadataReady)
        bundledSkills = try container.decodeIfPresent([String].self, forKey: .bundledSkills) ?? []
        orphanedMessagesPids = try container.decodeIfPresent([Int32].self, forKey: .orphanedMessagesPids) ?? []
        version = try container.decode(String.self, forKey: .version)
        commit = try container.decode(String.self, forKey: .commit)
        healthy = try container.decode(Bool.self, forKey: .healthy)
        remediations = try container.decodeIfPresent([String].self, forKey: .remediations) ?? []

        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        var extras: [String: Data] = [:]
        let encoder = JSONEncoder()
        for key in dynamic.allKeys where !known.contains(key.stringValue) {
            if let value = try? dynamic.decode(JSONValue.self, forKey: key),
               let encoded = try? encoder.encode(value) {
                extras[key.stringValue] = encoded
            }
        }
        domainDiagnostics = extras
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(executionMode, forKey: .executionMode)
        try container.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encodeIfPresent(appBundlePath, forKey: .appBundlePath)
        try container.encode(signatureKind, forKey: .signatureKind)
        try container.encodeIfPresent(signingIdentity, forKey: .signingIdentity)
        try container.encode(entitlements, forKey: .entitlements)
        try container.encode(permissions, forKey: .permissions)
        try container.encode(phoneNumberMetadataReady, forKey: .phoneNumberMetadataReady)
        try container.encode(bundledSkills, forKey: .bundledSkills)
        try container.encode(orphanedMessagesPids, forKey: .orphanedMessagesPids)
        try container.encode(version, forKey: .version)
        try container.encode(commit, forKey: .commit)
        try container.encode(healthy, forKey: .healthy)
        try container.encode(remediations, forKey: .remediations)

        var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
        let decoder = JSONDecoder()
        for key in domainDiagnostics.keys.sorted() {
            if let data = domainDiagnostics[key],
               let jsonValue = try? decoder.decode(JSONValue.self, from: data) {
                try dynamic.encode(jsonValue, forKey: DynamicCodingKey(key))
            }
        }
    }
}

/// Structured result emitted by `cobble authorize`.
public struct AuthorizeReport: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = [
        "contactsPrompted", "calendarsPrompted", "remindersPrompted", "photosPrompted", "accessibilityPrompted"
    ]
    public let before: PermissionSummary
    public let after: PermissionSummary
    public let prompted: [String: Bool]
    public let manualSteps: [String]

    public var contactsPrompted: Bool { prompted["contactsPrompted"] ?? false }
    public var calendarsPrompted: Bool { prompted["calendarsPrompted"] ?? false }
    public var remindersPrompted: Bool { prompted["remindersPrompted"] ?? false }
    public var photosPrompted: Bool { prompted["photosPrompted"] ?? false }
    public var accessibilityPrompted: Bool { prompted["accessibilityPrompted"] ?? false }

    public init(
        before: PermissionSummary,
        after: PermissionSummary,
        prompted: [String: Bool],
        manualSteps: [String]
    ) {
        self.before = before
        self.after = after
        self.prompted = prompted
        self.manualSteps = manualSteps
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case before
        case after
        case manualSteps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        before = try container.decode(PermissionSummary.self, forKey: .before)
        after = try container.decode(PermissionSummary.self, forKey: .after)
        manualSteps = try container.decodeIfPresent([String].self, forKey: .manualSteps) ?? []
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        var flags: [String: Bool] = [:]
        for key in dynamic.allKeys where !known.contains(key.stringValue) {
            if let flag = try? dynamic.decode(Bool.self, forKey: key) {
                flags[key.stringValue] = flag
            }
        }
        prompted = flags
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(before, forKey: .before)
        try container.encode(after, forKey: .after)
        try container.encode(manualSteps, forKey: .manualSteps)
        var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
        for key in prompted.keys.sorted() {
            if let value = prompted[key] {
                try dynamic.encode(value, forKey: DynamicCodingKey(key))
            }
        }
    }
}
