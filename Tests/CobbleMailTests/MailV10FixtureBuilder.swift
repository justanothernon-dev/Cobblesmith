import CryptoKit
import Darwin
import Foundation
import SmithCore
import SQLite3

struct SyntheticAttachment: Sendable {
    let name: String
    let mimeType: String
    let data: Data
    let cachedOnDisk: Bool

    init(name: String, mimeType: String, data: Data, cachedOnDisk: Bool = true) {
        self.name = name
        self.mimeType = mimeType
        self.data = data
        self.cachedOnDisk = cachedOnDisk
    }
}

struct SyntheticEmailSpec: Sendable {
    var rowID: Int64?
    var subject: String
    var senderAddress: String
    var senderName: String?
    var toAddresses: [(address: String, name: String?)]
    var ccAddresses: [(address: String, name: String?)] = []
    var dateReceived: Date
    var dateSent: Date?
    var mailboxID: Int64
    var labelMailboxIDs: [Int64] = []
    var read: Bool = false
    var starred: Bool = false
    var deleted: Bool = false
    var conversationID: Int64 = 100
    var internetMessageID: String?
    var includeGlobalData: Bool = true
    var summary: String?
    var plainBody: String?
    var htmlBody: String?
    var partial: Bool = false
    var writeEmlxFile: Bool = true
    var attachments: [SyntheticAttachment] = []
}

final class MailV10FixtureBuilder: @unchecked Sendable {
    let homeURL: URL
    let mailRootURL: URL
    let versionURL: URL
    let indexURL: URL
    let accountsDBURL: URL
    let storeUUID = "99999999-8888-4777-8666-555555555555"

    private var indexDB: OpaquePointer?
    private var accountsDB: OpaquePointer?
    private var mailboxPaths: [Int64: (accountID: String, path: String)] = [:]
    private var accountPK: Int64 = 0

    init(prefix: String = "cbl-mail", versionName: String = "V10") throws {
        homeURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        mailRootURL = homeURL.appendingPathComponent("Library/Mail", isDirectory: true)
        versionURL = mailRootURL.appendingPathComponent(versionName, isDirectory: true)
        indexURL = versionURL.appendingPathComponent("MailData/Envelope Index", isDirectory: false)
        accountsDBURL = homeURL.appendingPathComponent("Library/Accounts/Accounts4.sqlite", isDirectory: false)

        try FileManager.default.createDirectory(
            at: versionURL.appendingPathComponent("MailData/Signatures", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: accountsDBURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: homeURL.appendingPathComponent(".config/cobble", isDirectory: true),
            withIntermediateDirectories: true
        )

        indexDB = try MailFixtureSQL.openReadWrite(path: indexURL.path)
        accountsDB = try MailFixtureSQL.openReadWrite(path: accountsDBURL.path)
        try MailFixtureSQL.exec(indexDB, "PRAGMA journal_mode = WAL;")
        try MailFixtureSQL.exec(indexDB, MailFixtureSQL.envelopeSchemaSQL)
        try MailFixtureSQL.exec(indexDB, MailFixtureSQL.triggerSQL)
        try MailFixtureSQL.run(
            indexDB,
            "INSERT INTO properties (key, value) VALUES ('UUID', ?);",
            bindings: [.text(storeUUID)]
        )
        try MailFixtureSQL.exec(accountsDB, MailFixtureSQL.accountsSchemaSQL)
    }

    deinit {
        closeWriter()
    }

    func closeWriter() {
        if let indexDB { sqlite3_close(indexDB) }
        if let accountsDB { sqlite3_close(accountsDB) }
        indexDB = nil
        accountsDB = nil
    }

    func simulateCleanMailShutdown() {
        closeWriter()
        try? FileManager.default.removeItem(atPath: indexURL.path + "-shm")
    }

    func cleanup() {
        closeWriter()
        try? FileManager.default.removeItem(at: homeURL)
    }

    func addAccount(id: String, name: String, username: String, emailAddress: String? = nil) throws {
        accountPK += 1
        try MailFixtureSQL.run(
            accountsDB,
            "INSERT INTO ZACCOUNT (Z_PK, ZIDENTIFIER, ZACCOUNTDESCRIPTION, ZUSERNAME) VALUES (?, ?, ?, ?);",
            bindings: [.int(accountPK), .text(id), .text(name), .text(username)]
        )
        if let emailAddress {
            try updateAccountsMap(accountID: id, emailAddress: emailAddress)
        }
    }

    @discardableResult
    func addMailbox(accountID: String, path: String, scheme: String = "imap", source: Int64? = nil) throws -> Int64 {
        let encoded = path.split(separator: "/").map { component in
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            return String(component).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(component)
        }.joined(separator: "/")
        let url = "\(scheme)://\(accountID)/\(encoded)"
        try MailFixtureSQL.run(
            indexDB,
            "INSERT INTO mailboxes (url, source) VALUES (?, ?);",
            bindings: [.text(url), source.map(MailFixtureSQL.Binding.int) ?? .null]
        )
        let rowID = sqlite3_last_insert_rowid(indexDB)
        mailboxPaths[rowID] = (accountID, path)
        try FileManager.default.createDirectory(
            at: mailboxDataDirectory(accountID: accountID, path: path),
            withIntermediateDirectories: true
        )
        return rowID
    }

    @discardableResult
    func addEmail(_ spec: SyntheticEmailSpec) throws -> Int64 {
        let subjectID = try internSubject(spec.subject)
        let senderID = try internAddress(address: spec.senderAddress, comment: spec.senderName ?? "")
        let summaryID: Int64? = try spec.summary.map { try internSummary($0) }
        let globalID = try insertGlobalData(spec: spec)
        let rowID = try insertMessageRow(
            spec: spec, subjectID: subjectID, senderID: senderID, summaryID: summaryID, globalID: globalID
        )
        try insertRecipientsAndLabels(rowID: rowID, spec: spec)
        try insertAttachmentsAndWriteFiles(rowID: rowID, spec: spec)
        return rowID
    }

    func writeConfig(_ jsonObject: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: jsonObject, options: [.prettyPrinted, .sortedKeys])
        let url = homeURL.appendingPathComponent(".config/cobble/config.json", isDirectory: false)
        try data.write(to: url, options: .atomic)
    }

