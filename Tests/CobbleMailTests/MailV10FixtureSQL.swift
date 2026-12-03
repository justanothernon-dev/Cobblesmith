import Foundation
import SmithCore
import SmithTestSupport
import SQLite3

enum MailFixtureSQL {
    enum Binding {
        case null
        case int(Int64)
        case text(String)
    }

    static func openReadWrite(path: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw SmithError(code: "fixture_sqlite_open_failed", message: "Could not open fixture DB at \(path).")
        }
        return handle
    }

    static func exec(_ handle: OpaquePointer?, _ sql: String) throws {
        guard let handle else { return }
        var errMsg: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(errMsg) }
        guard sqlite3_exec(handle, sql, nil, nil, &errMsg) == SQLITE_OK else {
            let text = errMsg.map { String(cString: $0) } ?? "SQLite error"
            throw SmithError(code: "fixture_sqlite_exec_failed", message: text)
        }
    }

    static func run(_ handle: OpaquePointer?, _ sql: String, bindings: [Binding]) throws {
        guard let handle else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SmithError(code: "fixture_sqlite_prepare_failed", message: String(cString: sqlite3_errmsg(handle)))
        }
        bind(bindings, to: stmt)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
            throw SmithError(code: "fixture_sqlite_step_failed", message: String(cString: sqlite3_errmsg(handle)))
        }
    }

    static func scalarInt(_ handle: OpaquePointer?, _ sql: String, bindings: [Binding]) throws -> Int64? {
        guard let handle else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        bind(bindings, to: stmt)
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    private static func bind(_ bindings: [Binding], to stmt: OpaquePointer) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, binding) in bindings.enumerated() {
            let pos = Int32(index + 1)
            switch binding {
            case .null: sqlite3_bind_null(stmt, pos)
            case let .int(val): sqlite3_bind_int64(stmt, pos, val)
            case let .text(val): sqlite3_bind_text(stmt, pos, val, -1, transient)
            }
        }
    }

    static func bucketDirectory(base: URL, rowID: Int64) -> URL {
        let bucket = rowID / 1000
        guard bucket > 0 else { return base }
        let reversed = String(String(bucket).reversed()).map(String.init).joined(separator: "/")
        return base.appendingPathComponent(reversed, isDirectory: true)
    }

    static func buildRFC822(spec: SyntheticEmailSpec) -> Data {
        let fromHeader = spec.senderName.map { "\($0) <\(spec.senderAddress)>" } ?? spec.senderAddress
        let toHeader = spec.toAddresses.map { recipient in
            recipient.name.map { name in "\(name) <\(recipient.address)>" } ?? recipient.address
        }.joined(separator: ", ")
        var lines = ["From: \(fromHeader)", "To: \(toHeader)", "Subject: \(spec.subject)", "MIME-Version: 1.0"]
        if let msgID = spec.internetMessageID {
            lines.append("Message-ID: \(msgID.hasPrefix("<") ? msgID : "<\(msgID)>")")
        }
        let bodySection = buildBodySection(spec: spec)
        if spec.attachments.isEmpty {
            return Data((lines.joined(separator: "\r\n") + "\r\n" + bodySection).utf8)
        }
        let boundary = "mixed-boundary-001"
        lines.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
        var body = "--\(boundary)\r\n" + bodySection
        for attachment in spec.attachments {
            body += "--\(boundary)\r\nContent-Type: \(attachment.mimeType); name=\"\(attachment.name)\"\r\n"
            body += "Content-Disposition: attachment; filename=\"\(attachment.name)\"\r\n"
            if spec.partial {
                body += "X-Apple-Content-Length: \(attachment.data.count)\r\n"
                body += "Content-Transfer-Encoding: base64\r\n\r\n\r\n"
            } else {
                body += "Content-Transfer-Encoding: base64\r\n\r\n" + attachment.data.base64EncodedString() + "\r\n"
            }
        }
        body += "--\(boundary)--\r\n"
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    private static func buildBodySection(spec: SyntheticEmailSpec) -> String {
        if let plain = spec.plainBody, let html = spec.htmlBody {
            let alt = "alt-boundary-001"
            return "Content-Type: multipart/alternative; boundary=\"\(alt)\"\r\n\r\n"
                + "--\(alt)\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(plain)\r\n"
                + "--\(alt)\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\(html)\r\n"
                + "--\(alt)--\r\n"
        }
        if let html = spec.htmlBody {
            return "Content-Type: text/html; charset=utf-8\r\n\r\n\(html)\r\n"
        }
        if let plain = spec.plainBody {
            return "Content-Type: text/plain; charset=utf-8\r\n\r\n\(plain)\r\n"
        }
        return "Content-Type: text/plain; charset=utf-8\r\n\r\n"
    }

    static let emlxPlist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>flags</key><integer>0</integer></dict></plist>
    """

    static let accountsSchemaSQL = """
    CREATE TABLE ZACCOUNT (
        Z_PK INTEGER PRIMARY KEY,
        ZIDENTIFIER VARCHAR,
        ZACCOUNTDESCRIPTION VARCHAR,
        ZPARENTACCOUNT INTEGER,
        ZUSERNAME VARCHAR
    );
    """

    static let envelopeSchemaSQL = """
    CREATE TABLE properties (ROWID INTEGER PRIMARY KEY, key TEXT, value TEXT, UNIQUE(key));
    CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, subject TEXT NOT NULL, UNIQUE(subject));
    CREATE TABLE addresses (
        ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
        address TEXT COLLATE NOCASE NOT NULL,
        comment TEXT NOT NULL,
        UNIQUE(address, comment)
    );
    CREATE TABLE summaries (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, summary TEXT NOT NULL, UNIQUE(summary));
    CREATE TABLE mailboxes (
        ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
        url TEXT NOT NULL,
        total_count INTEGER NOT NULL DEFAULT 0,
        unread_count INTEGER NOT NULL DEFAULT 0,
        deleted_count INTEGER NOT NULL DEFAULT 0,
        source INTEGER,
        UNIQUE(url)
    );
    CREATE TABLE message_global_data (
        ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
        message_id INTEGER,
        message_id_header TEXT
    );
    CREATE TABLE messages (
        ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
        message_id INTEGER NOT NULL DEFAULT 0,
        global_message_id INTEGER NOT NULL DEFAULT 0,
        sender INTEGER,
        subject_prefix TEXT,
        subject INTEGER NOT NULL,
        summary INTEGER,
        date_sent INTEGER,
        date_received INTEGER,
        display_date INTEGER,
        mailbox INTEGER NOT NULL,
        flags INTEGER NOT NULL DEFAULT 0,
        read INTEGER NOT NULL DEFAULT 0,
        flagged INTEGER NOT NULL DEFAULT 0,
        deleted INTEGER NOT NULL DEFAULT 0,
        size INTEGER NOT NULL DEFAULT 0,
        conversation_id INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE recipients (
        ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
        message INTEGER NOT NULL,
        address INTEGER NOT NULL,
        type INTEGER,
        position INTEGER
    );
    CREATE TABLE attachments (
        ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
        message INTEGER NOT NULL,
        attachment_id TEXT,
        name TEXT
    );
    CREATE TABLE labels (
        message_id INTEGER NOT NULL,
        mailbox_id INTEGER NOT NULL,
        PRIMARY KEY(message_id, mailbox_id)
    ) WITHOUT ROWID;
    """

    static let triggerSQL = """
    CREATE TRIGGER messages_after_insert AFTER INSERT ON messages
    WHEN NEW.deleted = 0
    BEGIN
        UPDATE mailboxes
        SET total_count = total_count + 1,
            unread_count = unread_count + CASE WHEN NEW.read = 0 THEN 1 ELSE 0 END
        WHERE ROWID = NEW.mailbox;
    END;
    CREATE TRIGGER labels_after_insert AFTER INSERT ON labels
    BEGIN
        UPDATE mailboxes
        SET total_count = total_count + 1,
            unread_count = unread_count + COALESCE(
                (SELECT CASE WHEN read = 0 AND deleted = 0 THEN 1 ELSE 0 END
                 FROM messages WHERE ROWID = NEW.message_id),
                0
            )
        WHERE ROWID = NEW.mailbox_id;
    END;
    """
}

final class MailHostHarness: @unchecked Sendable {
    let binaryURL: URL
    let homeURL: URL
    let commit = "mail-acceptance-v2"
    private var serverProcess: Process?

    init(homeURL: URL) async throws {
        self.homeURL = homeURL
        self.binaryURL = try await Self.locateCobbleBinary()
    }

    deinit {
        if let process = serverProcess, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }

    func startHost() async throws {
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = ["serve-host"]
        process.environment = baseEnv(scopeToken: nil)
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        serverProcess = process

        let socketURL = homeURL.appendingPathComponent(".local/state/cobble/permission-host.sock")
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: socketURL.path) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw SmithError(code: "host_start_timeout", message: "Timed out waiting for Permission Host socket.")
    }

    func stopHostSync() {
        if let process = serverProcess, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        serverProcess = nil
    }

    func stopHost() async {
        _ = try? await run(["stop-host"], scopeToken: nil)
        stopHostSync()
    }

    func run(_ arguments: [String], scopeToken: String? = nil) async throws -> TestProcessOutput {
        try await TestProcess.run(
            executable: binaryURL,
            arguments: arguments,
            environment: baseEnv(scopeToken: scopeToken),
            standardInput: .nullDevice
        )
    }

    private func baseEnv(scopeToken: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = homeURL.path
        env["COBBLE_BUILD_COMMIT"] = commit
        env.removeValue(forKey: "COBBLE_IN_PERMISSION_HOST")
        env.removeValue(forKey: "COBBLE_APP_BUNDLE")
        if let scopeToken {
            env["COBBLE_SCOPE_TOKEN"] = scopeToken
        } else {
            env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        }
        return env
    }

    static func locateCobbleBinary() async throws -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble binary not found.")
    }
}
