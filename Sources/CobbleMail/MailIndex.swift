import Foundation
import SmithCore
import SmithSQLite

struct MailIndex {
    private static let store = SmithSQLiteWALStore(
        policy: SmithSQLitePolicy(busyTimeoutMilliseconds: 0, maxBusyRetries: 0)
    )
    private static let errors = SmithSQLiteWALStoreErrors(
        fullDiskAccessRequired: { _ in MailIndex.fullDiskAccessRequired },
        notReady: { MailIndex.notReady },
        busy: { SmithError(code: "mail_index_busy", message: "The Mail index is busy.", retrySafe: true) }
    )
    let version: String
    let url: URL

    static func locate() throws -> Self {
        let root = SmithPaths.homeDirectoryURL().appendingPathComponent("Library/Mail")
        let folders: [URL]
        do {
            folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch let error as NSError {
            if isPermissionDenied(error) { throw fullDiskAccessRequired }
            throw notReady
        }
        var sawPermissionDenied = false
        let candidates = folders.compactMap { folder -> (Int, Self)? in
            let name = folder.lastPathComponent
            let url = folder.appendingPathComponent("MailData/Envelope Index")
            guard name.first == "V", let version = Int(name.dropFirst()), version >= 0 else { return nil }
            if access(url.path, F_OK) == 0 {
                return (version, Self(version: name, url: url))
            }
            if errno == EACCES || errno == EPERM { sawPermissionDenied = true }
            return nil
        }
        if let index = candidates.max(by: { $0.0 < $1.0 })?.1 { return index }
        if sawPermissionDenied { throw fullDiskAccessRequired }
        throw notReady
    }

    static var fullDiskAccessRequired: SmithError {
        SmithError(
            code: "full_disk_access_required",
            message: "Full Disk Access is required to read Apple Mail's local store.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "full_disk_access",
            status: "denied",
            remediation: "Enable Full Disk Access for Cobblesmith.app in "
                + "System Settings > Privacy & Security > Full Disk Access."
        )
    }

    private static func isPermissionDenied(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoPermission.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(EPERM) || error.code == Int(EACCES) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isPermissionDenied(underlying) }
        return false
    }

    static var notReady: SmithError {
        SmithError(code: "mail_index_not_ready", message: "The Mail Envelope Index is unavailable.",
                   remediation: "Open Mail.app to prepare the local index and check Full Disk Access.", retrySafe: true)
    }

    func storeIdentity() throws -> String {
        try read { database in
            let uuid = try? database.query("SELECT value FROM properties WHERE key = 'UUID'") {
                $0.string(at: 0)
            }.first ?? nil
            return uuid.map { "\(version):\($0)" } ?? version
        }
    }

    func read<T>(_ body: (SmithSQLiteConnection) throws -> T) throws -> T {
        try Self.store.read(at: url, errors: Self.errors) { database in
            try Self.checkSchema(database)
            return try body(database)
        }
    }

    private static func checkSchema(_ database: SmithSQLiteConnection) throws {
        let columns = [
            "mailboxes": "ROWID, url, source, total_count, unread_count",
            "messages": "ROWID, mailbox, sender, subject, subject_prefix, summary, global_message_id, "
                + "date_received, flags, conversation_id",
            "subjects": "ROWID, subject", "summaries": "ROWID, summary", "addresses": "ROWID, address, comment",
            "message_global_data": "ROWID, message_id_header", "recipients": "message, address, type, position",
            "attachments": "message", "labels": "message_id, mailbox_id"
        ]
        for (table, fields) in columns {
            try database.forEachRow("SELECT \(fields) FROM \(table) LIMIT 0") { _ in }
        }
    }

    func freshness(newest: Double?) -> MailIndexFreshness {
        let freshness = SmithSQLiteWALStore.freshness(at: url)
        return MailIndexFreshness(storeVersion: version, indexModifiedAt: freshness.mainModifiedAt,
                                  walModifiedAt: freshness.walModifiedAt, latestTimestamp: freshness.latestModifiedAt,
                                  newestDateReceived: newest.map(Date.init(timeIntervalSince1970:)))
    }
}

public struct MailIndexFreshness: Encodable, Sendable {
    let storeVersion: String
    let indexModifiedAt: Date?
    let walModifiedAt: Date?
    let latestTimestamp: Date?
    let newestDateReceived: Date?
}
