import Foundation
import SmithCore
import CobbleMessages
import SmithTestSupport
import SQLite3
import Testing

@Suite("Messages Package, Core Contracts, SQLite, and CLI Acceptance")
struct MessagesReadsContractAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Package pins beeper/platform-imessage exactly in CobbleMessages while CLI avoids Beeper imports")
    func packageManifestLinksBeeperOnlyInCobbleMessages() throws {
        let manifest = try String(
            contentsOf: repoRoot.appendingPathComponent("Package.swift"),
            encoding: .utf8
        )
        // The ADR records version-specific first-open behaviour, so the pin stays exact and matches the resolution.
        let beeper = PackagePins.exactRequirement(for: "https://github.com/beeper/platform-imessage", in: manifest)
        #expect(beeper != nil)
        #expect(beeper == (try PackagePins.resolvedVersion(identity: "platform-imessage", repoRoot: repoRoot)))
        #expect(manifest.contains("\"CobbleMessages\""))
        #expect(manifest.contains("\"CobbleMessagesTests\""))
        #expect(manifest.contains("name: \"IMessage\""))
        #expect(manifest.contains("name: \"PlatformSDK\""))

        let cliDir = repoRoot.appendingPathComponent("Sources/cobble", isDirectory: true)
        let cliFiles = try FileManager.default.contentsOfDirectory(
            at: cliDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        for file in cliFiles {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("import IMessage"))
            #expect(!text.contains("import PlatformSDK"))
        }
    }

    @Test("Additive SmithCore meta fields, empty-array turns preservation, and error newMessages encode cleanly")
    func additiveSmithCoreMetaAndErrorPayloadsEncodeCleanly() throws {
        let item = ConversationReadItem(
            id: "iMessage;-;+14155550101",
            type: "single",
            windowEmpty: true,
            participants: [MessageParticipant(handle: "+14155550101", name: "Alex Rivera")],
            turns: []
        )
        let meta = SmithMeta(
            command: "messages unread",
            contactsAccess: "granted",
            partial: true,
            warnings: ["One conversation could not be decoded."],
            nextCursor: "opaque-token",
            automatedHidden: 2,
            query: "invoice",
            dryRun: true
        )
        let encoded = try SmithJSON.encode(
            SmithResponseEnvelope(meta: meta, results: [item]),
            preservingEmptyArraysFor: ["turns"]
        )
        let root = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let metaObj = root?["meta"] as? [String: Any]
        let first = (root?["results"] as? [[String: Any]])?.first

        #expect(metaObj?["partial"] as? Bool == true)
        #expect(metaObj?["nextCursor"] as? String == "opaque-token")
        #expect(metaObj?["automatedHidden"] as? Int == 2)
        #expect(metaObj?["query"] as? String == "invoice")
        #expect(metaObj?["dryRun"] as? Bool == true)
        #expect((first?["turns"] as? [Any])?.isEmpty == true)
        #expect(first?["windowEmpty"] as? Bool == true)

        let preview = SmithErrorMessagePreview(
            id: "msg-99",
            timestamp: "2026-11-29T11:59:00Z",
            sender: "+14155550101",
            text: "Wait, hold on"
        )
        let guardError = SmithError(
            code: "new_messages_arrived",
            message: "Newer incoming messages arrived before dispatch.",
            exitCode: .permissionOrGuardBlocked,
            retrySafe: true,
            newMessages: [preview]
        )
        let errData = try SmithJSON.encode(SmithErrorEnvelope(error: guardError))
        let errObj = (try JSONSerialization.jsonObject(with: errData) as? [String: Any])?["error"] as? [String: Any]
        let unseen = errObj?["newMessages"] as? [[String: Any]]
        #expect(unseen?.count == 1)
        #expect(unseen?.first?["id"] as? String == "msg-99")
        #expect(unseen?.first?["at"] as? String == "2026-11-29T11:59:00Z")
    }

    @Test("SmithConfig parses nested messages defaults, duration strings, never timeout, and CLI overrides")
    func smithConfigMessagesDefaultsAndOverridesWork() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-msg-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let registry = DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        let cfgURL = tempDir.appendingPathComponent("config.json")
        let cfgJSON = """
        {"messages":{"autoMarkRead":false,"defaultDryRun":true,"writeHostIdleTimeout":"30m"}}
        """
        try Data(cfgJSON.utf8).write(to: cfgURL)
        let loaded = try SmithConfigLoader.load(from: cfgURL, registry: registry)
        #expect(loaded.messages.autoMarkRead == false)
        #expect(loaded.messages.defaultDryRun == true)
        #expect(loaded.resolvedWriteHostIdleSeconds == 1800)

        let neverURL = tempDir.appendingPathComponent("never.json")
        try Data(#"{"messages":{"writeHostIdleTimeout":"never"}}"#.utf8).write(to: neverURL)
        #expect(try SmithConfigLoader.load(from: neverURL, registry: registry).resolvedWriteHostIdleSeconds == nil)

        let overridden = loaded.applyingOverrides(autoMarkRead: true, defaultDryRun: false)
        #expect(overridden.messages.autoMarkRead == true)
        #expect(overridden.messages.defaultDryRun == false)

        let badDurationURL = tempDir.appendingPathComponent("bad.json")
        try Data(#"{"messages":{"writeHostIdleTimeout":"forever-ish"}}"#.utf8).write(to: badDurationURL)
        #expect(throws: SmithError.self) {
            _ = try SmithConfigLoader.load(from: badDurationURL, registry: registry)
        }
    }

    @Test("Synthetic read-only SQLiteChatStore enforces query_only and resolves PNG tilde paths vs iCloud loading")
    func sqliteChatStoreReadOnlyAndPNGFallback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-sqlite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
        let attachDir = fakeHome.appendingPathComponent("Library/Messages/Attachments/00", isDirectory: true)
        try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
        let localPNG = attachDir.appendingPathComponent("sample.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: localPNG)

        let dbURL = tempDir.appendingPathComponent("synthetic-chat.db")
        try Self.createSyntheticAttachmentDB(at: dbURL)

        let store = SQLiteChatStore(databaseURL: dbURL)
        #expect(try store.isQueryOnlyEnabled() == true)
        #expect(throws: SmithError.self) {
            try store.attemptWriteProbeForTesting()
        }

        let downloaded = try store.resolveAttachmentLocalPath(
            attachmentGuid: "att-local-png",
            homeDirectoryURL: fakeHome
        )
        #expect(downloaded.path == localPNG.path)
        #expect(downloaded.loading == false)

        let missing = try store.resolveAttachmentLocalPath(
            attachmentGuid: "att-icloud-png",
            homeDirectoryURL: fakeHome
        )
        #expect(missing.path == nil)
        #expect(missing.loading == true)
    }

    @Test("cobble messages CLI exposes unread, recent, owe with --direct and omits legacy aliases/flags")
    func cliExposesWaveAMessagesVerbsWithoutLegacyAliases() async throws {
        let binaryURL = try await Self.locateCobbleExecutable(repoRoot: repoRoot)
        let help = try await TestProcess.run(executable: binaryURL, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("unread"))
        #expect(help.stdout.contains("recent"))
        #expect(help.stdout.contains("owe"))
        #expect(help.stdout.contains("--direct"))
        #expect(!help.stdout.contains("today"))
        #expect(!help.stdout.contains("last"))
        #expect(!help.stdout.contains("--count-at-least"))
        #expect(!help.stdout.contains("--json"))
        #expect(!help.stdout.contains("--human"))

        let legacyToday = try await TestProcess.run(executable: binaryURL, arguments: ["messages", "today"])
        #expect(legacyToday.exitCode == SmithExitCode.usageError.rawValue)
    }

    private static func createSyntheticAttachmentDB(at url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            throw SmithError(code: "sqlite_setup", message: "Could not create synthetic test DB.")
        }
        defer { sqlite3_close(handle) }
        let sql = """
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, guid TEXT, filename TEXT, mime_type TEXT);
        INSERT INTO attachment (ROWID, guid, filename, mime_type) VALUES
          (1, 'att-local-png', '~/Library/Messages/Attachments/00/sample.png', 'image/png'),
          (2, 'att-icloud-png', '~/Library/Messages/Attachments/00/missing.png', 'image/png');
        """
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw SmithError(code: "sqlite_setup", message: "Could not populate synthetic test DB.")
        }
    }

    private static func locateCobbleExecutable(repoRoot: URL) async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble"),
            repoRoot.appendingPathComponent(".build/debug/cobble")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"], workingDirectory: repoRoot
        )
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble executable not found.")
    }
}
