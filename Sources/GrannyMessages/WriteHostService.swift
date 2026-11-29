import Foundation
import GrannyCore

public struct MessagesWriteService: Sendable {
    private let writeEngine: any MessagesWriteEngine
    private let readEngine: any MessagesReadEngine
    private let contactResolver: ContactResolver
    private let runtime: any WriteHostRuntime
    private let config: GrannyConfig

    public init(
        writeEngine: any MessagesWriteEngine,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        runtime: any WriteHostRuntime,
        config: GrannyConfig = .default
    ) {
        self.writeEngine = writeEngine
        self.readEngine = readEngine
        self.contactResolver = contactResolver
        self.runtime = runtime
        self.config = config
    }

    private struct Item {
        let text: String?
        let file: String?
        var kind: String { file == nil ? "text" : "file" }
    }

    public static func validateSend(_ options: MessagesSendOptions) throws {
        _ = try items(for: options)
    }

    private static func items(for options: MessagesSendOptions) throws -> [Item] {
        var items: [Item] = []
        if let path = options.filePath {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue else {
                throw GrannyError(code: "file_not_found", message: "Attachment file not found.", exitCode: .notFound)
            }
            items.append(Item(text: nil, file: path))
        }
        items += options.texts.map { Item(text: $0, file: nil) }
        guard !items.isEmpty, options.texts.allSatisfy({ !$0.isEmpty }) else {
            throw GrannyError(code: "usage_error", message: "Provide --file or nonempty --text.", exitCode: .usageError)
        }
        return items
    }

    public func send(_ options: MessagesSendOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        let items = try Self.items(for: options)
        let target = try await conversation(for: options.target)
        let dryRun = options.dryRun ?? config.messages.defaultDryRun
        let meta = GrannyMeta(command: "messages send", dryRun: dryRun)
        if dryRun {
            return .init(meta: meta, results: items.map {
                .init(conversationId: target, status: "dry_run", hint: "Would send one \($0.kind).", itemKind: $0.kind)
            })
        }
        try requireUnlocked()
        if let anchor = options.expectLatest {
            let unseen = try await writeEngine.newestIncomingMessages(conversationId: target, afterMessageId: anchor)
            guard unseen.isEmpty else {
                throw GrannyError(code: "new_messages_arrived", message: "New incoming Messages arrived.",
                                 exitCode: .permissionOrGuardBlocked, retrySafe: true,
                                 hint: "Read the new Messages before sending.", newMessages: unseen)
            }
        }
        var receipts: [WriteReceiptItem] = []
        for (index, item) in items.enumerated() {
            if runtime.isScreenLocked() {
                if receipts.isEmpty { throw screenLocked }
                receipts += items.dropFirst(index).map {
                    .init(conversationId: target, status: "not_sent", retrySafe: true, warning: "screen_locked",
                          hint: screenLocked.hint, itemKind: $0.kind)
                }
                return .init(meta: meta, results: receipts, exitCode: .permissionOrGuardBlocked)
            }
            let receipt = try await dispatch(item, to: target, markRead: options.markRead)
            receipts.append(receipt)
            if receipt.status == "uncertain" {
                receipts += items.dropFirst(index + 1).map {
                    .init(conversationId: target, status: "not_sent", itemKind: $0.kind)
                }
                return .init(meta: meta, results: receipts, exitCode: .runtimeOrUncertainFailure)
            }
        }
        return .init(meta: meta, results: receipts)
    }

    private func dispatch(_ item: Item, to target: String, markRead: Bool?) async throws -> WriteReceiptItem {
        let result = try await writeEngine.sendMessage(conversationId: target, text: item.text,
                                                       filePath: item.file, quotedMessageId: nil)
        switch result {
        case let .verified(messageId, _):
            let cleanup = await cleanup(target, markRead: markRead)
            return .init(conversationId: target, status: "verified", sentMessageId: messageId,
                         markedRead: cleanup.marked, warning: cleanup.warning, itemKind: item.kind)
        case let .uncertain(messageId, warning, detail):
            return .init(conversationId: target, status: "uncertain", retrySafe: false, sentMessageId: messageId,
                         warning: warning, hint: detail, nextCommand: "granny messages thread \(target)",
                         itemKind: item.kind)
        }
    }

    private func cleanup(_ target: String, markRead: Bool?) async -> (marked: Bool, warning: String?) {
        guard markRead ?? config.messages.autoMarkRead else { return (false, nil) }
        do {
            guard try await writeEngine.isConversationUnread(conversationId: target) else { return (false, nil) }
            try requireUnlocked()
            try await writeEngine.sendReadReceipt(conversationId: target)
            return (true, nil)
        } catch {
            return (false, "Read receipt cleanup failed: \(error.localizedDescription)")
        }
    }

    private func requireUnlocked() throws {
        if runtime.isScreenLocked() { throw screenLocked }
    }

    private var screenLocked: GrannyError {
        GrannyError(code: "screen_locked", message: "Messages requires an unlocked screen.",
                    exitCode: .permissionOrGuardBlocked, retrySafe: true, hint: "Unlock the screen and retry.")
    }
}

