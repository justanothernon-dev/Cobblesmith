import Foundation
import SmithCore
import SmithMLContract

/// Opt-in second pass for `cobble search --rerank`: asks a yes/no classifier whether each hydrated hit answers
/// the query. The classifier is injected, so no model code is linked here.
package struct SearchReranker: Sendable {
    /// Answers one yes/no question about each snippet, in snippet order.
    package typealias Classifier =
        @Sendable (_ question: String, _ snippets: [String]) async throws -> [ClassifyBatchResultItem]

    package static let defaultTimeoutSeconds = 30

    private let classify: Classifier
    private let timeout: Duration

    package init(timeout: Duration = .seconds(defaultTimeoutSeconds), classify: @escaping Classifier) {
        self.classify = classify
        self.timeout = timeout
    }

    /// How many vector hits are hydrated and judged before `--limit` is applied.
    package static func candidateLimit(for limit: Int) -> Int {
        min(max(min(limit, maxCandidates) * 3, 20), maxCandidates)
    }

    private static let maxCandidates = 50
    /// About 600 tokens, well inside the classifier's 1,536. Counted in UTF-8 bytes, so scripts that spend a
    /// token on every character fit too.
    private static let maxSnippetBytes = 2_400

    /// `results` ordered by `rerankScore`, or unchanged with the reason when any hit could not be judged.
    func rerank(
        _ results: [SearchResultItem], query: String
    ) async -> (results: [SearchResultItem], warning: String?) {
        guard !results.isEmpty else { return (results, nil) }
        do {
            let answers = try await answersBeforeDeadline(
                question: "Does this record directly answer \"\(query)\"?", snippets: results.map(Self.snippet)
            )
            guard answers.count == results.count else {
                return (results, Self.skipped("the classifier answered only part of the batch."))
            }
            var scored: [SearchResultItem] = []
            for (var result, answer) in zip(results, answers) {
                guard let yes = answer.probabilities?["yes"] else {
                    return (results, Self.skipped(answer.error?.message ?? "the classifier gave no yes probability."))
                }
                result.rerankScore = yes
                scored.append(result)
            }
            // Equal on both keeps vector order, because `sorted` is stable.
            return (scored.sorted { ($0.rerankScore ?? 0, $0.score) > ($1.rerankScore ?? 0, $1.score) }, nil)
        } catch is DeadlineExceeded {
            return (results, Self.skipped("the classifier did not answer within \(timeout)."))
        } catch let error as SmithError {
            return (results, Self.skipped([error.message, error.remediation].compactMap { $0 }.joined(separator: " ")))
        } catch {
            return (results, Self.skipped("the classifier failed."))
        }
    }

    private struct DeadlineExceeded: Error {}

    private func answersBeforeDeadline(question: String, snippets: [String]) async throws -> [ClassifyBatchResultItem] {
        try await withThrowingTaskGroup(of: [ClassifyBatchResultItem].self) { group in
            group.addTask { try await classify(question, snippets) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw DeadlineExceeded()
            }
            defer { group.cancelAll() }
            return try await group.next() ?? []
        }
    }

    private static func skipped(_ reason: String) -> String {
        "Reranking was skipped, so results are in vector order: \(reason)"
    }

    /// The hydrated item as `key: value` lines, which spends the budget on content rather than JSON punctuation.
    private static func snippet(_ result: SearchResultItem) -> String {
        var text = "domain: \(result.domain)"
        var bytes = text.utf8.count
        for character in lines(result.item, key: "item").map({ "\n" + $0 }).joined() {
            bytes += character.utf8.count
            guard bytes <= maxSnippetBytes else { break }
            text.append(character)
        }
        return text
    }

    private static func lines(_ value: JSONValue, key: String) -> [String] {
        // Identifiers say nothing about whether a record answers a question.
        if key == "id" || key.hasSuffix("Id") || key.hasSuffix("ID") || key == "guid" { return [] }
        return switch value {
        case let .string(string): ["\(key): \(string)"]
        case let .int(number): ["\(key): \(number)"]
        case let .double(number): ["\(key): \(number)"]
        case let .bool(flag): ["\(key): \(flag)"]
        case let .array(items): items.flatMap { lines($0, key: key) }
        // Shortest fields first, so a long body cannot push a title, sender, or date past the cut.
        case let .object(fields): fields.sorted { $0.key < $1.key }.map { lines($0.value, key: $0.key) }
            .sorted { $0.joined().utf8.count < $1.joined().utf8.count }.flatMap { $0 }
        case .null: []
        }
    }
}
