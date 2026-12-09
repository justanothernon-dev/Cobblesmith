import Foundation
import SmithCore
import SmithSQLite

/// Registers the read-only `voicemail` domain (`allowDirect: false`) in `DomainRegistry`.
public enum CobbleVoicemailDomain {
    public static let descriptor = DomainDescriptor(
        id: "voicemail",
        writeLane: nil,
        allowDirect: false,
        inspectDiagnostics: { mode, environment, _ in
            let access = environment.fullDiskAccessState(executionMode: mode)
            let diagnostic = VoicemailDoctorDiagnostic.inspect(
                fullDiskAccess: access,
                probeStore: environment.isLiveEnvironment
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return [DomainDoctorDiagnostic(key: "voicemail", payload: try? encoder.encode(diagnostic))]
        }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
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
        let store = PhoneStoreDiagnostics.inspectWALStore(
            at: storeURL, fullDiskAccess: fullDiskAccess, probeStore: probeStore, now: now
        )
        let granted = probeStore && fullDiskAccess == .granted
        let shmPresent = store.shmPresent ?? false
        var schemaSupported: Bool?
        var newestVoicemailAt: Date?
        if shmPresent {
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
            fullDiskAccess: store.fullDiskAccess,
            storePresent: store.storePresent,
            assetsPresent: granted && FileManager.default.fileExists(atPath: assetsURL.path),
            walMode: store.walMode ?? false,
            shmPresent: shmPresent,
            walBytes: store.walBytes,
            storeUpdatedAt: store.storeUpdatedAt,
            stale: store.stale ?? false,
            schemaSupported: schemaSupported,
            newestVoicemailAt: newestVoicemailAt
        )
    }
}
