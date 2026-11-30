import CReminderKit
import Foundation
import GrannyCore
import GrannyReminders
import Testing

struct RemindersRuntimeBridgeUnitTests {
    private let uuid = "1A827CE7-6B73-4764-810E-A36DCEB4114D"

    @Test func identifierLimitsAndExactURI() throws {
        let uri = "X-APPLE-REMINDERKIT://remcdlist/" + uuid.lowercased()
        let pool = [GrannyCandidate(id: uri, title: "Errands", source: "Local")]
        #expect(try RemindersIdentifier.resolveTarget(uri, candidates: pool) == uuid)
        #expect(try RemindersIdentifier.resolveTarget("1a827ce76b73", candidates: pool) == uuid)
        for invalid in ["https://REMCDList/", "x-apple-reminderkit://Other/", "prefix:", uri + "/"] {
            #expect(RemindersIdentifier.normalizeUUID(invalid + uuid) == nil)
        }
        let misses: [(String, GrannyExitCode)] = [
            ("deadc0de", .notFound), (String(repeating: "a", count: 33), .notFound),
            ("1234567", .usageError), ("1234567z", .usageError), ("1234567ﬀ", .usageError)
        ]
        for (query, exit) in misses {
            do {
                _ = try RemindersIdentifier.resolveTarget(query, candidates: pool)
                Issue.record("Unexpected match")
            } catch let error as GrannyError {
                #expect(error.exitCode == exit)
            }
        }
    }

    @Test func classMethodSignatureAndUnknownClass() throws {
        try RemindersRuntimeBridge.verifySelector(
            "stringWithString:", onClass: "NSString", isClassMethod: true,
            expectedReturnPrefix: "@", expectedArgumentCount: 3
        )
        do {
            try RemindersRuntimeBridge.verifySelector("description", onClass: "GrannyAbsentFixture")
            Issue.record("Expected unavailable class")
        } catch let error as GrannyError {
            #expect(error.code == "capability_unavailable")
        }
    }

    @Test func errorsAreTranslatedOnlyWithinTheBridgeDomain() {
        let capabilityErrors: [CRKError.Code] = [
            .frameworkLoadFailed, .classUnavailable, .selectorUnavailable, .signatureMismatch
        ]
        for code in capabilityErrors {
            let error = NSError(domain: CRKErrorDomain, code: code.rawValue)
            #expect(RemindersRuntimeBridge.translateError(error).code == "capability_unavailable")
        }
        let errors: [(CRKError.Code, GrannyExitCode)] = [
            (.objectNotFound, .notFound), (.preconditionFailed, .usageError),
            (.saveFailed, .runtimeOrUncertainFailure), (.verificationMismatch, .runtimeOrUncertainFailure),
            (.objCException, .runtimeOrUncertainFailure)
        ]
        for (code, exit) in errors {
            let error = NSError(domain: CRKErrorDomain, code: code.rawValue)
            #expect(RemindersRuntimeBridge.translateError(error).exitCode == exit)
        }
        let unrelated = NSError(domain: "Fixture", code: CRKError.Code.objectNotFound.rawValue)
        #expect(RemindersRuntimeBridge.translateError(unrelated).exitCode == .runtimeOrUncertainFailure)
    }

    @Test func exceptionPreservesNameAndReason() {
        do {
            try RemindersRuntimeBridge.simulateException(name: "FixtureException", reason: "Fixture reason")
            Issue.record("Expected exception")
        } catch let error as GrannyError {
            #expect(error.message.contains("FixtureException") && error.message.contains("Fixture reason"))
        } catch {
            Issue.record("Unexpected error type")
        }
    }
}
