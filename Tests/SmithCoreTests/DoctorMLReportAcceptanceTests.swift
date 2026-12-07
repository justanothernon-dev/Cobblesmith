import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Doctor Passive ML Report and All-Traits CI")
struct DoctorMLReportAcceptanceTests {
    @Test("S-15a: cobble doctor reports passive ml status JSON and CI runs all-traits MLAudioTTS job")
    func doctorEmitsPassiveMLReportAndCICoversAllTraits() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()
        let isolatedHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s15a-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: isolatedHome) }

        let run = try await TestCLI.runIsolated(
            cobbleBinary,
            ["doctor", "--direct"],
            home: isolatedHome.path,
            environment: ["HOME": isolatedHome.path]
        )
        #expect(run.exitCode == 0, "doctor --direct failed: \(run.stdout) \(run.stderr)")
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(run.stdout.utf8)) as? [String: Any]
        )
        let mlReport = try #require(
            root["ml"] as? [String: Any],
            "Expected top-level ml object in cobble doctor output"
        )
        #expect(mlReport["versionMatches"] is Bool)
        #expect(mlReport["traits"] is [String])
        #expect(mlReport["licenses"] is [String])
        #expect(mlReport["cachedModels"] is [String])

        let listener = try #require(mlReport["listener"] as? [String: Any])
        #expect(listener["plistInstalled"] as? Bool == false)
        #expect(listener["running"] as? Bool == false)

        let semanticIndex = try #require(mlReport["semanticIndex"] as? [String: Any])
        #expect(semanticIndex["present"] as? Bool == false)

        let violations = try await JSONSchemaChecker.violations(response: run.stdout, command: ["doctor"])
        #expect(violations.isEmpty, "Schema violations for doctor: \(violations)")

        let ciYAML = try String(
            contentsOf: TestCLI.repoRoot.appendingPathComponent(".github/workflows/ci.yml"),
            encoding: .utf8
        )
        #expect(ciYAML.contains("swift build --product cobble"))
        #expect(ciYAML.contains("--traits MLAudioTTS"))
        #expect(ciYAML.contains("swift test --traits MLAudioTTS"))
    }
}
