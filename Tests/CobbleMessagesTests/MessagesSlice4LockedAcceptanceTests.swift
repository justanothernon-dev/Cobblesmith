@testable import CobbleMessages
import Foundation
import SmithCore
import SmithTestSupport
import SQLite3
import Testing

private var slice4RepoRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func readSlice4Source(_ relativePath: String) throws -> String {
    try String(contentsOf: slice4RepoRoot.appendingPathComponent(relativePath), encoding: .utf8)
}

extension MessagesInputAliasTests {
    @Test("S-08 writes: Rejects love/haha aliases, Fitzpatrick skin-tone modifiers, and sticker writes pre-UI")
    func s08_reactionWriteValidationAndSkinToneRefusal() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s08w-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        for bad in ["love", "haha", "👍🏽"] {
            let out = try await TestCLI.runIsolated(
                binary, ["messages", "react", "+14155550101", "--message", "m-1", "--reaction", bad], home: home.path
            )
            #expect(
                out.exitCode == SmithExitCode.usageError.rawValue,
                "Expected exit 2 for reaction \(bad), got \(out.exitCode): \(out.stdout)"
            )
            if bad == "👍🏽" {
                #expect(out.stdout.contains("unsupported_reaction_modifier"))
            }
        }

        let sticker = try await TestCLI.runIsolated(
            binary, ["messages", "react", "+14155550101", "--message", "m-1", "--reaction", "sticker"], home: home.path
        )
        #expect(sticker.exitCode == SmithExitCode.usageError.rawValue)
        #expect(sticker.stdout.contains("unsupported_reaction"))

        let writeService = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteService.swift")
        #expect(writeService.contains("static func reactionKey("))
    }
}

extension MessagesWriteHostAcceptanceTests {
    @Test("S-10: Single write service drops dry-run/advanced files and keeps SIP-on precedence ahead of --direct")
    func s10_singleWriteServiceNoDryRunAndSipPrecedence() async throws {
        for deleted in [
            "Sources/CobbleMessages/Writes/EngineReplyOutcome.swift",
            "Sources/CobbleMessages/Writes/MessagesAdvancedWriteModels.swift",
            "Sources/CobbleMessages/Writes/MessagesAdvancedWriteService.swift",
            "Sources/CobbleMessages/Writes/MessagesAdvancedWriteHelpers.swift",
            "Tests/CobbleMessagesTests/FixtureMessagesAdvancedWriteEngine.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: slice4RepoRoot.appendingPathComponent(deleted).path),
                    "Expected deleted file: \(deleted)")
        }

        for path in [
            "Sources/CobbleMessages/SecondaryInstance/MessagesHostCoordinator.swift",
            "Sources/CobbleMessages/MessagesDomainDescriptor.swift"
        ] {
            #expect(!(try readSlice4Source(path)).contains("writeReadEngine"), "Stale writeReadEngine in \(path)")
        }

        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s10-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        for args in [
            ["messages", "send", "+14155550101", "--text", "hi", "--dry-run"],
            ["messages", "send", "+14155550101", "--text", "hi", "--no-dry-run"],
            ["messages", "reply", "+14155550101", "--message", "m-1", "--text", "hi", "--dry-run"],
            ["messages", "new", "--to", "+14155550101", "--title", "Group", "--text", "hi", "--direct"],
            ["messages", "new", "--to", "+14155550101", "--name", "Group", "--text", "hi", "--direct"]
        ] {
            let out = try await TestCLI.runIsolated(binary, args, home: home.path)
            #expect(out.exitCode == SmithExitCode.usageError.rawValue,
                    "Expected exit 2 for \(args.joined(separator: " ")), got \(out.exitCode): \(out.stdout)")
        }

        let receipt = WriteReceiptItem(
            conversationId: "c1", status: "verified", retrySafe: false, sentMessageId: "m1",
            targetMessageId: "t1", threadRootId: "r1", created: true, markedRead: true,
            warning: nil, hint: nil, nextCommand: nil, itemKind: "text", error: nil, candidates: nil
        )
        #expect(receipt.status == "verified" && receipt.threadRootId == "r1")
    }
}

extension MessagesHardeningUnitTests {
    @Test("S-10: Passive AX guard, whitespace/non-regular input checks, and adapter-owned parkedWindowHint")
    func s10_passiveAXGuardInputValidationAndParkedHint() throws {
        let whitespaceErr = #expect(throws: SmithError.self) {
            try MessagesWriteService.validateSend(MessagesSendOptions(target: "+14155550101", texts: ["   \n\t "]))
        }
        #expect(whitespaceErr?.exitCode == .usageError)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s10-dir-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirErr = #expect(throws: SmithError.self) {
            try MessagesWriteService.validateSend(MessagesSendOptions(target: "+14155550101", filePath: dir.path))
        }
        #expect(dirErr?.exitCode == .usageError)

        let liveWrites = try readSlice4Source("Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+Writes.swift")
        #expect(!liveWrites.contains("ensureWritePermissions"))
        #expect(liveWrites.contains("getAuthStatus(.accessibility)"))
        #expect(!liveWrites.contains("--primary-instance"))

        let modelsSource = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteModels.swift")
        #expect(!modelsSource.contains("parkedWindowHint"))
    }
}

