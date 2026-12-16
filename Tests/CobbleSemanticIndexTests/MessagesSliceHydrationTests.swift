@testable import cobble
import CobbleSemanticIndex
import Foundation
import SmithCore
import Testing

/// Records the arguments of every host call and answers from a script keyed by `--cursor`.
private final class ScriptedMessagesHost: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    private let pages: [String: String]

    init(pages: [String: String]) { self.pages = pages }

    var recorded: [[String]] { lock.withLock { calls } }

    func send(_ arguments: [String]) async throws -> PermissionHostOneShotResult {
        lock.withLock { calls.append(arguments) }
        let cursor = arguments.firstIndex(of: "--cursor").map { arguments[$0 + 1] } ?? ""
        return PermissionHostOneShotResult(exitCode: 0, stdout: Data((pages[cursor] ?? #"{"results":[]}"#).utf8))
    }
}

@Suite("Messages slice hydration")
struct MessagesSliceHydrationTests {
    static let candidate = SemanticHydrationCandidate(
        itemKey: "messages:iMessage;+;chat123:1", domain: .messages, accountScope: "local",
        sourceID: "iMessage;+;chat123", chunkID: "1", spanStart: 1_800_000_000, spanEnd: 1_800_000_060, score: 0.9
    )

    static func page(_ deleted: Bool, next: String?) -> String {
        let cursor = next.map { #""nextCursor":"\#($0)","# } ?? ""
        let flag = deleted ? #","isDeleted":true"# : ""
        return #"{\#(cursor)"results":[{"id":"iMessage;+;chat123","turns":[{"from":{"handle":"+15550100261"},"# +
            #""messages":[{"at":"2027-01-15T08:00:00Z","id":"m1"\#(flag)}]}]}]}"#
    }

    // Proves a dated slice reads get (never thread), follows nextCursor past a page of retracted Messages, and
    // uses an exclusive end one second past the indexed span.
    @Test("A sliced hydration follows nextCursor past a page of retracted Messages")
    func followsCursorPastRetractions() async throws {
        let host = ScriptedMessagesHost(pages: [
            "": Self.page(true, next: "older"), "older": Self.page(false, next: nil)
        ])
        let outcome = try await SearchHostSources(send: host.send).hydrate(Self.candidate)
        guard case .found = outcome else {
            Issue.record("Expected a live Message on the second page, got \(outcome)")
            return
        }
        #expect(host.recorded.count == 2)
        #expect(host.recorded.allSatisfy { $0.prefix(2) == ["messages", "get"] })
        #expect(host.recorded[1].suffix(2) == ["--cursor", "older"])
        let before = host.recorded[0].firstIndex(of: "--before").map { host.recorded[0][$0 + 1] }
        #expect(before == SearchHostSources.isoString(epochSeconds: 1_800_000_061))
    }

    // Proves an all-retracted span with no further page is an empty slice, and a stalled cursor is unavailable.
    @Test("An exhausted all-retracted slice is empty and a repeating cursor is unavailable")
    func exhaustedAndStalled() async throws {
        let empty = ScriptedMessagesHost(pages: ["": Self.page(true, next: nil)])
        #expect(try await SearchHostSources(send: empty.send).hydrate(Self.candidate) == .emptySlice)
        let stalled = ScriptedMessagesHost(pages: [
            "": Self.page(true, next: "same"), "same": Self.page(true, next: "same")
        ])
        #expect(try await SearchHostSources(send: stalled.send).hydrate(Self.candidate) == .unavailable)
    }
}
