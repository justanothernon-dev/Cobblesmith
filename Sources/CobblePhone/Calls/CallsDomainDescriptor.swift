import Foundation
import SmithCore
import SmithSQLite

/// Registers the read-only `calls` domain (`calls:r`, `allowDirect: false`) in `DomainRegistry`.
public enum CobbleCallsDomain {
    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(DomainDescriptor(
            id: "calls",
            writeLane: nil,
            capabilityLevels: ["r"],
            allowDirect: false,
            requiresScopedAccounts: false,
            inspectDiagnostics: { mode, environment in
                let access = environment.fullDiskAccessState(executionMode: mode)
                let diagnostic = CallsDoctorDiagnostic.inspect(
                    fullDiskAccess: access,
                    probeStore: environment.isLiveEnvironment
                )
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                return [DomainDoctorDiagnostic(key: "calls", payload: try? encoder.encode(diagnostic))]
            }
        ))
    }
}

public extension CallsDoctorDiagnostic {
    /// Passive probe: file metadata always, SQLite only with Full Disk Access and an existing `-shm`.
    static func inspect(
        fullDiskAccess: TCCGrantState,
        storeURL: URL = CallsStorePaths.defaultDatabaseURL(),
        probeStore: Bool = true,
        now: Date = Date()
    ) -> CallsDoctorDiagnostic {
        let granted = probeStore && fullDiskAccess == .granted
        let storePresent = granted && FileManager.default.fileExists(atPath: storeURL.path)
        let shmPresent = storePresent && SmithSQLiteWALStore.shmPresent(at: storeURL)
        let freshness = storePresent ? SmithSQLiteWALStore.freshness(at: storeURL) : nil
        var schemaSupported: Bool?
        var newestCallAt: Date?
        if granted, shmPresent {
            do {
                let newest = try SmithSQLiteWALStore.shared(for: storeURL).read(
                    at: storeURL, errors: PhoneErrors.callsWALStoreErrors
                ) { database -> Date? in
                    _ = try CallsSchemaResolver.resolve(database)
                    let rows = try database.query("SELECT MAX(ZDATE) FROM ZCALLRECORD") { $0.double(at: 0) }
                    return rows.first.flatMap { $0 }.map(Date.init(timeIntervalSinceReferenceDate:))
                }
                schemaSupported = true
                newestCallAt = newest
            } catch let error as SmithError where error.code == "calls_schema_unsupported" {
                schemaSupported = false
            } catch {
                schemaSupported = nil
            }
        }
        return CallsDoctorDiagnostic(
            fullDiskAccess: fullDiskAccess.rawValue,
            storePresent: storePresent,
            walMode: storePresent && SmithSQLiteWALStore.walHeaderIndicatesWALMode(at: storeURL),
            shmPresent: shmPresent,
            walBytes: storePresent ? SmithSQLiteWALStore.walByteCount(at: storeURL) : nil,
            storeUpdatedAt: freshness?.latestModifiedAt,
            stale: freshness?.isStale(threshold: CallsSchemaConstants.staleThresholdSeconds, now: now) ?? false,
            schemaSupported: schemaSupported,
            newestCallAt: newestCallAt
        )
    }
}
