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
                let access = environment.fullDiskAccessState(executionMode: mode)
                let diagnostic = VoicemailDoctorDiagnostic.inspect(
                    fullDiskAccess: access,
                    probeStore: environment.isLiveEnvironment
                )
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                return [DomainDoctorDiagnostic(key: "voicemail", payload: try? encoder.encode(diagnostic))]
            }
        ))
    }
}

public extension VoicemailDoctorDiagnostic {
    /// Passive probe: file metadata always, SQLite only with Full Disk Access and an existing `-shm`.
    static func inspect(
        fullDiskAccess: TCCGrantState,
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        probeStore: Bool = true,
        now: Date = Date()
    ) -> VoicemailDoctorDiagnostic {
        let storeURL = VoicemailStorePaths.databaseURL(in: dataStoreURL)
        let assetsURL = VoicemailStorePaths.assetsDirectoryURL(in: dataStoreURL)
        let granted = probeStore && fullDiskAccess == .granted
        let storePresent = granted && FileManager.default.fileExists(atPath: storeURL.path)
        let shmPresent = storePresent && SmithSQLiteWALStore.shmPresent(at: storeURL)
        let freshness = storePresent ? SmithSQLiteWALStore.freshness(at: storeURL) : nil
        var schemaSupported: Bool?
        var newestVoicemailAt: Date?
        if granted, shmPresent {
            do {
                let newest = try SmithSQLiteWALStore.shared(for: storeURL).read(
                    at: storeURL, errors: PhoneErrors.voicemailWALStoreErrors
                ) { database -> Date? in
                    _ = try VoicemailSchemaResolver.resolve(database)
                    let sql = "SELECT MAX(ZDATECREATED) FROM \(VoicemailSchemaConstants.messageTable) "
                        + "WHERE ZDATEDELETED IS NULL"
                    let rows = try database.query(sql) { $0.double(at: 0) }
                    return rows.first.flatMap { $0 }.map(Date.init(timeIntervalSinceReferenceDate:))
                }
                schemaSupported = true
                newestVoicemailAt = newest
            } catch let error as SmithError where error.code == "voicemail_schema_unsupported" {
                schemaSupported = false
            } catch {
                schemaSupported = nil
            }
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
