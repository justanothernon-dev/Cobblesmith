import CobbleMessages
import Foundation
import SmithCore
import SmithTestSupport
import Testing

private var slice5RepoRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func readSlice5File(_ relativePath: String) throws -> String {
    try String(contentsOf: slice5RepoRoot.appendingPathComponent(relativePath), encoding: .utf8)
}

extension MessagesDocsSkillAcceptanceTests {
    @Test("S-15: Ordinary import public surface, narrowed models, consolidated tests, docs, and public-repo hygiene")
    func s15_ordinaryImportPublicSurfaceDocsAndHygiene() throws {
        // Compile-checked ordinary `import CobbleMessages` public client surface.
        #expect(CobbleMessagesDomain.descriptor.id == "messages")
        #expect(CobbleMessagesDomain.descriptor.allowDirect == false)
        _ = CobbleMessagesConfig.self
        _ = MessagesWarmService.self
        _ = MessagesHostCoordinator.self
        _ = MessagesReadService.self
        _ = MessagesWatchService.self
        _ = MessagesWriteService.self
        _ = MessagesReadOptions()
        _ = MessagesThreadOptions(target: "iMessage;-;+14155550101")
        _ = MessagesSearchOptions(query: "hello")
        _ = WatchEventType.allCases
        _ = MessagesWatchOptions()
        _ = MessagesSendOptions(target: "iMessage;-;+14155550101", texts: ["hi"])
        _ = MessagesNewOptions(recipients: ["+14155550101"], text: "hi")
        _ = MessagesReplyOptions(target: "iMessage;-;+14155550101", messageId: "m-1", text: "hi")
        _ = MessagesReactionOptions(target: "iMessage;-;+14155550101", messageId: "m-1", reaction: "heart")
        _ = MessagesEditOptions(target: "iMessage;-;+14155550101", messageId: "m-1", text: "edited")
        _ = MessagesUndoSendOptions(target: "iMessage;-;+14155550101", messageId: "m-1")
        _ = MessagesBatchTargetOptions(targets: ["iMessage;-;+14155550101"])
        _ = MessagesNotifyAnywayOptions(target: "iMessage;-;+14155550101")
        _ = MessagesLoadAttachmentOptions(target: "iMessage;-;+14155550101", messageId: "m-1")
        _ = WriteReceiptItem(status: "verified")

        try verifySlice5RemovalsAndFixtures()
        try verifySlice5DocsAndHygiene()
    }

    private func verifySlice5RemovalsAndFixtures() throws {
        for deleted in [
            "Sources/CobbleMessages/MessagesHandle.swift",
            "Tests/CobbleMessagesTests/MessagesExpectLatestPreviewTests.swift",
            "Tests/CobbleMessagesTests/MessagesSQLiteRetryUnitTests.swift",
            "Tests/CobbleMessagesTests/MessagesBatchCancellationTests.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: slice5RepoRoot.appendingPathComponent(deleted).path),
                    "Expected deleted file: \(deleted)")
        }
        for created in [
            "Tests/CobbleMessagesTests/FixtureSQLiteChatDB.swift",
            "Tests/CobbleMessagesTests/FixtureLineCollector.swift"
        ] {
            #expect(FileManager.default.fileExists(atPath: slice5RepoRoot.appendingPathComponent(created).path),
                    "Expected shared fixture file: \(created)")
        }

        let formatting = try readSlice5File("Sources/CobbleMessages/MessagesFormatting.swift")
        #expect(formatting.contains("public enum MessagesFormatting"))
        #expect(formatting.contains("public static func threadCommand("))
        #expect(!formatting.contains("MessagesTimeParser"))
        #expect(!formatting.contains("ISO8601DateFormatter()"))

        let readModels = try readSlice5File("Sources/CobbleMessages/Reads/MessagesReadModels.swift")
        #expect(readModels.contains("public let at: String"))
        #expect(!readModels.contains("struct MessageItem: Codable"))
        #expect(!readModels.contains("struct ConversationReadItem: Codable"))

        let writeModels = try readSlice5File("Sources/CobbleMessages/Writes/MessagesWriteModels.swift")
        #expect(!writeModels.contains("struct WriteReceiptItem: Codable"))

        let readEngine = try readSlice5File("Sources/CobbleMessages/Reads/MessagesReadEngine.swift")
        #expect(!readEngine.contains("decodeError"))

        let msgCmd = try readSlice5File("Sources/cobble/MessagesCommand.swift")
        #expect(!msgCmd.contains("struct ThreadRead"))
    }

    private func verifySlice5DocsAndHygiene() throws {
        let skill = try readSlice5File("skills/texting/SKILL.md")
        for required in ["load-attachment", "--max-turn-messages", "reactionsOmitted", "links", "buttons"] {
            #expect(skill.contains(required), "Missing \(required) in skills/texting/SKILL.md")
        }
        for retired in [
            "--dry-run", "--skip-reaction-only", "--no-automated", "--include-automated",
            "--context-since", "--after-rowid", "--primary-instance"
        ] {
            #expect(!skill.contains(retired), "Retired flag \(retired) still in skills/texting/SKILL.md")
        }

        let readme = try readSlice5File("README.md")
        #expect(!readme.contains("--no-automated"))

        let standards = try readSlice5File("CODING_STANDARDS.md")
        #expect(!standards.contains("LiveSecondaryMessagesRuntime.swift"))
        #expect(standards.contains("MessagesHostCoordinator.swift"))

        let adr0005 = try readSlice5File("docs/adr/0005-the-consumer-owns-watch-state.md")
        #expect(adr0005.contains("recent --since"))

        let docsTest = try readSlice5File("Tests/CobbleMessagesTests/MessagesDocsSkillAcceptanceTests.swift")
        #expect(docsTest.contains("import CobbleMessages") && !docsTest.contains("@testable import CobbleMessages"))

        for relative in [
            "skills/texting/SKILL.md",
            "docs/adr/0002-beeper-as-sole-messages-engine.md",
            "docs/adr/0004-on-demand-permission-host-and-cli-contract.md",
            "docs/adr/0005-the-consumer-owns-watch-state.md",
            "docs/adr/0012-slim-single-json-output-contract.md"
        ] {
            let text = try readSlice5File(relative)
            #expect(!text.contains("/Users/"), "Local path leaked in \(relative)")
            #expect(!text.contains("TSS-"), "Tracker ID leaked in \(relative)")
        }
    }
}

extension MessagesSemanticScanTests {
    @Test("S-15: Parked Semantic Index seam keeps index-scan CLI route and SearchHostSources hydration caller green")
    func s15_parkedIndexScanRouteAndHydrationCaller() async throws {
        // Ordinary import check for parked Semantic Index public seam.
        _ = SQLiteChatStore()
        #expect(MessagesConversationExclusion.matches("iMessage;-;+14155550101", patterns: ["+14155550101"]))

        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s15-idx-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let help = try await TestCLI.runIsolated(binary, ["messages", "index-scan", "--help"], home: home.path)
        #expect(help.exitCode == 0)

        let direct = try await TestCLI.runIsolated(binary, ["messages", "index-scan", "--direct"], home: home.path)
        #expect(direct.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(direct.stdout.contains("direct_not_allowed"))

        let searchHostMsgs = try readSlice5File("Sources/cobble/SearchHostSources+Messages.swift")
        #expect(searchHostMsgs.contains("index-scan"))
        let searchHost = try readSlice5File("Sources/cobble/SearchHostSources.swift")
        #expect(searchHost.contains(#""messages", "thread""#))
        #expect(searchHost.contains("--since") && searchHost.contains("--before") && searchHost.contains("--all"))
    }
}
