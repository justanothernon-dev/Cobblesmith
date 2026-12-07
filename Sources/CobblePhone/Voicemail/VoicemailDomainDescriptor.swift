import Foundation
import SmithCore
import SmithSQLite

/// Registers the read-only `voicemail` domain (`voicemail:r`, `allowDirect: false`) in `DomainRegistry`.
public enum CobbleVoicemailDomain {
    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(DomainDescriptor(
            id: "voicemail",
            writeLane: nil,
            capabilityLevels: ["r"],
            allowDirect: false,
            requiresScopedAccounts: false,
            inspectDiagnostics: { mode, environment in
                let access = environment.inspectSnapshot(executionMode: mode).permissions.fullDiskAccess
                let diagnostic = VoicemailDoctorDiagnostic.inspect(fullDiskAccess: access)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                return [DomainDoctorDiagnostic(key: "voicemail", payload: try? encoder.encode(diagnostic))]
            }
        ))
    }
}

extension VoicemailDoctorDiagnostic {
    /// Passive probe: file metadata always, SQLite only with Full Disk Access and an existing `-shm`.
    static func inspect(
        fullDiskAccess: TCCGrantState,
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        now: Date = Date()
    ) -> VoicemailDoctorDiagnostic {
        let storeURL = VoicemailStorePaths.databaseURL(in: dataStoreURL)
        let assetsURL = VoicemailStorePaths.assetsDirectoryURL(in: dataStoreURL)
        let granted = fullDiskAccess == .granted
        let storePresent = granted && FileManager.default.fileExists(atPath: storeURL.path)
        let shmPresent = storePresent && SmithSQLiteWALStore.shmPresent(at: storeURL)
        let freshness = storePresent ? SmithSQLiteWALStore.freshness(at: storeURL) : nil
        var schemaSupported: Bool?
        var newestVoicemailAt: Date?
        if granted, shmPresent {
            let errors = SmithSQLiteWALStoreErrors(
                fullDiskAccessRequired: { PhoneErrors.fullDiskAccessRequired(domain: "Voicemail", status: $0) },
                notReady: { PhoneErrors.voicemailStoreNotReady() },
                busy: { PhoneErrors.voicemailStoreBusy() }
            )
            let probe = try? SmithSQLiteWALStore().read(at: storeURL, errors: errors) { database -> Date? in
                _ = try VoicemailSchemaResolver.resolve(database)
                let sql = "SELECT MAX(ZDATECREATED) FROM \(VoicemailSchemaConstants.messageTable) "
                    + "WHERE ZDATEDELETED IS NULL"
                let newest = try database.query(sql) { $0.double(at: 0) }
                return newest.first.flatMap { $0 }.map(Date.init(timeIntervalSinceReferenceDate:))
            }
            schemaSupported = probe != nil
            newestVoicemailAt = probe ?? nil
        }
        return VoicemailDoctorDiagnostic(
            fullDiskAccess: fullDiskAccess.rawValue,
            storePresent: storePresent,
            assetsPresent: granted && FileManager.default.fileExists(atPath: assetsURL.path),
            walMode: storePresent && SmithSQLiteWALStore.walHeaderIndicatesWALMode(at: storeURL),
            shmPresent: shmPresent,
            walBytes: storePresent ? SmithSQLiteWALStore.walByteCount(at: storeURL) : nil,
            storeUpdatedAt: freshness?.latestModifiedAt,
            stale: freshness?.isStale(threshold: VoicemailSchemaConstants.staleThresholdSeconds, now: now) ?? false,
            schemaSupported: schemaSupported,
            newestVoicemailAt: newestVoicemailAt
        )
    }
}
