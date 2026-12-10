@testable import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Opt-in search reranking")
struct SearchRerankTests {
    @Test("S-06: rerank reorders by the yes probability and keeps the vector score")
    func rerankReordersAndKeepsVectorScore() async throws {
        let indexURL = try await Self.makeIndex()
        let page = try await Self.search(indexURL, limit: 2, reranker: SearchReranker { question, snippets in
            #expect(question.contains("when is the ferry"))
            return snippets.map { Self.answer(yes: $0.contains("memo-b") ? 0.91 : 0.12) }
        })

        #expect(page.results.map(\.id) == ["memo-b", "memo-a"])
        #expect(page.results.map(\.rerankScore) == [0.91, 0.12])
        #expect(abs(page.results[0].score - 0.68) < 0.001)
        #expect(abs(page.results[1].score - 0.78) < 0.001)

        let rendered = try SmithRenderer.renderList(page)
        let response = try #require(String(data: rendered.stdout, encoding: .utf8))
        #expect(response.contains("rerankScore"))
    }

    @Test("S-06: rerank judges a wider window than --limit, breaks ties by score, and bounds each snippet")
    func rerankWindowTieBreakAndSnippetBound() async throws {
        #expect([1, 10, 17, 40].map(SearchReranker.candidateLimit(for:)) == [20, 30, 50, 50])
        let indexURL = try await Self.makeIndex()
        let page = try await Self.search(indexURL, limit: 1, reranker: SearchReranker { _, snippets in
            #expect(snippets.count == 2)
            #expect(snippets.allSatisfy { $0.count <= 2_400 })
            return snippets.map { _ in Self.answer(yes: 0.5) }
        })
        #expect(page.results.map(\.id) == ["memo-a"])
    }

    @Test("S-07: a classifier error keeps vector order, omits rerankScore, warns, and exits 0")
    func classifierErrorDegrades() async throws {
        let uncached = SmithError(
            code: "model_not_cached", message: "Decision 3.0 mini is not on disk.", exitCode: .usageError
        )
        let failures: [SearchReranker.Classifier] = [
            { _, _ in throw uncached },
            { _, snippets in snippets.map { _ in ClassifyBatchResultItem(id: nil, error: uncached) } }
        ]
        let indexURL = try await Self.makeIndex()
        for failure in failures {
            let page = try await Self.search(indexURL, limit: 1, reranker: SearchReranker(classify: failure))
            try Self.expectVectorOrder(page, mentioning: "not on disk")
        }
    }

    @Test("Reranking needs Decision 3.0 probabilities, so a winner-only answer keeps vector order")
    func winnerOnlyAnswersDoNotRerank() async throws {
        let indexURL = try await Self.makeIndex()
        let winnerOnly = ClassifyBatchResultItem(
            id: nil, result: ClassifyResult(kind: .noul, engine: .apple, winner: "yes")
        )
        let page = try await Self.search(indexURL, limit: 1, reranker: SearchReranker { _, snippets in
            snippets.map { _ in winnerOnly }
        })
        try Self.expectVectorOrder(page, mentioning: "no yes probability")
    }

    @Test("S-07: a classifier past the deadline degrades the same way")
    func timeoutDegrades() async throws {
        let indexURL = try await Self.makeIndex()
        let slow = SearchReranker(timeout: .milliseconds(50)) { _, snippets in
            try await Task.sleep(for: .seconds(20))
            return snippets.map { _ in Self.answer(yes: 0.9) }
        }
        let page = try await Self.search(indexURL, limit: 1, reranker: slow)
        try Self.expectVectorOrder(page, mentioning: "did not answer within")
    }

    @Test("S-08: cobble search offers --rerank and the search skill teaches high-signal queries")
    func flagAndSkillGuidance() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let help = try await TestProcess.run(
            executable: binary, arguments: ["search", "query", "--help"], standardInput: .nullDevice
        )
        #expect(help.stdout.contains("--rerank"))
        let skill = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("skills/search/SKILL.md"),
            encoding: .utf8
        )
        for required in ["## Writing high-signal queries", "--rerank", "cobble classify --jsonl", "--before"] {
            #expect(skill.contains(required), "Missing \(required) in skills/search/SKILL.md")
        }
    }

    private static func expectVectorOrder(
        _ page: SmithPage<EmptyOutcomeExtras, SearchResultItem>, mentioning reason: String
    ) throws {
        #expect(page.results.map(\.id) == ["memo-a"])
        #expect(page.results.allSatisfy { $0.rerankScore == nil })
        #expect(page.outcome.warnings?.contains { $0.contains(reason) } == true, "\(page.outcome.warnings ?? [])")
        let rendered = try SmithRenderer.renderList(page)
        #expect(rendered.exitCode == 0)
        #expect(String(data: rendered.stdout, encoding: .utf8)?.contains("rerankScore") == false)
    }

    private static func answer(yes: Double) -> ClassifyBatchResultItem {
        ClassifyBatchResultItem(id: nil, result: ClassifyResult(
            kind: .noul, probabilities: ["no": 1 - yes, "yes": yes], bucket: "E256", modelRevision: "sample-rev1"
        ))
    }

    private static func vector(_ cosine: Float) -> [Float] {
        [cosine, (1 - cosine * cosine).squareRoot()] + [Float](repeating: 0, count: 766)
    }

    private static func makeIndex() async throws -> URL {
        let indexURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-rerank-\(UUID().uuidString.prefix(8))/semantic-index.sqlite")
        _ = try await SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain, _ in
                guard domain == .memos else { return [] }
                return ["memo-a", "memo-b"].map {
                    SemanticSourceDocument(
                        domain: .memos, sourceID: $0, updatedAt: 1_796_640_000, title: $0, text: $0
                    )
                }
            },
            embedTexts: { texts in
                EmbeddedTextBatch(
                    modelID: "sample-model-rev1",
                    vectors: texts.map { vector($0.contains("memo-a") ? 0.78 : 0.68) },
                    promptTokens: 1
                )
            }
        ).sync(requestedDomains: [.memos])
        return indexURL
    }

    private static func search(
        _ indexURL: URL, limit: Int, reranker: SearchReranker
    ) async throws -> SmithPage<EmptyOutcomeExtras, SearchResultItem> {
        try await SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in
                EmbeddedTextBatch(modelID: "sample-model-rev1", vectors: [vector(1)], promptTokens: 1)
            },
            hydrate: { candidate in
                .found(.object([
                    "title": .string(candidate.sourceID),
                    "text": .string(String(repeating: "ferry timetable ", count: 400))
                ]))
            }
        ).search(query: "when is the ferry", requestedDomains: [.memos], limit: limit, reranker: reranker)
    }
}
