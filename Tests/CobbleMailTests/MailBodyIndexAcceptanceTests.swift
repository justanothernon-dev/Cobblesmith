import Darwin
import Foundation
import SmithCore
import SmithTestSupport
import SQLite3
import Testing

@Suite("CobbleMail Local Full-Body FTS5 Search Index Acceptance")
struct MailBodyIndexAcceptanceTests {
    private static let personalID = "11111111-1111-4111-8111-111111111111"
    private static let workID = "22222222-2222-4222-8222-222222222222"
    private static let workToken = "cbl_mail_idx_work_token_001"
    private static let bothToken = "cbl_mail_idx_both_token_002"
    private static let testKeyHex = "00112233445566778899aabbccddeeff"

    @Test("Index sync creates 0600 backup-excluded zero-plaintext FTS5 DB and doctor reports passively")
    func syncCreatesZeroPlaintextProtectedIndexAndDoctorReports() async throws {
        let fixture = try buildIndexFixture()
        defer { fixture.cleanup() }
        let harness = try await IndexHostHarness(homeURL: fixture.homeURL, indexKeyHex: Self.testKeyHex)
        try await harness.startHost()
        defer { harness.stopHostSync() }

        let directRefused = try await harness.run(["mail", "index", "status", "--direct"], scopeToken: Self.workToken)
        #expect(directRefused.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect((try decodeError(directRefused.stdout))["code"] as? String == "direct_not_allowed")

        let beforeDoctor = try await harness.run(["doctor"], scopeToken: nil)
        #expect(beforeDoctor.exitCode == 0)
        let beforeBodyIdx = ((try decodeResults(beforeDoctor.stdout).first)?["mail"] as? [String: Any])?["bodyIndex"]
            as? [String: Any]
        #expect(beforeBodyIdx?["present"] as? Bool == false)

        let syncRun = try await harness.run(["mail", "index", "sync"], scopeToken: Self.bothToken)
        #expect(syncRun.exitCode == 0)
        let statusItem = try #require(try decodeResults(syncRun.stdout).first)
        #expect(statusItem["present"] as? Bool == true)
        #expect((statusItem["watermarkRowId"] as? Int ?? 0) >= 903)
        #expect((statusItem["pendingCount"] as? Int ?? 0) == 1)

        let indexURL = fixture.homeURL
            .appendingPathComponent("Library/Application Support/Cobblesmith/mail/body-index.sqlite")
        try assertProtectedAndZeroPlaintext(indexURL: indexURL, canaries: [
            "quantumledger", "orbital", "telemetry", "velvetlantern"
        ])

        let afterDoctor = try await harness.run(["doctor"], scopeToken: nil)
        #expect(afterDoctor.exitCode == 0)
        let afterBodyIdx = ((try decodeResults(afterDoctor.stdout).first)?["mail"] as? [String: Any])?["bodyIndex"]
            as? [String: Any]
        #expect(afterBodyIdx?["present"] as? Bool == true)
        #expect((afterBodyIdx?["watermarkRowId"] as? Int ?? 0) >= 903)
        #expect((afterBodyIdx?["pendingCount"] as? Int ?? 0) == 1)
    }

    @Test("Bare-keyword and quoted-phrase search use FTS5 while enforcing strict cross-account SQL isolation")
    func fullBodySearchAndCrossAccountIsolation() async throws {
        let fixture = try buildIndexFixture()
        defer { fixture.cleanup() }
        let harness = try await IndexHostHarness(homeURL: fixture.homeURL, indexKeyHex: Self.testKeyHex)
        try await harness.startHost()
        defer { harness.stopHostSync() }

        let syncRun = try await harness.run(["mail", "index", "sync"], scopeToken: Self.bothToken)
        #expect(syncRun.exitCode == 0)

        let keywordRun = try await harness.run(
            ["mail", "search", "--account", "work", "is:unread", "quantumledger"],
            scopeToken: Self.workToken
        )
        #expect(keywordRun.exitCode == 0)
        let keywordItems = try decodeResults(keywordRun.stdout)
        #expect(keywordItems.count == 1)
        #expect(keywordItems.first?["emailId"] as? String == "V10:901")
        #expect(keywordItems.first?["account"] as? String == "work")

        let phraseRun = try await harness.run(
            ["mail", "search", "--account", "work", "\"orbital telemetry\""],
            scopeToken: Self.workToken
        )
        #expect(phraseRun.exitCode == 0)
        #expect((try decodeResults(phraseRun.stdout)).map { $0["emailId"] as? String } == ["V10:901"])

        let crossAccountLeak = try await harness.run(
            ["mail", "search", "--account", "work", "velvetlantern"],
            scopeToken: Self.workToken
        )
        #expect(crossAccountLeak.exitCode == 0)
        #expect((try decodeResults(crossAccountLeak.stdout)).isEmpty)

        let personalHit = try await harness.run(
            ["mail", "search", "--account", "personal", "velvetlantern"],
            scopeToken: Self.bothToken
        )
        #expect(personalHit.exitCode == 0)
        #expect((try decodeResults(personalHit.stdout)).map { $0["emailId"] as? String } == ["V10:902"])
    }