    func writeScopes(_ entries: [String: (token: String, domains: [String: ScopeDomainRule])]) throws {
        var scopes: [String: ScopeEntry] = [:]
        for (name, value) in entries {
            scopes[name] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(value.token),
                createdAt: "2026-12-03T16:00:00Z",
                domains: value.domains
            )
        }
        try ScopeStore(url: homeURL.appendingPathComponent(".config/cobble/scopes.json"))
            .save(ScopeFileDocument(scopes: scopes))
    }

    func mailboxDataDirectory(accountID: String, path: String) -> URL {
        let components = [accountID] + path.split(separator: "/").map { "\($0).mbox" }
        return versionURL
            .appendingPathComponent(components.joined(separator: "/"), isDirectory: true)
            .appendingPathComponent(storeUUID, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
    }
}

private extension MailV10FixtureBuilder {
    func updateAccountsMap(accountID: String, emailAddress: String) throws {
        let plistURL = versionURL.appendingPathComponent("MailData/Signatures/AccountsMap.plist", isDirectory: false)
        var dict: [String: Any] = [:]
        if let existing = try? Data(contentsOf: plistURL),
           let parsed = try? PropertyListSerialization.propertyList(from: existing, format: nil) as? [String: Any] {
            dict = parsed
        }
        let encoded = emailAddress.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? emailAddress
        dict[accountID] = ["AccountURL": "imap://\(encoded)@mail.example.test/"]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
    }

    func insertGlobalData(spec: SyntheticEmailSpec) throws -> Int64 {
        guard spec.includeGlobalData else { return 0 }
        let msgHash = Int64.random(in: 1_000_000...9_999_999_999)
        let headerValue = spec.internetMessageID.map { id -> MailFixtureSQL.Binding in
            id.hasPrefix("<") ? .text(id) : .text("<\(id)>")
        } ?? .null
        try MailFixtureSQL.run(
            indexDB,
            "INSERT INTO message_global_data (message_id, message_id_header) VALUES (?, ?);",
            bindings: [.int(msgHash), headerValue]
        )
        return sqlite3_last_insert_rowid(indexDB)
    }

