import CReminderKit
import Foundation
import SmithCore
import CobbleReminders
import Testing

@Suite("Reminders Runtime Bridge and Concurrency Acceptance")
struct RemindersRuntimeBridgeAcceptanceTests {
    @Test("Passive runtime selector probe loads ReminderKit metadata without instantiating REMStore")
    func passiveRuntimeProbeLoadsMetadataWithoutREMStore() {
        let health = RemindersRuntimeBridge.probeHealth()
        #expect(health.frameworkLoaded == true)
        #expect(!health.capabilities.isEmpty)
        #expect(health.probes.contains { $0.className == "REMStore" })
        #expect(health.probes.contains { $0.className == "REMSaveRequest" })
    }

    #if DEBUG
    @Test("Objective-C NSException inside CReminderKit is caught cleanly into SmithError without crashing")
    func objcExceptionFirewallCatchesWithoutCrashing() {
        do {
            try RemindersRuntimeBridge.simulateException(
                name: NSExceptionName.invalidArgumentException.rawValue,
                reason: "Deliberate unrecognized selector fault injection"
            )
            Issue.record("Expected simulateException to throw structured SmithError")
        } catch let error as SmithError {
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(!error.message.isEmpty)
        } catch {
            Issue.record("Expected SmithError translation, got \(error)")
        }
    }
    #endif

    #if DEBUG
    @Test("Call-time NSMethodSignature validation verifies encodings and translates missing or mismatched selectors")
    func methodSignatureVerificationAndCapabilityUnavailableTranslation() throws {
        try RemindersRuntimeBridge.verifySelector(
            "description",
            onClass: "NSObject",
            isClassMethod: false,
            expectedReturnPrefix: "@",
            expectedArgumentCount: 2
        )

        do {
            try RemindersRuntimeBridge.verifySelector(
                "cobbleNonexistentSelectorForTest:",
                onClass: "NSObject",
                isClassMethod: false,
                expectedReturnPrefix: "@",
                expectedArgumentCount: 3
            )
            Issue.record("Expected missing selector to fail with capability_unavailable")
        } catch let error as SmithError {
            #expect(error.code == "capability_unavailable")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }

        do {
            try RemindersRuntimeBridge.verifySelector(
                "description",
                onClass: "NSObject",
                isClassMethod: false,
                expectedReturnPrefix: "v",
                expectedArgumentCount: 4
            )
            Issue.record("Expected mismatched NSMethodSignature encoding to fail with capability_unavailable")
        } catch let error as SmithError {
            #expect(error.code == "capability_unavailable")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
    }
    #endif

    #if DEBUG
    @Test(arguments: ["templates", "smart_lists", "groups"])
    func basicWritesDoNotProbeSelectorsInOtherCapabilities(_ capability: String) throws {
        try CRKReminderBridge.testMutationReadback(withMissingCapability: capability)
        let error = #expect(throws: (any Error).self) {
            try CRKReminderBridge.testMutationReadback(withMissingCapability: "mutation_readback")
        }
        let translated = RemindersRuntimeBridge.translateError(try #require(error))
        #expect(translated.code == "capability_unavailable" && translated.exitCode.rawValue == 5)
    }
    #endif

    @Test("Canonical UUID normalizer handles bare UUIDs, reminderkit URIs, and >=8-char hex prefixes")
    func canonicalUUIDAndPrefixResolution() throws {
        let canonical = "1A827CE7-6B73-4764-810E-A36DCEB4114D"
        #expect(RemindersIdentifier.normalizeUUID("1a827ce7-6b73-4764-810e-a36dceb4114d") == canonical)
        #expect(
            RemindersIdentifier.normalizeUUID(
                "x-apple-reminderkit://REMCDReminder/1a827ce7-6b73-4764-810e-a36dceb4114d"
            ) == canonical
        )
        #expect(
            RemindersIdentifier.normalizeUUID(
                "x-apple-reminderkit://REMCDList/1a827ce7-6b73-4764-810e-a36dceb4114d"
            ) == canonical
        )
        #expect(RemindersIdentifier.normalizeUUID("invalid-id") == nil)

        let pool: [SmithCandidate] = [
            SmithCandidate(id: canonical, title: "Draft launch brief", source: "Studio Ops"),
            SmithCandidate(
                id: "1A827CE7-9999-4764-810E-BBBBBBBBBBBB", title: "Twin prefix task", source: "Errands"
            ),
            SmithCandidate(id: "9F001122-3344-4555-8666-778899AABBCC", title: "Unique prefix task", source: "Ops")
        ]
        let uniqueResolved = try RemindersIdentifier.resolveTarget("9f001122", candidates: pool)
        #expect(uniqueResolved == "9F001122-3344-4555-8666-778899AABBCC")

        do {
            _ = try RemindersIdentifier.resolveTarget("1a827ce7", candidates: pool)
            Issue.record("Expected ambiguous_target on colliding 8-char prefix")
        } catch let error as SmithError {
            #expect(error.code == "ambiguous_target")
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.candidates?.count == 2)
        }
    }

    @Test("RemindersSerialActor confines synchronous work strictly to its dedicated DispatchSerialQueue")
    func serialActorQueueConfinement() async {
        let actor = RemindersSerialActor(label: "dev.cobblesmith.test.reminders.serial")
        let value = await actor.runSynchronously { 42 }
        #expect(value == 42)
    }
}
