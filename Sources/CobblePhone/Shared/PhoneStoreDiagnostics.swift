import Foundation
import SmithCore
import SmithSQLite

/// File-level facts about one Phone WAL store; `nil` flags mean the store was not inspected.
struct PhoneWALDiagnosticSnapshot: Sendable, Equatable {
    let fullDiskAccess: String
    let storePresent: Bool
    let walMode: Bool?
    let shmPresent: Bool?
    let walBytes: Int64?
    let storeUpdatedAt: Date?
    let stale: Bool?
}

/// Passive freshness and WAL checks shared by Call History and Voicemail.
enum PhoneStoreDiagnostics {
    static let staleThresholdSeconds: TimeInterval = 86_400

    /// Reads file metadata only, and only when probing is allowed and Full Disk Access is granted.
    static func inspectWALStore(
        at url: URL, fullDiskAccess: TCCGrantState, probeStore: Bool, now: Date = Date()
    ) -> PhoneWALDiagnosticSnapshot {
        let present = probeStore && fullDiskAccess == .granted && FileManager.default.fileExists(atPath: url.path)
        let freshness = present ? SmithSQLiteWALStore.freshness(at: url) : nil
        return PhoneWALDiagnosticSnapshot(
            fullDiskAccess: fullDiskAccess.rawValue,
            storePresent: present,
            walMode: present ? SmithSQLiteWALStore.walHeaderIndicatesWALMode(at: url) : nil,
            shmPresent: present ? SmithSQLiteWALStore.shmPresent(at: url) : nil,
            walBytes: present ? SmithSQLiteWALStore.walByteCount(at: url) : nil,
            storeUpdatedAt: freshness?.latestModifiedAt,
            stale: freshness?.isStale(threshold: staleThresholdSeconds, now: now)
        )
    }

    /// The store's last modification date, only when it is older than the stale threshold.
    static func staleModifiedAt(of url: URL, now: Date) -> Date? {
        let freshness = SmithSQLiteWALStore.freshness(at: url)
        return freshness.isStale(threshold: staleThresholdSeconds, now: now) ? freshness.latestModifiedAt : nil
    }

    static func staleWarning(store: String, modifiedAt: Date) -> String {
        "Local \(store) store last modified at \(modifiedAt.ISO8601Format()) (>24h ago); "
            + "macOS updates this database asynchronously."
    }
}
