import CobblePhotos
import Foundation
import SmithCore
import Testing

@Suite("Photos batch Media Asset ID parser")
struct PhotosBatchIDParserTests {
    private static let first = "7A000000-0000-0000-0000-00000000000A"
    private static let second = "7B000000-0000-0000-0000-00000000000B"

    private func parse(_ text: String) throws -> PhotosBatchIDs {
        try PhotosBatchIDParser.parse(Data(text.utf8))
    }

    private func expectUsageError(_ text: String, mentioning fragment: String) {
        let error = #expect(throws: SmithError.self) { try parse(text) }
        #expect(error?.code == "usage_error")
        #expect(error?.exitCode == .usageError)
        #expect(error?.message.contains(fragment) == true, "\(error?.message ?? "no error")")
    }

    @Test("a search page keeps only photos hits and warns when another page exists")
    func searchPage() throws {
        let batch = try parse("""
        {"nextCursor":"page-2","results":[
          {"domain":"messages","id":"message-1","score":0.9},
          {"domain":"photos","id":"\(Self.second)","score":0.8},
          {"domain":"photos","id":"\(Self.first)","score":0.7}
        ]}
        """)
        #expect(batch.ids == [Self.second, Self.first])
        #expect(batch.hasMorePages)
    }

    @Test("a score page reads mediaAssetId")
    func scorePage() throws {
        let batch = try parse(#"{"results":[{"mediaAssetId":"\#(Self.first)","scores":[]}]}"#)
        #expect(batch.ids == [Self.first])
        #expect(!batch.hasMorePages)
    }

    @Test("query and classify pages read id, and a null or empty nextCursor does not warn")
    func idPage() throws {
        for cursor in ["null", #""""#] {
            let batch = try parse(
                #"{"nextCursor":\#(cursor),"results":[{"id":"\#(Self.first)"},{"id":"\#(Self.second)"}]}"#
            )
            #expect(batch.ids == [Self.first, Self.second])
            #expect(!batch.hasMorePages)
        }
    }

    @Test("JSONL lines apply the same domain and key rules")
    func jsonLines() throws {
        let batch = try parse("""
        {"domain":"calendar","id":"calendar-1"}
        {"domain":"photos","id":"\(Self.first)"}

        {"mediaAssetId":"\(Self.second)"}
        """)
        #expect(batch.ids == [Self.first, Self.second])
    }

    @Test("plain text reads one trimmed identifier per line")
    func plainText() throws {
        let batch = try parse("  \(Self.first)  \r\n\r\n\(Self.second)\r\n")
        #expect(batch.ids == [Self.first, Self.second])
    }

    @Test("the same Media Asset written two ways counts once, in first-seen order")
    func canonicalDeduplication() throws {
        let batch = try parse("""
        \(Self.second.lowercased())/L0/001
        \(Self.first)
        \(Self.second)
        \(Self.first.lowercased())
        """)
        #expect(batch.ids == [Self.second, Self.first])
    }

    @Test("error envelopes are rejected as a page or as a JSONL line")
    func errorEnvelope() {
        expectUsageError(#"{"error":{"code":"upstream_failed","message":"boom"}}"#, mentioning: "error")
        expectUsageError("""
        {"id":"\(Self.first)"}
        {"error":{"code":"upstream_failed","message":"boom"}}
        """, mentioning: "line 2")
    }

    @Test("malformed input is rejected instead of being read as identifiers")
    func malformedInput() {
        expectUsageError(#"{"results":[{"id":"#, mentioning: "line 1")
        expectUsageError(#"{"results":{"id":"x"}}"#, mentioning: "results")
        expectUsageError(#"{"results":[{"filename":"a.jpg"}]}"#, mentioning: "item 1")
        expectUsageError("/L0/001", mentioning: "line 1")
    }

    @Test("input resolving to no identifiers is rejected")
    func emptyInput() {
        for text in ["", "\n  \n", #"{"results":[]}"#, #"{"results":[{"domain":"calendar","id":"calendar-1"}]}"#] {
            expectUsageError(text, mentioning: "No Media Asset IDs")
        }
    }

    @Test("500 unique identifiers pass and 501 are rejected")
    func idCap() throws {
        let ids = (1...501).map { String(format: "72000000-0000-0000-0000-%012d", $0) }
        let repeated = Array(ids.prefix(500)) + [ids[0]]
        #expect(try parse(repeated.joined(separator: "\n")).ids.count == 500)
        expectUsageError(ids.joined(separator: "\n"), mentioning: "500")
    }

    @Test("input over 4 MiB is rejected before decoding")
    func byteCap() {
        let oversized = Data(repeating: 0xFF, count: 4 * 1024 * 1024 + 1)
        let error = #expect(throws: SmithError.self) { try PhotosBatchIDParser.parse(oversized) }
        #expect(error?.message.contains("4 MiB") == true)
    }

    @Test("a partial piped page adds a warning to the write response")
    func partialPageWarning() {
        let page = PhotosResult<String>(
            outcome: SmithOutcome(total: 1, dryRun: true), extras: PhotosOutcomeExtras(), results: ["receipt"]
        )
        let partial = PhotosBatchIDs(ids: [Self.first], hasMorePages: true).annotating(page)
        #expect(partial.outcome.warnings == [PhotosBatchIDs.partialPageWarning])
        #expect(partial.outcome.total == 1)
        #expect(partial.outcome.dryRun == true)
        #expect(partial.results == ["receipt"])
        #expect(PhotosBatchIDs(ids: [Self.first]).annotating(page).outcome.warnings == nil)
    }
}
