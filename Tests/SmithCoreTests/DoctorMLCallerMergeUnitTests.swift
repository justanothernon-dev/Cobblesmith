import Foundation
import SmithCore
import Testing

@Suite("Doctor caller ML merge")
struct DoctorMLCallerMergeUnitTests {
    @Test("Merging a mismatched cobble-ml commit marks doctor unhealthy and appends the remediation step")
    func mismatchedCommitMarksUnhealthyAndAppendsRemediation() {
        let hostJSON: [String: JSONValue] = [
            "healthy": .bool(true),
            "ml": .object(["versionMatches": .bool(false)])
        ]
        let mismatched = DoctorMLReport(
            observation: MLRuntimeObservation(
                binaryPath: "/tmp/cobble-ml",
                commit: "00000000dead",
                traits: ["Diarizer"],
                cachedModels: []
            ),
            cobbleCommit: "11111111beef"
        )
        let merged = DoctorMLReport.merging(mismatched, intoDoctorJSON: hostJSON)
        #expect(merged["healthy"] == JSONValue.bool(false))
        guard case .array(let steps) = merged["remediations"] else {
            Issue.record("Expected remediations array on merged doctor JSON")
            return
        }
        #expect(steps.count == 1)
        if case .string(let step) = steps.first {
            #expect(step.contains("00000000dead"))
        } else {
            Issue.record("Expected string remediation")
        }
    }

    @Test("Merging a matching cobble-ml commit preserves healthy true and omits empty remediations")
    func matchingCommitPreservesHealthy() {
        let hostJSON: [String: JSONValue] = [
            "healthy": .bool(true),
            "ml": .object(["versionMatches": .bool(false)])
        ]
        let matching = DoctorMLReport(
            observation: MLRuntimeObservation(
                binaryPath: "/tmp/cobble-ml",
                commit: "11111111beef",
                traits: ["Diarizer", "MLAudioTTS"],
                cachedModels: ["embeddinggemma-2-coreml-70fcf18f"]
            ),
            cobbleCommit: "11111111beef"
        )
        let merged = DoctorMLReport.merging(matching, intoDoctorJSON: hostJSON)
        #expect(merged["healthy"] == JSONValue.bool(true))
        #expect(merged["remediations"] == nil)
    }
}