extension MessagesWriteService {
    public static func validateCreation(_ options: MessagesNewOptions) throws {
        guard options.title == nil, options.name == nil else {
            throw GrannyError(code: "unsupported_sip_on", message: "Setting a Conversation title is unsupported.",
                             exitCode: .usageError, hint: "Omit --title and --name.")
        }
        guard !options.recipients.isEmpty, !options.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GrannyError(code: "usage_error", message: "Provide recipients and text.", exitCode: .usageError)
        }
    }

    public func createConversation(_ options: MessagesNewOptions) async throws
        -> MessagesWriteOutput<WriteReceiptItem> {
        try Self.validateCreation(options)
        var handles: [String] = []
        for recipient in options.recipients {
            let candidates = try resolvedHandles(recipient)
            guard candidates.count == 1, let handle = candidates.first else {
                throw ambiguous(candidates.map { GrannyCandidate(id: $0, displayName: $0, handles: [$0]) })
            }
            if !handles.contains(handle) { handles.append(handle) }
        }
        let dryRun = options.dryRun ?? config.messages.defaultDryRun
        let meta = GrannyMeta(command: "messages new", dryRun: dryRun)
        if dryRun {
            let hint = "Would send to \(handles.joined(separator: ", "))."
            return .init(meta: meta, results: [.init(status: "dry_run", hint: hint)])
        }
        try requireUnlocked()
        let before = try await writeEngine.matchingConversations(normalizedHandles: Set(handles))
        try requireUnlocked()
        let outcome: EngineCreateThreadOutcome
        do {
            outcome = try await writeEngine.createThread(handles: handles, text: options.text)
        } catch let error as GrannyError where error.code == "create_thread_unconfirmed" {
            return unconfirmed(meta, hint: error.message)
        }
        let match: ParticipantConversationSnapshot?
        switch outcome {
        case let .conversation(conversationId, sentMessageId):
            match = .init(conversationId: conversationId, latestMessageId: sentMessageId)
        case .acceptedWithoutId:
            match = try? await settle(handles: Set(handles), before: before)
        }
        guard let match else {
            return unconfirmed(meta, hint: "Check recent Conversations before retrying.")
        }
        let cleanup = await cleanup(match.conversationId, markRead: options.markRead)
        let receipt = WriteReceiptItem(conversationId: match.conversationId, status: "verified",
                                       sentMessageId: match.latestMessageId,
                                       created: !before.contains { $0.conversationId == match.conversationId },
                                       markedRead: cleanup.marked, warning: cleanup.warning)
        return .init(meta: meta, results: [receipt])
    }

    private func unconfirmed(_ meta: GrannyMeta, hint: String) -> MessagesWriteOutput<WriteReceiptItem> {
        let receipt = WriteReceiptItem(status: "uncertain", retrySafe: false, warning: "create_thread_unconfirmed",
                                       hint: hint, nextCommand: "granny messages recent")
        return .init(meta: meta, results: [receipt], exitCode: .runtimeOrUncertainFailure)
    }

    private func settle(handles: Set<String>, before: [ParticipantConversationSnapshot]) async throws
        -> ParticipantConversationSnapshot? {
        for attempt in 0..<8 {
            if attempt > 0 { try await runtime.sleep(milliseconds: 250) }
            let after = try await writeEngine.matchingConversations(normalizedHandles: handles)
            let changed = after.filter { !before.contains($0) }
            if changed.count == 1 { return changed.first }
            if changed.count > 1 { return nil }
        }
        return nil
    }

    private func conversation(for target: String) async throws -> String {
        if target.contains(";"), let indexed = readEngine as? any WriteConversationLookup {
            guard let chat = try await indexed.lookupConversation(target) else { throw notFound() }
            return chat.id
        }
        let conversations = try await readEngine.listConversations()
        if conversations.contains(where: { $0.id == target }) { return target }
        guard !target.contains(";") else { throw notFound() }
        let handles = Set(try resolvedHandles(target))
        let matches = conversations.filter { chat in
            let peers = chat.participants.filter { !$0.isSelf }
            guard chat.type == "single", peers.count == 1, let peer = peers.first else { return false }
            return handles.contains(SQLiteChatStore.normalizedHandle(peer.handle))
        }
        guard let match = matches.first else { throw notFound() }
        guard matches.count == 1 else {
            throw ambiguous(matches.map { GrannyCandidate(id: $0.id, displayName: $0.title ?? $0.id) })
        }
        return match.id
    }

    private func resolvedHandles(_ raw: String) throws -> [String] {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw notFound() }
        let phone = value.contains(where: \.isNumber) && value.allSatisfy { $0.isNumber || "+() .-".contains($0) }
        if phone || (value.contains("@") && !value.contains(where: \.isWhitespace)) {
            return [SQLiteChatStore.normalizedHandle(value)]
        }
        let card: ContactCard
        do {
            card = try contactResolver.resolveByName(value)
        } catch let error as GrannyError where error.exitCode == .ambiguousTarget {
            throw ambiguous(error.candidates ?? [])
        }
        let handles = Set(card.phoneHandles + card.emailHandles).sorted()
        guard !handles.isEmpty else { throw notFound() }
        return handles
    }

    private func ambiguous(_ candidates: [GrannyCandidate]) -> GrannyError {
        GrannyError(code: "ambiguous_target", message: "Multiple targets match.", exitCode: .ambiguousTarget,
                    retrySafe: true, hint: "Choose one candidate explicitly.", candidates: candidates)
    }

    private func notFound() -> GrannyError {
        GrannyError(code: "target_not_found", message: "No matching target.", exitCode: .notFound, retrySafe: true)
    }
}

