import Foundation
import FoundationModels
import SmithCore
import Testing
@testable import SmithMLContract

@Suite("Apple-native core without a model download")
struct AppleNativeCoreTests {
    @Suite("Apple Foundation Models classification")
    struct Classification {
        private static func choices() throws -> ClassifyOptionSet {
            try ClassifyOptionSet.parse(#"{"note":"Personal note","receipt":"Payment receipt"}"#, kind: .choice)
        }

        @Test func putsDescriptionsInInstructionsAndKeysInTheSchema() async throws {
            let query = AppleFoundationClassifyEngine.query(
                options: try Self.choices(), question: "What is this?", text: "Total 4.00", imageURL: nil
            )
            #expect(query.choices == ["note", "receipt"])
            #expect(query.instructions.contains("Question: What is this?"))
            #expect(query.instructions.contains("- receipt: Payment receipt"))
            let encoded = try JSONEncoder().encode(AppleFoundationClassifyEngine.schema(choices: query.choices))
            let schema = String(bytes: encoded, encoding: .utf8) ?? ""
            #expect(schema.contains("receipt") && schema.contains("note"))
        }

        @Test func answersWithTheWinnerAndOmitsDecisionOnlyFields() async throws {
            let engine = AppleFoundationClassifyEngine { _ in "receipt" }
            let result = try await engine.classify(
                options: try Self.choices(), question: nil, text: "Total 4.00", imageURL: nil
            )
            let encoded = try JSONEncoder().encode(result)
            let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(Set(object.keys) == ["kind", "engine", "winner"])
            #expect(object["engine"] as? String == "apple")
        }

        @Test func mapsModelErrorsToThreeCodes() {
            let cases: [(any Error, String)] = [
                (LanguageModelError.contextSizeExceeded(.init(contextSize: 1, tokenCount: 2, debugDescription: "")),
                 "input_too_long"),
                (LanguageModelError.guardrailViolation(.init(debugDescription: "")), "classification_refused"),
                (LanguageModelError.refusal(.init(explanation: "", debugDescription: "")), "classification_refused"),
                (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")),
                 "apple_foundation_model_unavailable"),
                (CocoaError(.fileReadUnknown), "apple_foundation_model_unavailable")
            ]
            for (error, code) in cases {
                let mapped = AppleFoundationClassifyEngine.mapped(error) as? SmithError
                #expect(mapped?.code == code)
                #expect(mapped?.payload.remediation?.contains("--engine d3") == true)
            }
        }

        @Test func cancellationAndInputErrorsPassThrough() async throws {
            #expect(AppleFoundationClassifyEngine.mapped(CancellationError()) is CancellationError)
            let engine = AppleFoundationClassifyEngine { _ in
                Issue.record("An unreadable image never reaches the model.")
                return ""
            }
            let error = await #expect(throws: SmithError.self) {
                try await engine.classify(
                    options: try Self.choices(), question: nil, text: "",
                    imageURL: URL(fileURLWithPath: "/nonexistent/image.png")
                )
            }
            #expect(error?.code == "image_unreadable")
        }

        @Test(.enabled(if: ProcessInfo.processInfo.environment["COBBLE_LIVE_APPLE_TESTS"] == "1"))
        func liveModelPicksAnOption() async throws {
            let result = try await AppleFoundationClassifyEngine().classify(
                options: try Self.choices(), question: nil,
                text: "Coffee 4.00, tax 0.36, total 4.36. Paid by card.", imageURL: nil
            )
            #expect(result.winner == "receipt")
        }
    }
}
