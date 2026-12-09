import Foundation
import SmithCore
import SmithSQLite

/// Registers the read-only `calls` domain (`allowDirect: false`) in `DomainRegistry`.
public enum CobbleCallsDomain {
    public static let descriptor = DomainDescriptor(
        id: "calls",
        writeLane: nil,
        allowDirect: false,
        inspectDiagnostics: { mode, environment, _ in
            let access = environment.fullDiskAccessState(executionMode: mode)
            let diagnostic = CallsDoctorDiagnostic.inspect(
                fullDiskAccess: access,
                probeStore: environment.isLiveEnvironment
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return [DomainDoctorDiagnostic(key: "calls", payload: try? encoder.encode(diagnostic))]
        }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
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
        let store = PhoneStoreDiagnostics.inspectWALStore(
            at: storeURL, fullDiskAccess: fullDiskAccess, probeStore: probeStore, now: now
        )
        let shmPresent = store.shmPresent ?? false
        var schemaSupported: Bool?
        var newestCallAt: Date?
        if shmPresent {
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
            fullDiskAccess: store.fullDiskAccess,
            storePresent: store.storePresent,
            walMode: store.walMode ?? false,
            shmPresent: shmPresent,
            walBytes: store.walBytes,
            storeUpdatedAt: store.storeUpdatedAt,
            stale: store.stale ?? false,
            schemaSupported: schemaSupported,
            newestCallAt: newestCallAt
        )
    }
}