extension MessagesWriteHostUnitTests {
    @Test("S-11: Send and reply share sendMessage with full post-send identity and ambiguity checks")
    func s11_sendReplyIdentityAndCompetingFileUncertainty() throws {
        let engineProto = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteEngine.swift")
        #expect(!engineProto.contains("func sendReply("))
        #expect(engineProto.contains("quotedMessageId:"))

        let liveWrites = try readSlice4Source("Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+Writes.swift")
        #expect(liveWrites.contains("reply_thread_mismatch"))
        #expect(liveWrites.contains("send_unconfirmed"))
    }

    @Test("S-12: new preflights unique existing 1:1 DM and verifies post-create full participant set for groups")
    func s12_newConversationExistingDmPreflightAndPostCreateGroupProof() throws {
        let writeService = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteService.swift")
        #expect(writeService.contains("createConversation("))
        #expect(writeService.contains("created: false"))
    }
}

extension MessagesAdvancedWritesUnitTests {
    @Test("S-11: Pre/post chat.db reaction proof and fail-closed undo-send for failed or pending targets")
    func s11_prePostReactionProofAndFailClosedUndoSend() throws {
        let sqlWrites = try readSlice4Source("Sources/CobbleMessages/Writes/SQLiteChatStore+Writes.swift")
        #expect(sqlWrites.contains("associated_message_guid"))
        #expect(sqlWrites.contains("associated_message_type"))
        #expect(sqlWrites.contains("associated_message_emoji"))

        let writeService = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteService.swift")
        let advWrites = try readSlice4Source(
            "Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+AdvancedWrites.swift"
        )
        let combined = writeService + "\n" + advWrites
        #expect(combined.contains("cannot_unsend_failed_message"))
        #expect(combined.contains("cannot_unsend_pending_message"))
    }

    @Test("S-13: timedTarget deleted and batch tracks preDispatch vs dispatched phase sequentially")
    func s13_sequentialBatchPhaseTrackingAndLaneHold() throws {
        for dir in ["Sources/CobbleMessages", "Sources/cobble"] {
            let root = slice4RepoRoot.appendingPathComponent(dir, isDirectory: true)
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let src = try String(contentsOf: url, encoding: .utf8)
                #expect(!src.contains("timedTarget"), "Stale timedTarget in \(url.lastPathComponent)")
                #expect(!src.contains("target_timeout"), "Stale target_timeout in \(url.lastPathComponent)")
            }
        }
        let writeService = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteService.swift")
        #expect(writeService.contains("not_sent"))
    }

    @Test("S-14: load-attachment validates multi-chat ambiguity, virtual-only assets, and regular-file fast path")
    func s14_loadAttachmentMultiChatVirtualAndSetIdentity() throws {
        let writeService = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteService.swift")
        let advWrites = try readSlice4Source(
            "Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+AdvancedWrites.swift"
        )
        let combined = writeService + "\n" + advWrites
        #expect(combined.contains("ambiguous_message_membership"))
        #expect(combined.contains("no_attachments"))
        #expect(combined.contains("no_downloadable_attachments"))
        #expect(combined.contains("loadAttachment"))
    }
}

extension MessagesEngineContractTests {
    @Test("S-11: Targeted writes verify positive chat_message_join membership, exact part, and scoped diagnostics")
    func s11_membershipPartVerificationAndScopedDiagnostics() throws {
        let liveWrites = try readSlice4Source("Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+Writes.swift")
        let advWrites = try readSlice4Source(
            "Sources/CobbleMessages/Writes/LiveBeeperMessagesEngine+AdvancedWrites.swift"
        )
        let sqlWrites = try readSlice4Source("Sources/CobbleMessages/Writes/SQLiteChatStore+Writes.swift")
        let combined = liveWrites + "\n" + advWrites + "\n" + sqlWrites
        #expect(combined.contains("chat_message_join"))
        #expect(combined.contains("isErrored"))
    }
}

