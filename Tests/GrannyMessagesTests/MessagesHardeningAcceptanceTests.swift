import Darwin
import Foundation
import GrannyCore
import GrannyMessages
import Testing

@Suite("Messages Writes Hardening and Human Unread Acceptance")
struct MessagesHardeningAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("unread hides automated threads including (smsft) by default, keeps markedUnread, reports automatedHidden")
    func unreadDefaultHumanFilterAndIncludeAutomated() async throws {
        let now = Self.fixedNow
        let conversations = [
            Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1),
            Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2),
            Self.unreadChat(id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3),
            Self.unreadChat(id: "RCS;-;alerts@rbm.goog", handle: "alerts@rbm.goog", rowId: 7, minutesAgo: 4),
            Self.unreadChat(id: "iMessage;-;urn:biz:example", handle: "urn:biz:example", rowId: 6, minutesAgo: 5),
            Self.unreadChat(id: "SMS;-;777888", handle: "777888", rowId: 5, minutesAgo: 6, isMarkedUnread: true)
        ]
        let service = Self.readService(conversations: conversations)

        let defaultOut = try await service.unread(MessagesReadOptions())
        #expect(defaultOut.exitCode == .success)
        #expect(defaultOut.results.map(\.id) == ["iMessage;-;+14155550101", "SMS;-;777888"])
        #expect(defaultOut.meta.automatedHidden == 4)

        let includedOut = try await service.unread(MessagesReadOptions(includeAutomated: true))
        #expect(includedOut.results.count == 6)
        #expect(includedOut.meta.automatedHidden == nil)

        let zeroHiddenOut = try await Self.readService(conversations: [conversations[0]]).unread(MessagesReadOptions())
        #expect(zeroHiddenOut.meta.automatedHidden == nil)
    }

    @Test("owe hides automated threads including (smsft), keeps markedUnread, and reports non-zero automatedHidden")
    func oweHidesAutomatedKeepsMarkedUnreadAndReportsAutomatedHidden() async throws {
        let now = Self.fixedNow
        let human = Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1)
        let smsft = Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2)
        let markedAuto = Self.unreadChat(
            id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3, isMarkedUnread: true
        )
        let service = Self.readService(
            conversations: [human, smsft, markedAuto],
            messages: [
                human.id: [Self.incomingMessage("m-1", in: human.id, handle: "+14155550101", now: now)],
                smsft.id: [Self.incomingMessage("m-2", in: smsft.id, handle: "898287(smsft)", now: now)],
                markedAuto.id: [Self.incomingMessage("m-3", in: markedAuto.id, handle: "54321", now: now)]
            ]
        )

        let oweDefault = try await service.owe(MessagesReadOptions())
        #expect(oweDefault.results.map(\.id) == [human.id, markedAuto.id])
        #expect(oweDefault.meta.automatedHidden == 1)

        let oweAll = try await service.owe(MessagesReadOptions(includeAutomated: true))
        #expect(oweAll.results.count == 3)
        #expect(oweAll.meta.automatedHidden == nil)
    }

    @Test("recent keeps automated threads by default and hides them with noAutomated")
    func recentDefaultIncludesAutomatedAndSupportsNoAutomated() async throws {
        let conversations = [
            Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1),
            Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2),
            Self.unreadChat(id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3)
        ]
        let service = Self.readService(conversations: conversations)

        let defaultOut = try await service.recent(MessagesReadOptions())
        #expect(defaultOut.results.count == 3)
        #expect(defaultOut.meta.automatedHidden == nil)

        let humanOnlyOut = try await service.recent(MessagesReadOptions(noAutomated: true))
        #expect(humanOnlyOut.results.map(\.id) == ["iMessage;-;+14155550101"])
        #expect(humanOnlyOut.meta.automatedHidden == 2)
    }

    @Test("Batch verbs time out a stalled target as failed and continue to remaining targets")
    func batchPerTargetTimeoutContinuesToNextTarget() async throws {
        let chat1 = "iMessage;-;+14155550941"
        let chat2 = "iMessage;-;+14155550942"
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(id: chat1, rowId: 1, participants: [.init(handle: "+14155550941")]),
            EngineConversationSnapshot(id: chat2, rowId: 2, participants: [.init(handle: "+14155550942")])
        ])
        let service = MessagesAdvancedWriteService(
            writeEngine: StallingBatchEngine(stalledTargets: [chat1]),
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureWriteHostRuntime(),
            batchTargetTimeout: .milliseconds(120)
        )

        let output = try await service.mute(MessagesBatchTargetOptions(targets: [chat1, chat2]))
        #expect(output.exitCode != .success)
        #expect(output.results.count == 2)
        #expect(output.results[0].conversationId == chat1)
        #expect(output.results[0].status == "failed")
        #expect(output.results[0].error?.message.lowercased().contains("timed out") == true)
        #expect(output.results[1].conversationId == chat2)
        #expect(output.results[1].status == "verified")
    }

    @Test("Write host cancels remaining batch work on client disconnect and releases the write lock")
    func writeHostCancelsBatchOnClientDisconnectAndReleasesLock() async throws {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gwh-dc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = WriteHostPaths(
            socketURL: dir.appendingPathComponent("s.sock"), stateURL: dir.appendingPathComponent("s.json")
        )
        let started = AsyncStream<Void>.makeStream()
        let releaseItem1 = AsyncStream<Void>.makeStream()
        let recorded = LockedItems()

        let server = MessagesWriteHostServer(
            paths: paths, runtime: FixtureWriteHostRuntime(), idleTimeoutSeconds: 60, busyWaitMilliseconds: 2000,
            onDispose: {},
            handler: { request in
                if request.action == "probe" { return WriteHostWireResponse(exitCode: 0, stdout: "{\"ok\":true}") }
                for item in ["item-1", "item-2", "item-3"] {
                    if Task.isCancelled { break }
                    recorded.append(item)
                    if item == "item-1" {
                        started.continuation.finish()
                        for await _ in releaseItem1.stream {}
                    }
                }
                return WriteHostWireResponse(exitCode: 0, stdout: "{\"done\":true}")
            }
        )
        try server.start()

        let rawClient = try Self.connectAndSendRawRequest(
            socketPath: paths.socketURL.path, request: WriteHostWireRequest(action: "mark-read")
        )
        for await _ in started.stream {}
        close(rawClient)
        try await Task.sleep(for: .milliseconds(80))
        releaseItem1.continuation.finish()

        let client = MessagesWriteHostClient(paths: paths)
        let probe = try await client.sendAsync(WriteHostWireRequest(action: "probe"))
        #expect(probe.exitCode == 0)
        #expect(recorded.items == ["item-1"])
        _ = try await client.stopHostAsync()
    }

    @Test("stop-host bounds active write drain instead of hanging indefinitely")
    func stopHostBoundsDrainOnWedgedWrite() async throws {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gwh-dr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = WriteHostPaths(
            socketURL: dir.appendingPathComponent("s.sock"), stateURL: dir.appendingPathComponent("s.json")
        )
        let started = AsyncStream<Void>.makeStream()
        let disposed = LockedCounter()
        let server = MessagesWriteHostServer(
            paths: paths, runtime: FixtureWriteHostRuntime(), idleTimeoutSeconds: 60,
            busyWaitMilliseconds: 100, stopDrainMilliseconds: 150,
            onDisposeThrowing: { disposed.increment() },
            handler: { _ in
                started.continuation.finish()
                try? await Task.sleep(for: .seconds(10))
                return WriteHostWireResponse(exitCode: 0, stdout: "{}")
            }
        )
        try server.start()

        let client = MessagesWriteHostClient(paths: paths)
        let wedged = Task { try? await client.sendAsync(WriteHostWireRequest(action: "mark-read")) }
        for await _ in started.stream {}

        let begin = ContinuousClock.now
        let stopResult = try await client.stopHostAsync()
        let elapsed = ContinuousClock.now - begin
        #expect(stopResult.stopped == true)
        #expect(stopResult.wasRunning == true)
        #expect(elapsed < .seconds(2))
        #expect(disposed.value == 1)
        wedged.cancel()
    }

    @Test("CLI exposes new unread, owe, recent, and stop-host flags")
    func cliExposesHardeningFlags() throws {
        let binaryURL = try Self.locateGrannyExecutable(repoRoot: repoRoot)
        let checks: [([String], [String])] = [
            (["messages", "unread", "--help"], ["--include-automated"]),
            (["messages", "owe", "--help"], ["--include-automated"]),
            (["messages", "recent", "--help"], ["--no-automated"]),
            (["messages", "stop-host", "--help"], ["--force", "--restart-messages"])
        ]
        for (args, expected) in checks {
            let output = try Self.runCLI(executable: binaryURL, arguments: args)
            #expect(output.exitCode == 0)
            for token in expected { #expect(output.stdout.contains(token), "Missing \(token) in \(args)") }
        }
    }

    @Test("Installer smoke check, texting skill, and README cover write hardening and unread defaults")
    func installerSkillAndReadmeCoverHardening() throws {
        let installer = try String(contentsOf: repoRoot.appendingPathComponent("scripts/install-macos.sh"),
                                   encoding: .utf8)
        for token in ["serve-write-host", "stop-host", "GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] {
            #expect(installer.contains(token), "Missing \(token) in scripts/install-macos.sh")
        }
        let tokens = ["--include-automated", "--no-automated", "--force", "--restart-messages"]
        for relative in ["skills/texting/SKILL.md", "README.md"] {
            let text = try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
            for token in tokens { #expect(text.contains(token), "Missing \(token) in \(relative)") }
        }
    }
}

private extension MessagesHardeningAcceptanceTests {
    static func readService(
        conversations: [EngineConversationSnapshot],
        messages: [String: [EngineMessageSnapshot]] = [:]
    ) -> MessagesReadService {
        let now = fixedNow
        return MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: messages),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
    }

    static func unreadChat(
        id: String, handle: String, rowId: Int64, minutesAgo: Double, isMarkedUnread: Bool = false
    ) -> EngineConversationSnapshot {
        EngineConversationSnapshot(
            id: id, rowId: rowId, timestamp: fixedNow.addingTimeInterval(-minutesAgo * 60),
            isUnread: true, unreadCount: 1, isMarkedUnread: isMarkedUnread,
            participants: [
                EngineParticipantSnapshot(handle: handle),
                EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
            ]
        )
    }

    static func incomingMessage(_ id: String, in chatID: String, handle: String, now: Date) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: Int64(id.count), threadId: chatID, timestamp: now.addingTimeInterval(-60),
            senderHandle: handle, isFromMe: false, text: "Invented incoming text"
        )
    }

    static func connectAndSendRawRequest(socketPath: String, request: WriteHostWireRequest) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = socketPath.utf8CString
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            throw POSIXError(.ECONNREFUSED)
        }
        let data = try JSONEncoder().encode(request)
        _ = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        _ = shutdown(descriptor, SHUT_WR)
        return descriptor
    }

    static func locateGrannyExecutable(repoRoot: URL) throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny"),
            repoRoot.appendingPathComponent(".build/debug/granny")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["swift", "build", "--product", "granny"]
        proc.currentDirectoryURL = repoRoot
        try proc.run()
        proc.waitUntilExit()
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny executable not found.")
    }

    static func runCLI(executable: URL, arguments: [String]) throws -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: outPipe.fileHandleForReading.readDataToEndOfFile(),
                                                  encoding: .utf8) ?? "")
    }
}

