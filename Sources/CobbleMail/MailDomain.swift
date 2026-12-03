import Foundation
import SmithCore

public enum CobbleMailDomain {
    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(DomainDescriptor(
            id: "mail", writeLane: "mail", capabilityLevels: ["r", "draft", "rw", "send"],
            allowDirect: false, requiresScopedAccounts: true, validateConfig: MailConfiguration.validate,
            inspectDiagnostics: { mode, environment in
                let access = environment.inspectSnapshot(executionMode: mode).permissions.fullDiskAccess.rawValue
                let diagnostic = MailDiagnostic(fullDiskAccess: access)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                return [DomainDoctorDiagnostic(key: "mail", payload: try? encoder.encode(diagnostic))]
            }
        ))
    }
}

private struct MailDiagnostic: Encodable {
    let fullDiskAccess: String
    let storeVersion: String?
    let storePresent: Bool
    let walMode: Bool
    let shmPresent: Bool
    let indexFreshness: MailIndexFreshness?
    /// Counters only: reading them never touches the Keychain.
    let bodyIndex = MailBodyIndex.live().status()

    init(fullDiskAccess: String) {
        self.fullDiskAccess = fullDiskAccess
        let index = try? MailIndex.locate()
        storePresent = index != nil
        storeVersion = index?.version
        shmPresent = index?.shmPresent ?? false
        // The two file-format version bytes report WAL even after a clean shutdown, without opening SQLite.
        if let index, let file = try? FileHandle(forReadingFrom: index.url) {
            defer { try? file.close() }
            let header = try? file.read(upToCount: 20)
            walMode = header?.count == 20 && header?.suffix(2) == Data([2, 2])
        } else {
            walMode = false
        }
        // Doctor is owner-only. Scoped command freshness uses only its selected accounts.
        let newest = try? index?.read { database in
            try database.query("SELECT MAX(date_received) FROM messages") { $0.double(at: 0) }.first ?? nil
        }
        indexFreshness = index?.freshness(newest: newest)
    }
}
