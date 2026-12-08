import Foundation
import SmithCore
import SmithIdentity

enum MessagesWriteShared {
    static func screenLockedError() -> SmithError {
        SmithError(
            code: "screen_locked",
            message: "Messages requires an unlocked screen.",
            exitCode: .permissionOrGuardBlocked,
            retrySafe: true,
            hint: "Unlock the screen and retry."
        )
    }

    static func isPreDispatchPermissionOrGuard(_ error: any Error) -> Bool {
        guard let smithError = error as? SmithError else { return false }
        return smithError.exitCode == .permissionOrGuardBlocked
    }

    static func resolveHandles(
        _ raw: String,
        contactResolver: ContactResolver
    ) throws -> [String] {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw targetNotFound() }
        if MessagesHandle.looksLikeHandle(value) {
            return [SQLiteChatStore.normalizedHandle(value)]
        }
        let card: ContactCard
        do {
            card = try contactResolver.resolveByName(value)
        } catch let error as SmithError where error.exitCode == .ambiguousTarget {
            throw ambiguous(error.candidates ?? [])
        }
        let handles = Set((card.phoneHandles + card.emailHandles).map(SQLiteChatStore.normalizedHandle)).sorted()
        guard !handles.isEmpty else { throw targetNotFound() }
        return handles
    }

    static func resolveConversationTarget(
        _ raw: String,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver
    ) async throws -> String {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw targetNotFound() }
        if let exact = try await readEngine.lookupConversation(query) { return exact.id }
        if query.contains(";") { throw targetNotFound() }
        if let titled = try await MessagesTargetMatching.resolveTitle(
            query, engine: readEngine, contactResolver: contactResolver
        ) {
            return titled.id
        }
        if let resolved = try await resolveByHandlesOrName(
            query, readEngine: readEngine, contactResolver: contactResolver
        ) {
            return resolved
        }
        let conversations = try await readEngine.listConversations()
        if conversations.contains(where: { $0.id == query }) { return query }
        throw targetNotFound()
    }

    private static func resolveByHandlesOrName(
        _ query: String,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver
    ) async throws -> String? {
        let handles: [String]
        do {
            handles = try resolveHandles(query, contactResolver: contactResolver)
        } catch let error as SmithError where error.exitCode == .notFound {
            return nil
        }
        let chats = try await readEngine.conversations(matchingHandles: Set(handles))
        let matches = filterSingleChats(chats, handles: Set(handles))
        guard let match = matches.first else { throw targetNotFound() }
        guard matches.count == 1 else {
            throw ambiguous(matches.sorted { $0.id < $1.id }.map {
                SmithCandidate(id: $0.id, displayName: $0.title ?? $0.id,
                                handles: $0.participants.map(\.handle))
            })
        }
        return match.id
    }

    private static func filterSingleChats(
        _ chats: [EngineConversationSnapshot],
        handles: Set<String>
    ) -> [EngineConversationSnapshot] {
        let keys = Set(handles.flatMap(MessagesHandle.keys))
        return chats.filter { chat in
            let peers = chat.participants.filter { !$0.isSelf }
            guard chat.type == "single", peers.count == 1, let peer = peers.first else { return false }
            return !keys.isDisjoint(with: MessagesHandle.keys(peer.handle))
        }
    }

    /// Unified post-write unread badge cleanup shared across `send`, `new`, `reply`, and `react`.
    static func clearUnreadIfNeeded(
        target: String,
        enabled: Bool?,
        autoMarkRead: Bool,
        writeEngine: any MessagesWriteEngine,
        runtime: any SecondaryMessagesRuntime
    ) async -> (marked: Bool, warning: String?) {
        guard enabled ?? autoMarkRead else { return (false, nil) }
        do {
            guard try await writeEngine.isConversationUnread(conversationId: target) else { return (false, nil) }
            if runtime.isScreenLocked() { throw screenLockedError() }
            try await writeEngine.sendReadReceipt(conversationId: target)
            if try await writeEngine.isConversationUnread(conversationId: target) {
                return (false, "Conversation remains unread after cleanup.")
            }
            return (true, nil)
        } catch {
            return (false, "Read receipt cleanup failed: \(error.localizedDescription)")
        }
    }

    static func ambiguous(_ candidates: [SmithCandidate]) -> SmithError {
        SmithError(
            code: "ambiguous_target",
            message: "Multiple targets match.",
            exitCode: .ambiguousTarget,
            retrySafe: true,
            hint: "Choose one candidate explicitly.",
            candidates: candidates
        )
    }

    static func targetNotFound() -> SmithError {
        SmithError(
            code: "target_not_found",
            message: "No matching target.",
            exitCode: .notFound,
            retrySafe: true
        )
    }
}