private final class LockedItems: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var items: [String] { lock.withLock { values } }
    func append(_ value: String) { lock.withLock { values.append(value) } }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class StallingBatchEngine: MessagesAdvancedWriteEngine, @unchecked Sendable {
    private let base = FixtureMessagesAdvancedWriteEngine()
    private let stalledTargets: Set<String>
    init(stalledTargets: Set<String>) { self.stalledTargets = stalledTargets }

    func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?) async throws
        -> EngineSendOutcome {
        try await base.sendMessage(conversationId: conversationId, text: text, filePath: filePath,
                                   quotedMessageId: quotedMessageId)
    }
    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        try await base.createThread(handles: handles, text: text)
    }
    func sendReadReceipt(conversationId: String) async throws {
        try await base.sendReadReceipt(conversationId: conversationId)
    }
    func isConversationUnread(conversationId: String) async throws -> Bool {
        try await base.isConversationUnread(conversationId: conversationId)
    }
    func newestIncomingMessages(conversationId: String, afterMessageId: String) async throws
        -> [GrannyErrorMessagePreview] {
        try await base.newestIncomingMessages(conversationId: conversationId, afterMessageId: afterMessageId)
    }
    func matchingConversations(normalizedHandles: Set<String>) async throws -> [ParticipantConversationSnapshot] {
        try await base.matchingConversations(normalizedHandles: normalizedHandles)
    }
    func dispose() async throws { try await base.dispose() }
    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        try await base.lookupMessage(conversationId: conversationId, messageId: messageId)
    }
    func sendReply(conversationId: String, text: String?, filePath: String?, threadRootId: String) async throws
        -> EngineReplyOutcome {
        try await base.sendReply(conversationId: conversationId, text: text, filePath: filePath,
                                 threadRootId: threadRootId)
    }
    func addReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        try await base.addReaction(conversationId: conversationId, messageId: messageId, reactionKey: reactionKey)
    }
    func removeReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        try await base.removeReaction(conversationId: conversationId, messageId: messageId, reactionKey: reactionKey)
    }
    func editMessage(conversationId: String, messageId: String, text: String) async throws {
        try await base.editMessage(conversationId: conversationId, messageId: messageId, text: text)
    }
    func undoSend(conversationId: String, messageId: String) async throws {
        try await base.undoSend(conversationId: conversationId, messageId: messageId)
    }
    func openConversation(conversationId: String) async throws {
        try await base.openConversation(conversationId: conversationId)
    }
    func markAsUnread(conversationId: String) async throws {
        try await base.markAsUnread(conversationId: conversationId)
    }
    func setMuted(conversationId: String, muted: Bool) async throws {
        if stalledTargets.contains(conversationId) { try await Task.sleep(for: .seconds(10)) }
        try await base.setMuted(conversationId: conversationId, muted: muted)
    }
    func notifyAnyway(conversationId: String) async throws {
        try await base.notifyAnyway(conversationId: conversationId)
    }
}