    func insertMessageRow(
        spec: SyntheticEmailSpec, subjectID: Int64, senderID: Int64, summaryID: Int64?, globalID: Int64
    ) throws -> Int64 {
        var flags: Int64 = 0
        if spec.read { flags |= 1 }
        if spec.deleted { flags |= 2 }
        if spec.starred { flags |= 16 }
        let received = Int64(spec.dateReceived.timeIntervalSince1970)
        let sent = Int64((spec.dateSent ?? spec.dateReceived).timeIntervalSince1970)
        let prefixCols = spec.rowID == nil ? "" : "ROWID, "
        let prefixPlaceholders = spec.rowID == nil ? "" : "?, "
        let sql = """
        INSERT INTO messages (\(prefixCols)message_id, global_message_id, sender, subject, summary, date_sent,
          date_received, display_date, mailbox, flags, read, flagged, deleted, size, conversation_id)
        VALUES (\(prefixPlaceholders) ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var bindings: [MailFixtureSQL.Binding] = spec.rowID.map { [.int($0)] } ?? []
        bindings.append(contentsOf: [
            .int(globalID), .int(globalID), .int(senderID), .int(subjectID),
            summaryID.map(MailFixtureSQL.Binding.int) ?? .null,
            .int(sent), .int(received), .int(received), .int(spec.mailboxID), .int(flags),
            .int(spec.read ? 1 : 0), .int(spec.starred ? 1 : 0), .int(spec.deleted ? 1 : 0),
            .int(Int64(spec.plainBody?.utf8.count ?? 64)), .int(spec.conversationID)
        ])
        try MailFixtureSQL.run(indexDB, sql, bindings: bindings)
        return spec.rowID ?? sqlite3_last_insert_rowid(indexDB)
    }

    func insertRecipientsAndLabels(rowID: Int64, spec: SyntheticEmailSpec) throws {
        for (pos, recipient) in spec.toAddresses.enumerated() {
            let addrID = try internAddress(address: recipient.address, comment: recipient.name ?? "")
            try MailFixtureSQL.run(
                indexDB,
                "INSERT INTO recipients (message, address, type, position) VALUES (?, ?, 0, ?);",
                bindings: [.int(rowID), .int(addrID), .int(Int64(pos))]
            )
        }
        for (pos, recipient) in spec.ccAddresses.enumerated() {
            let addrID = try internAddress(address: recipient.address, comment: recipient.name ?? "")
            try MailFixtureSQL.run(
                indexDB,
                "INSERT INTO recipients (message, address, type, position) VALUES (?, ?, 1, ?);",
                bindings: [.int(rowID), .int(addrID), .int(Int64(pos))]
            )
        }
        for labelID in spec.labelMailboxIDs {
            try MailFixtureSQL.run(
                indexDB,
                "INSERT INTO labels (message_id, mailbox_id) VALUES (?, ?);",
                bindings: [.int(rowID), .int(labelID)]
            )
        }
    }

    func insertAttachmentsAndWriteFiles(rowID: Int64, spec: SyntheticEmailSpec) throws {
        let partIDs = spec.attachments.indices.map { "\($0 + 2)" }
        for (index, attachment) in spec.attachments.enumerated() {
            try MailFixtureSQL.run(
                indexDB,
                "INSERT INTO attachments (message, attachment_id, name) VALUES (?, ?, ?);",
                bindings: [.int(rowID), .text(partIDs[index]), .text(attachment.name)]
            )
        }
        guard spec.writeEmlxFile, let box = mailboxPaths[spec.mailboxID] else { return }
        let baseDir = mailboxDataDirectory(accountID: box.accountID, path: box.path)
        let bucketDir = MailFixtureSQL.bucketDirectory(base: baseDir, rowID: rowID)
        let messagesDir = bucketDir.appendingPathComponent("Messages", isDirectory: true)
        try FileManager.default.createDirectory(at: messagesDir, withIntermediateDirectories: true)
        let mime = MailFixtureSQL.buildRFC822(spec: spec)
        var emlx = Data("\(mime.count)\n".utf8)
        emlx.append(mime)
        emlx.append(Data(MailFixtureSQL.emlxPlist.utf8))
        let filename = spec.partial ? "\(rowID).partial.emlx" : "\(rowID).emlx"
        try emlx.write(to: messagesDir.appendingPathComponent(filename, isDirectory: false))
        guard spec.partial else { return }
        for (index, attachment) in spec.attachments.enumerated() where attachment.cachedOnDisk {
            let attDir = bucketDir
                .appendingPathComponent("Attachments/\(rowID)/\(partIDs[index])", isDirectory: true)
            try FileManager.default.createDirectory(at: attDir, withIntermediateDirectories: true)
            try attachment.data.write(to: attDir.appendingPathComponent(attachment.name, isDirectory: false))
        }
    }

    func internSubject(_ value: String) throws -> Int64 {
        let sql = "SELECT ROWID FROM subjects WHERE subject = ?;"
        if let existing = try MailFixtureSQL.scalarInt(indexDB, sql, bindings: [.text(value)]) { return existing }
        try MailFixtureSQL.run(indexDB, "INSERT INTO subjects (subject) VALUES (?);", bindings: [.text(value)])
        return sqlite3_last_insert_rowid(indexDB)
    }

    func internSummary(_ value: String) throws -> Int64 {
        let sql = "SELECT ROWID FROM summaries WHERE summary = ?;"
        if let existing = try MailFixtureSQL.scalarInt(indexDB, sql, bindings: [.text(value)]) { return existing }
        try MailFixtureSQL.run(indexDB, "INSERT INTO summaries (summary) VALUES (?);", bindings: [.text(value)])
        return sqlite3_last_insert_rowid(indexDB)
    }

    func internAddress(address: String, comment: String) throws -> Int64 {
        let select = "SELECT ROWID FROM addresses WHERE address = ? AND comment = ?;"
        if let existing = try MailFixtureSQL.scalarInt(indexDB, select, bindings: [.text(address), .text(comment)]) {
            return existing
        }
        try MailFixtureSQL.run(
            indexDB,
            "INSERT INTO addresses (address, comment) VALUES (?, ?);",
            bindings: [.text(address), .text(comment)]
        )
        return sqlite3_last_insert_rowid(indexDB)
    }
}