    @Test("Incremental sync retries pending emails and Mail V10 to V11 migration auto-rebuilds cleanly")
    func incrementalPendingRetryAndStoreVersionAutoRebuild() async throws {
        let fixture = try buildIndexFixture()
        defer { fixture.cleanup() }
        let harness = try await IndexHostHarness(homeURL: fixture.homeURL, indexKeyHex: Self.testKeyHex)
        try await harness.startHost()
        defer { harness.stopHostSync() }

        #expect((try await harness.run(["mail", "index", "sync"], scopeToken: Self.bothToken)).exitCode == 0)
        try writeLateEmlx(in: fixture, rowID: 903, body: "Late arrival solarbeacon payload.")

        let secondSync = try await harness.run(["mail", "index", "sync"], scopeToken: Self.bothToken)
        #expect(secondSync.exitCode == 0)
        let secondStatus = try #require(try decodeResults(secondSync.stdout).first)
        #expect((secondStatus["pendingCount"] as? Int ?? -1) == 0)

        let lateSearch = try await harness.run(
            ["mail", "search", "--account", "work", "solarbeacon"],
            scopeToken: Self.workToken
        )
        #expect(lateSearch.exitCode == 0)
        #expect((try decodeResults(lateSearch.stdout)).map { $0["emailId"] as? String } == ["V10:903"])

        let rebuildRun = try await harness.run(["mail", "index", "rebuild"], scopeToken: Self.bothToken)
        #expect(rebuildRun.exitCode == 0)

        let (v11, v11Handle) = try upgradeFixtureToV11(from: fixture)
        defer {
            sqlite3_close(v11Handle)
            v11.cleanup()
        }
        let v11Sync = try await harness.run(["mail", "index", "sync"], scopeToken: Self.bothToken)
        #expect(v11Sync.exitCode == 0)
        let v11Status = try #require(try decodeResults(v11Sync.stdout).first)
        #expect(v11Status["storeVersion"] as? String == "V11")

        let v11Search = try await harness.run(
            ["mail", "search", "--account", "work", "auroraforge"],
            scopeToken: Self.workToken
        )
        #expect(v11Search.exitCode == 0)
        #expect((try decodeResults(v11Search.stdout)).map { $0["emailId"] as? String } == ["V11:1001"])
    }
}

