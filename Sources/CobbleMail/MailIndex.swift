import Foundation
import SmithCore
import SmithSQLite

struct MailIndex {
    private static let permits = DispatchSemaphore(value: 4)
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
        let candidates = folders.compactMap { folder -> (Int, Self)? in
            let name = folder.lastPathComponent
            let url = folder.appendingPathComponent("MailData/Envelope Index")
            guard name.first == "V", let version = Int(name.dropFirst()), version >= 0,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (version, Self(version: name, url: url))
        }
        guard let index = candidates.max(by: { $0.0 < $1.0 })?.1 else { throw notReady }
        return index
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

    var shmPresent: Bool { FileManager.default.fileExists(atPath: url.path + "-shm") }

    func read<T>(_ body: (SmithSQLiteConnection) throws -> T) throws -> T {
        guard shmPresent else { throw Self.notReady }
        guard Self.permits.wait(timeout: .now()) == .success else {
            throw SmithError(code: "mail_index_busy", message: "All Mail index readers are in use.", retrySafe: true)
        }
        defer { Self.permits.signal() }
        let policy = SmithSQLitePolicy(busyTimeoutMilliseconds: 0, maxBusyRetries: 0)
        do {
            return try SmithSQLiteDatabase.withSnapshot(at: url.path, policy: policy) { database in
                let mode = try database.query("PRAGMA journal_mode") { $0.string(at: 0) }
                guard mode.first == "wal", shmPresent else { throw Self.notReady }
                try Self.checkSchema(database)
                return try body(database)
            }
        } catch SmithSQLiteError.permissionDenied {
            throw Self.fullDiskAccessRequired
        } catch SmithSQLiteError.busy {
            throw SmithError(code: "mail_index_busy", message: "Mail is updating its index.", retrySafe: true)
        } catch is SmithSQLiteError {
            throw Self.notReady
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
        func modified(_ path: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        let index = modified(url.path)
        let wal = modified(url.path + "-wal")
        return MailIndexFreshness(storeVersion: version, indexModifiedAt: index, walModifiedAt: wal,
                                  latestTimestamp: [index, wal].compactMap { $0 }.max(),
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
