import CReminderKit
import Foundation
import SmithCore
@testable import CobbleReminders
import Testing

struct RemindersRuntimeBridgeUnitTests {
    private let uuid = "1A827CE7-6B73-4764-810E-A36DCEB4114D"

    @Test func identifierLimitsAndExactURI() throws {
        let uri = "X-APPLE-REMINDERKIT://remcdlist/" + uuid.lowercased()
        let pool = [SmithCandidate(id: uri, title: "Errands", source: "Local")]
        #expect(try RemindersIdentifier.resolveTarget(uri, candidates: pool) == uuid)
        #expect(try RemindersIdentifier.resolveTarget("1a827ce76b73", candidates: pool) == uuid)
        for invalid in ["https://REMCDList/", "x-apple-reminderkit://Other/", "prefix:", uri + "/"] {
            #expect(RemindersIdentifier.normalizeUUID(invalid + uuid) == nil)
        }
        let misses: [(String, SmithExitCode)] = [
            ("deadc0de", .notFound), (String(repeating: "a", count: 33), .notFound),
            ("1234567", .usageError), ("1234567z", .usageError), ("1234567ﬀ", .usageError)
        ]
        for (query, exit) in misses {
            do {
                _ = try RemindersIdentifier.resolveTarget(query, candidates: pool)
                Issue.record("Unexpected match")
            } catch let error as SmithError {
                #expect(error.exitCode == exit)
            }
        }
    }

    #if DEBUG
    @Test func classMethodSignatureAndUnknownClass() throws {
        try RemindersRuntimeBridge.verifySelector(
            "stringWithString:", onClass: "NSString", isClassMethod: true,
            expectedReturnPrefix: "@", expectedArgumentCount: 3
        )
        do {
            try RemindersRuntimeBridge.verifySelector("description", onClass: "CobbleAbsentFixture")
            Issue.record("Expected unavailable class")
        } catch let error as SmithError {
            #expect(error.code == "capability_unavailable")
        }
    }
    #endif

    @Test func errorsAreTranslatedOnlyWithinTheBridgeDomain() {
        let capabilityErrors: [CRKError.Code] = [
            .frameworkLoadFailed, .classUnavailable, .selectorUnavailable, .signatureMismatch
        ]
        for code in capabilityErrors {
            let error = NSError(domain: CRKErrorDomain, code: code.rawValue)
            let translated = RemindersRuntimeBridge.translateError(error)
            #expect(translated.code == "capability_unavailable" && translated.exitCode.rawValue == 5)
        }
        let errors: [(CRKError.Code, SmithExitCode)] = [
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

    #if DEBUG
    @Test func exceptionPreservesNameAndReason() {
        do {
            try RemindersRuntimeBridge.simulateException(name: "FixtureException", reason: "Fixture reason")
            Issue.record("Expected exception")
        } catch let error as SmithError {
            #expect(error.message.contains("FixtureException") && error.message.contains("Fixture reason"))
        } catch {
            Issue.record("Unexpected error type")
        }
    }
    #endif
}

extension RemindersRuntimeBridgeUnitTests {
    #if DEBUG
    @Test func nativeAlarmMutationDispatchesDoubleArgumentsAndReturnsAndPreservesOtherAlarms() throws {
        let absolute = ReminderAlarmRecord(kind: "absolute", absoluteDate: "2026-12-01T15:00:00Z")
        let relative = ReminderAlarmRecord(kind: "relative", relativeOffsetSeconds: -900)
        let place = ReminderAlarmRecord(
            kind: "location", locationTitle: "Depot", latitude: 40.751, longitude: -73.982, radiusMeters: 125.5,
            proximity: "leaving"
        )
        let input = [absolute, relative, place].compactMap(\.crk)
        let target = FakeRemindersStore.studio
        var clear = ReminderMutationSpec(listId: target)
        clear.clearLocation = true
        let remaining = try CRKReminderBridge.testMutatedAlarms(input, mutation: clear.crk)
            .compactMap(CRKReminder.alarm)
        #expect(remaining == [absolute, relative])

        var edit = ReminderMutationSpec(listId: target)
        let replacement = ReminderAlarmRecord(kind: "absolute", absoluteDate: "2026-12-02T15:00:00Z")
        edit.replaceDateAlarms = [relative, replacement]
        let updated = try CRKReminderBridge.testMutatedAlarms(input, mutation: edit.crk)
            .compactMap(CRKReminder.alarm)
        #expect(updated == [place, relative, replacement])
    }

    @Test func cleanNativeSaveRejectionPreservesCauseWithoutAnAcknowledgement() async throws {
        let native = try #require(#expect(throws: (any Error).self) {
            try CRKReminderBridge.testSaveRequest(RejectingReminderSave())
        }) as NSError
        let cause = try #require(native.userInfo[NSUnderlyingErrorKey] as? NSError)
        #expect(cause.domain == "FixtureReminderKit" && cause.code == 42)
        #expect(native.userInfo["CRKMutationID"] == nil && native.userInfo["CRKSaveAcknowledged"] == nil)
        let store = FakeRemindersStore()
        store.mutationError = RemindersRuntimeBridge.translateError(native)
        let error = await #expect(throws: SmithError.self) {
            _ = try await writeService(store).move(.init(targetId: FakeRemindersStore.task, toList: "Errands"))
        }
        #expect(error?.code == "save_failed" && error?.exitCode.rawValue == 5)
        #expect(error?.message.contains("FixtureReminderKit (42)") == true)
        #expect(store.mutations.count == 1)
    }
    #endif
}

#if DEBUG
private final class RejectingReminderSave: NSObject {
    @objc func saveSynchronouslyWithError(_ error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        error?.pointee = NSError(
            domain: "FixtureReminderKit", code: 42, userInfo: [NSLocalizedDescriptionKey: "The move was rejected."]
        )
        return false
    }
}
#endif