private extension MailBodyIndexAcceptanceTests {
    func buildIndexFixture() throws -> MailV10FixtureBuilder {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-idx")
        try fixture.addAccount(id: Self.personalID, name: "Personal", username: "alex.home@example.com",
                               emailAddress: "alex.home@example.com")
        try fixture.addAccount(id: Self.workID, name: "Work", username: "alex.work@example.org",
                               emailAddress: "alex.work@example.org")
        let pInbox = try fixture.addMailbox(accountID: Self.personalID, path: "INBOX")
        let wInbox = try fixture.addMailbox(accountID: Self.workID, path: "INBOX")
        let base = Date(timeIntervalSince1970: 1_782_000_000)

        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 901, subject: "Systems Brief", senderAddress: "ops@vendor.example",
            toAddresses: [("alex.work@example.org", "Alex Work")], dateReceived: base, mailboxID: wInbox,
            read: false, conversationID: 910, internetMessageID: "work-901@example.org",
            plainBody: "Review quantumledger metrics and orbital telemetry notes."
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 902, subject: "Weekend Note", senderAddress: "casey@example.com",
            toAddresses: [("alex.home@example.com", "Alex")], dateReceived: base.addingTimeInterval(60),
            mailboxID: pInbox, read: false, conversationID: 911, internetMessageID: "personal-902@example.com",
            plainBody: "Meet near velvetlantern cafe at seven."
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 903, subject: "Pending Download", senderAddress: "ops@vendor.example",
            toAddresses: [("alex.work@example.org", "Alex Work")], dateReceived: base.addingTimeInterval(120),
            mailboxID: wInbox, read: true, conversationID: 912, internetMessageID: "work-903@example.org",
            plainBody: "Not written yet", writeEmlxFile: false
        ))
        try fixture.writeConfig([
            "mail": [
                "accounts": [
                    "personal": ["accountId": Self.personalID, "addresses": ["alex.home@example.com"]],
                    "work": ["accountId": Self.workID, "addresses": ["alex.work@example.org"]]
                ]
            ]
        ])
        try fixture.writeScopes([
            "work-reader": (Self.workToken, ["mail": ScopeDomainRule(level: "r", accounts: ["work"])]),
            "both-reader": (Self.bothToken, ["mail": ScopeDomainRule(level: "r", accounts: ["personal", "work"])])
        ])
        return fixture
    }

    func writeLateEmlx(in fixture: MailV10FixtureBuilder, rowID: Int64, body: String) throws {
        let messagesDir = fixture.mailboxDataDirectory(accountID: Self.workID, path: "INBOX")
            .appendingPathComponent("Messages", isDirectory: true)
        try FileManager.default.createDirectory(at: messagesDir, withIntermediateDirectories: true)
        let headers = "From: ops@vendor.example\r\nSubject: Pending Download\r\nMessage-ID: <work-903@example.org>\r\n"
        let mime = Data((headers + "Content-Type: text/plain; charset=utf-8\r\n\r\n\(body)\r\n").utf8)
        var emlx = Data("\(mime.count)\n".utf8)
        emlx.append(mime)
        emlx.append(Data(MailFixtureSQL.emlxPlist.utf8))
        try emlx.write(to: messagesDir.appendingPathComponent("\(rowID).emlx", isDirectory: false))
    }

    func upgradeFixtureToV11(from base: MailV10FixtureBuilder) throws -> (MailV10FixtureBuilder, OpaquePointer) {
        let v11Dir = base.mailRootURL.appendingPathComponent("V11", isDirectory: true)
        let builder = try MailV10FixtureBuilder(prefix: "cbl-v11-src", versionName: "V11")
        let wInbox = try builder.addMailbox(accountID: Self.workID, path: "INBOX")
        try builder.addEmail(SyntheticEmailSpec(
            rowID: 1001, subject: "V11 Migrated Mail", senderAddress: "ops@vendor.example",
            toAddresses: [("alex.work@example.org", "Alex Work")],
            dateReceived: Date(timeIntervalSince1970: 1_783_000_000), mailboxID: wInbox, read: false,
            conversationID: 990, internetMessageID: "work-v11-1001@example.org",
            plainBody: "Migrated store carries auroraforge token."
        ))
        builder.closeWriter()
        try FileManager.default.copyItem(at: builder.versionURL, to: v11Dir)
        let v11Index = v11Dir.appendingPathComponent("MailData/Envelope Index")
        let handle = try MailFixtureSQL.openReadWrite(path: v11Index.path)
        try MailFixtureSQL.exec(handle, "PRAGMA journal_mode = WAL;")
        try MailFixtureSQL.exec(handle, "SELECT count(*) FROM messages;")
        return (builder, handle)
    }

    func assertProtectedAndZeroPlaintext(indexURL: URL, canaries: [String]) throws {
        #expect(FileManager.default.fileExists(atPath: indexURL.path))
        let values = try indexURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        for suffix in ["", "-wal", "-shm"] {
            let path = indexURL.path + suffix
            guard FileManager.default.fileExists(atPath: path) else { continue }
            var info = stat()
            #expect(lstat(path, &info) == 0)
            #expect((info.st_mode & 0o777) == 0o600)
            let raw = try Data(contentsOf: URL(fileURLWithPath: path))
            let lowered = Data(raw.map { byte -> UInt8 in
                (byte >= 65 && byte <= 90) ? byte + 32 : byte
            })
            for canary in canaries {
                #expect(raw.range(of: Data(canary.utf8)) == nil, "Found plaintext '\(canary)' in \(path)")
                #expect(lowered.range(of: Data(canary.lowercased().utf8)) == nil, "Found '\(canary)' in \(path)")
            }
        }
    }

    func decodeResults(_ stdout: String) throws -> [[String: Any]] {
        let obj = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try #require(obj?["results"] as? [[String: Any]])
    }

    func decodeError(_ stdout: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try #require(obj?["error"] as? [String: Any])
    }
}

private final class IndexHostHarness: @unchecked Sendable {
    let binaryURL: URL
    let homeURL: URL
    let indexKeyHex: String?
    let commit = "mail-index-acceptance-v2"
    private var serverProcess: Process?

    init(homeURL: URL, indexKeyHex: String?) async throws {
        self.homeURL = homeURL
        self.indexKeyHex = indexKeyHex
        self.binaryURL = try await MailHostHarness.locateCobbleBinary()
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
        process.environment = env(scopeToken: nil)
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

    func run(_ arguments: [String], scopeToken: String?) async throws -> TestProcessOutput {
        try await TestProcess.run(
            executable: binaryURL,
            arguments: arguments,
            environment: env(scopeToken: scopeToken),
            standardInput: .nullDevice
        )
    }

    private func env(scopeToken: String?) -> [String: String] {
        var vars = ProcessInfo.processInfo.environment
        vars["HOME"] = homeURL.path
        vars["COBBLE_BUILD_COMMIT"] = commit
        vars.removeValue(forKey: "COBBLE_IN_PERMISSION_HOST")
        vars.removeValue(forKey: "COBBLE_APP_BUNDLE")
        if let indexKeyHex { vars["COBBLE_MAIL_TEST_INDEX_KEY"] = indexKeyHex }
        if let scopeToken {
            vars["COBBLE_SCOPE_TOKEN"] = scopeToken
        } else {
            vars.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        }
        return vars
    }
}