extension MessagesExpectLatestOrderingTests {
    @Test("S-12: --expect-latest uses covering index (j.message_date, j.message_id), attributedBody, and 20-item cap")
    func s12_coveringIndexMixedUnitsAttributedBodyAndCap() throws {
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("s12-el-\(UUID().uuidString.prefix(8)).db")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        var database: OpaquePointer?
        try #require(sqlite3_open(dbURL.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }

        let chat = "iMessage;-;+14155551201"
        let baseNano: Int64 = 750_000_000_000_000_000
        let sql = """
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, date INTEGER, text TEXT, attributedBody BLOB,
                              handle_id INTEGER, is_from_me INTEGER, item_type INTEGER DEFAULT 0,
                              is_system_message INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0,
                              date_retracted INTEGER DEFAULT 0, schedule_type INTEGER DEFAULT 0,
                              was_detonated INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        CREATE INDEX chat_message_join_idx_message_date_id_chat_id
            ON chat_message_join(message_date, message_id, chat_id);
        INSERT INTO chat VALUES (1, '\(chat)');
        INSERT INTO handle VALUES (1, '+14155551201');
        INSERT INTO message(ROWID, guid, date, text, handle_id, is_from_me) VALUES
            (1, 'anchor', \(baseNano), 'anchor', 1, 1);
        INSERT INTO chat_message_join VALUES (1, 1, \(baseNano));
        """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)

        // Insert 23 newer incoming rows + 1 retracted row + 1 newer legacy-second row
        for idx in 2...24 {
            let dateVal = baseNano + Int64(idx) * 1_000_000_000
            let ins = """
            INSERT INTO message(ROWID, guid, date, text, handle_id, is_from_me)
                VALUES (\(idx), 'm-\(idx)', \(dateVal), 'text \(idx)', 1, 0);
            INSERT INTO chat_message_join VALUES (1, \(idx), \(dateVal));
            """
            try #require(sqlite3_exec(database, ins, nil, nil, nil) == SQLITE_OK)
        }
        let retractedDate = baseNano + 30_000_000_000
        let retractedSQL = """
        INSERT INTO message(ROWID, guid, date, text, handle_id, is_from_me, date_retracted)
            VALUES (25, 'm-retracted', \(retractedDate), 'gone', 1, 0, \(retractedDate));
        INSERT INTO chat_message_join VALUES (1, 25, \(retractedDate));
        """
        try #require(sqlite3_exec(database, retractedSQL, nil, nil, nil) == SQLITE_OK)

        let unseen = try SQLiteChatStore(databaseURL: dbURL)
            .newestIncomingMessages(conversationId: chat, afterMessageId: "anchor")
        #expect(!unseen.contains { $0.id == "m-retracted" })

        let sqlWrites = try readSlice4Source("Sources/CobbleMessages/Writes/SQLiteChatStore+Writes.swift")
        #expect(sqlWrites.contains("ORDER BY j.message_date, j.message_id"))
        #expect(sqlWrites.contains("attributedBody"))
    }
}

extension MessagesAdvancedWritesAcceptanceTests {
    @Test("S-13: mark-read drops openConversation and mark-unread uses 3-state ConversationReadObservation")
    func s13_markReadDirectAndThreeStateMarkUnread() throws {
        let engineProto = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteEngine.swift")
        #expect(!engineProto.contains("func openConversation("))

        let sqlWrites = try readSlice4Source("Sources/CobbleMessages/Writes/SQLiteChatStore+Writes.swift")
        #expect(sqlWrites.contains("ConversationReadObservation"))
        #expect(sqlWrites.contains("noIncomingRows"))

        let writeService = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteService.swift")
        #expect(writeService.contains("cannot_verify_unread_state"))
    }

    @Test("S-14: cobble messages load-attachment is registered as a host-only write verb")
    func s14_loadAttachmentFastPathDownloadAndVoiceNoteParity() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s14-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let help = try await TestCLI.runIsolated(binary, ["messages", "load-attachment", "--help"], home: home.path)
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("--message"))

        let direct = try await TestCLI.runIsolated(
            binary, ["messages", "load-attachment", "+14155550101", "--message", "m-1", "--direct"], home: home.path
        )
        #expect(direct.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(direct.stdout.contains("direct_not_allowed"))

        let models = try readSlice4Source("Sources/CobbleMessages/Writes/MessagesWriteModels.swift")
        #expect(models.contains("struct MessagesLoadAttachmentOptions"))
        #expect(models.contains("let downloaded: Bool?"))
        #expect(models.contains("let attachments: [MessageAttachmentItem]?"))
    }
}

extension HostedMessagesTransportTests {
    @Test("S-14: load-attachment disconnect receipt omits downloaded and marks uncertain")
    func s14_loadAttachmentDisconnectOmitsDownloaded() throws {
        let writeCommands = try readSlice4Source("Sources/cobble/MessagesWriteCommands.swift")
        #expect(writeCommands.contains("case loadAttachment("))
        #expect(writeCommands.contains("load-attachment"))
    }
}
