@testable import cobble
import CobbleSemanticIndex
import Foundation
import SmithCore
import Testing

@Suite("Calendar search hydration")
struct CalendarHydrationTests {
    // A Calendar search result stays compact although `calendar get` returns the full Event.
    @Test("Search keeps compact Event keys")
    func compactEvent() async throws {
        let sources = SearchHostSources { arguments in
            #expect(arguments == ["calendar", "get", "evt-1"])
            let stdout = #"{"results":[{"id":"evt-1","title":"Review","notes":"Agenda","url":"https://example.com"}]}"#
            return PermissionHostOneShotResult(exitCode: 0, stdout: Data(stdout.utf8))
        }
        let outcome = try await sources.hydrate(SemanticHydrationCandidate(
            itemKey: "calendar:evt-1", domain: .calendar, accountScope: "", sourceID: "evt-1", score: 1
        ))
        #expect(outcome == .found(.object(["id": .string("evt-1"), "title": .string("Review")])))
    }
}