/// The condition protects admission and lifecycle only. The admitted operation owns the engine across awaits.
public final class MessagesWriteHostServer: @unchecked Sendable {
    public typealias CommandHandler = @Sendable (WriteHostWireRequest) async -> WriteHostWireResponse
    private typealias Completion = @Sendable () -> Void
    private let paths: WriteHostPaths
    private let runtime: any WriteHostRuntime
    private let idleTimeoutSeconds: Int?
    private let busyWaitMilliseconds: Int
    private let onDispose: @Sendable () async -> Void
    private let handler: CommandHandler
    private let gate = NSCondition()
    private var listener: WriteHostListener?
    private var active = false
    private var stopping = false
    private var stopped = false
    private var completions: [Completion] = []
    private let finished = DispatchGroup()
    private var idleTimer: DispatchSourceTimer?
    private var generation = 0

    public init(
        paths: WriteHostPaths, runtime: any WriteHostRuntime, idleTimeoutSeconds: Int? = 7200,
        busyWaitMilliseconds: Int = 5000, onDispose: @escaping @Sendable () async -> Void,
        handler: @escaping CommandHandler
    ) {
        self.paths = paths
        self.runtime = runtime
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.busyWaitMilliseconds = busyWaitMilliseconds
        self.onDispose = onDispose
        self.handler = handler
    }

    public func whenStopped(_ completion: @escaping @Sendable () -> Void) {
        finished.notify(queue: .main, execute: completion)
    }

    public func start() throws {
        try gate.withLock {
            guard listener == nil, !stopping else { throw POSIXError(.EALREADY) }
            let opened = try WriteHostListener(paths: paths) { [weak self] request, client in
                guard let self else {
                    close(client)
                    return
                }
                receive(request, client: client)
            }
            do {
                try paths.recoverState(runtime: runtime)
            } catch {
                opened.resume()
                opened.closeListener(removingState: false)
                throw error
            }
            finished.enter()
            listener = opened
            opened.resume()
            armIdleTimer()
        }
    }

    private func armIdleTimer() {
        guard let interval = idleTimeoutSeconds else { return }
        generation += 1
        let token = generation
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now() + .seconds(max(0, interval)))
        timer.setEventHandler { [weak self] in self?.requestStop(idleGeneration: token) {} }
        idleTimer = timer
        timer.resume()
    }

    private func receive(_ request: WriteHostWireRequest, client: Int32) {
        if request.action == "stop-host" {
            requestStop {
                let result = WriteHostStopResult(stopped: true, wasRunning: true)
                let json = (try? GrannyJSON.encodeToString(result, preservingFalseFor: ["wasRunning"])) ?? "{}"
                WriteHostListener.reply(.init(exitCode: 0, stdout: json), to: client)
            }
            return
        }
        let admitted = gate.withLock {
            let deadline = Date(timeIntervalSinceNow: Double(busyWaitMilliseconds) / 1000)
            while active && !stopping {
                if !gate.wait(until: deadline) { return false }
            }
            guard listener != nil, !stopping else { return false }
            active = true
            idleTimer?.cancel()
            idleTimer = nil
            return true
        }
        guard admitted else {
            let error = GrannyError(code: "write_busy", message: "Another write or shutdown is in progress.",
                                   exitCode: .permissionOrGuardBlocked, retrySafe: true, hint: "Try again shortly.")
            WriteHostListener.reply(.init(error: error), to: client)
            return
        }
        Task {
            let response = await handler(request)
            WriteHostListener.reply(response, to: client)
            gate.withLock {
                active = false
                if stopping { dispose() } else { armIdleTimer() }
                gate.broadcast()
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { continuation in requestStop { continuation.resume() } }
    }

    private func requestStop(idleGeneration: Int? = nil, completion: @escaping Completion) {
        gate.withLock {
            if let token = idleGeneration, token != generation || active { return }
            if stopped {
                completion()
                return
            }
            completions.append(completion)
            guard !stopping else { return }
            stopping = true
            idleTimer?.cancel()
            gate.broadcast()
            if !active { dispose() }
        }
    }

    private func dispose() {
        Task {
            await onDispose()
            gate.withLock {
                let started = listener != nil
                listener?.closeListener()
                listener = nil
                completions.forEach { $0() }
                completions.removeAll()
                stopped = true
                if started { finished.leave() }
            }
        }
    }
}
