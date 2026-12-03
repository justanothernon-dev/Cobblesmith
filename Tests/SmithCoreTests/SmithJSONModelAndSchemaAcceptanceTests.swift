import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("SmithJSON Model Rules, --full Flag, and Draft 2020-12 Schema Acceptance")
struct SmithJSONModelAndSchemaAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct SampleDiagnosticItem: Encodable, Sendable, SmithJSONModel {
        static let preservedFalseKeys: Set<String> = ["healthy", "retrySafe"]
        static let preservedEmptyArrayKeys: Set<String> = ["turns"]

        let healthy: Bool
        let retrySafe: Bool
        let optionalFlag: Bool
        let turns: [String]
        let extraTags: [String]
        let emptyNote: String
    }

    @Test("SmithJSON encodes model-owned preserved rules and removes manual call-site key lists")
    func modelOwnedPreservationRulesAndZeroCallSiteKeyLists() throws {
        let sample = SampleDiagnosticItem(
            healthy: false,
            retrySafe: false,
            optionalFlag: false,
            turns: [],
            extraTags: [],
            emptyNote: ""
        )
        let envelope = SmithResponseEnvelope(meta: SmithMeta(command: "sample.check"), results: [sample])
        let compact = try SmithJSON.encodeToString(envelope)
        #expect(compact.contains("\"healthy\":false"))
        #expect(compact.contains("\"retrySafe\":false"))
        #expect(compact.contains("\"turns\":[]"))
        #expect(!compact.contains("optionalFlag"))
        #expect(!compact.contains("extraTags"))
        #expect(!compact.contains("emptyNote"))

        let fullJSON = try SmithJSON.encodeToString(envelope, full: true)
        #expect(fullJSON.contains("\"optionalFlag\":false"))
        #expect(fullJSON.contains("\"extraTags\":[]"))
        #expect(fullJSON.contains("\"warnings\":[]"))

        try assertZeroCallSitePreservationLists()
    }

    @Test("CLI compact default omits empty fields while --full emits explicit booleans and arrays")
    func cliCompactDefaultVersusFullFlag() async throws {
        let binary = try await locateCobbleBinary()
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-json-full-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let compactRun = try await runCLI(binary, ["doctor", "--direct"], home: home.path)
        let compactObj = try JSONSerialization.jsonObject(with: Data(compactRun.stdout.utf8)) as? [String: Any]
        let compactMeta = compactObj?["meta"] as? [String: Any]
        let compactItem = (compactObj?["results"] as? [[String: Any]])?.first
        #expect(compactItem?["healthy"] is Bool)
        #expect(compactMeta?["warnings"] == nil)

        let fullRun = try await runCLI(binary, ["doctor", "--direct", "--full"], home: home.path)
        let fullObj = try JSONSerialization.jsonObject(with: Data(fullRun.stdout.utf8)) as? [String: Any]
        let fullMeta = fullObj?["meta"] as? [String: Any]
        let fullItem = (fullObj?["results"] as? [[String: Any]])?.first
        #expect(fullMeta?["warnings"] is [Any])
        #expect(fullItem?["remediations"] is [Any])
    }

    @Test("CLI cobble schema emits JSON Schema Draft 2020-12 for config, scopes, doctor, and commands")
    func cliSchemaEmitsDraft202012Documents() async throws {
        let binary = try await locateCobbleBinary()
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-schema-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let listRun = try await runCLI(binary, ["schema", "--list"], home: home.path)
        #expect(listRun.exitCode == 0 && listRun.stdout.contains("scopes") && listRun.stdout.contains("doctor"))

        for target in [["schema", "config"], ["schema", "scopes"], ["schema", "doctor"],
                       ["schema", "messages", "unread"]] {
            let output = try await runCLI(binary, target, home: home.path)
            #expect(output.exitCode == 0, "Expected exit 0 for \(target)")
            #expect(!output.stdout.contains("@context"))
            let doc = try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any]
            #expect(doc?["$schema"] as? String == "https://json-schema.org/draft/2020-12/schema")
            #expect(doc?["type"] as? String == "object")
            #expect((doc?["properties"] as? [String: Any])?.isEmpty == false)
        }

        try await assertDoctorAndScopesSchemaDetails(binary: binary, home: home.path)
    }

    private func assertDoctorAndScopesSchemaDetails(binary: URL, home: String) async throws {
        let scopesOut = try await runCLI(binary, ["schema", "scopes"], home: home)
        let scopesDoc = try JSONSerialization.jsonObject(with: Data(scopesOut.stdout.utf8)) as? [String: Any]
        let scopesProps = scopesDoc?["properties"] as? [String: Any] ?? [:]
        #expect(scopesProps["version"] != nil && scopesProps["scopes"] != nil)

        let doctorOut = try await runCLI(binary, ["schema", "doctor"], home: home)
        #expect(doctorOut.stdout.contains("\"healthy\""))
        #expect(doctorOut.stdout.contains("\"remediations\""))
        #expect(doctorOut.stdout.contains("\"default\""))

        let unknown = try await runCLI(binary, ["schema", "nonexistent-target"], home: home)
        #expect(unknown.exitCode != 0 && unknown.stdout.contains("\"error\""))
    }

    private func assertZeroCallSitePreservationLists() throws {
        let sourcesURL = repoRoot.appendingPathComponent("Sources", isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: sourcesURL, includingPropertiesForKeys: nil)
        let bannedCallSites = ["preservingFalseFor:", "preservingEmptyArraysFor:", "preservingEmptyFor:"]
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift", fileURL.lastPathComponent != "SmithJSON.swift",
                  let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            for token in bannedCallSites {
                #expect(!text.contains(token), "Found manual \(token) in \(fileURL.lastPathComponent)")
            }
        }
    }

    private func locateCobbleBinary() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble binary not found.")
    }

    private func runCLI(_ executable: URL, _ arguments: [String], home: String) async throws -> TestProcessOutput {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        return try await TestProcess.run(
            executable: executable,
            arguments: arguments,
            environment: env,
            standardInput: .nullDevice
        )
    }
}
