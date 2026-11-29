import Foundation
import GrannyCore
import Testing

@Suite("Core Foundation Acceptance")
struct CoreFoundationAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Package.swift targets Swift 6.2, macOS 15.1+, PhoneNumberKit 5.0.15, and stays slim")
    func packageManifestStaysSlimAndUpgraded() throws {
        let manifestURL = repoRoot.appendingPathComponent("Package.swift")
        let manifest = try String(contentsOf: manifestURL, encoding: .utf8)

        #expect(manifest.hasPrefix("// swift-tools-version: 6.2"))
        #expect(manifest.contains("15.1") || manifest.contains(".v15"))
        #expect(manifest.contains("https://github.com/PhoneNumberKit/PhoneNumberKit"))
        #expect(manifest.contains("5.0.15"))
        #expect(manifest.contains("SwiftLintBuildToolPlugin"))

        let coreTargetBlock = try PackageManifestParser.extractTargetBlock(named: "GrannyCore", from: manifest)
        #expect(coreTargetBlock.contains("PhoneNumberKit"))
        let forbiddenInCore = ["platform-imessage", "IMessage", "PlatformSDK", "FluidAudio", "TSRP", "EventKit"]
        for forbidden in forbiddenInCore {
            #expect(!coreTargetBlock.contains(forbidden))
        }

        #expect(!GrannyCore.version.isEmpty)
        #expect(!GrannyCore.buildCommit.isEmpty)
        #expect(GrannyCore.canParseSamplePhoneNumber("+14155552671") == "+14155552671")
    }

    @Test("Success envelope encodes plain {meta, results} JSON and compacts empty or default-false fields")
    func successEnvelopeCompactsEmptyAndDefaultFalseFields() throws {
        struct SampleResult: Codable, Sendable, Equatable {
            let id: String
            let displayName: String
            let emptyNote: String
            let optionalTag: String?
            let emptyItems: [String]
            let isPinned: Bool
            let isUnread: Bool
        }

        let item = SampleResult(
            id: "card-1",
            displayName: "Alex Rivera",
            emptyNote: "",
            optionalTag: nil,
            emptyItems: [],
            isPinned: false,
            isUnread: true
        )
        let meta = GrannyMeta(command: "sample.list", warnings: [])
        let envelope = GrannyResponseEnvelope(meta: meta, results: [item])
        let jsonData = try GrannyJSON.encode(envelope)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""

        #expect(!jsonString.contains("@context"))
        #expect(!jsonString.contains("@id"))
        #expect(!jsonString.contains("@graph"))

        let raw = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let metaObj = raw?["meta"] as? [String: Any]
        let resultsArr = raw?["results"] as? [[String: Any]]

        #expect(metaObj?["command"] as? String == "sample.list")
        #expect(metaObj?["warnings"] == nil)
        #expect(resultsArr?.count == 1)

        let encodedItem = resultsArr?.first
        #expect(encodedItem?["id"] as? String == "card-1")
        #expect(encodedItem?["displayName"] as? String == "Alex Rivera")
        #expect(encodedItem?["isUnread"] as? Bool == true)
        #expect(encodedItem?["emptyNote"] == nil)
        #expect(encodedItem?["optionalTag"] == nil)
        #expect(encodedItem?["emptyItems"] == nil)
        #expect(encodedItem?["isPinned"] == nil)

        let emptyEnvelope = GrannyResponseEnvelope<SampleResult>(
            meta: GrannyMeta(command: "sample.empty"),
            results: []
        )
        let emptyRaw = try JSONSerialization.jsonObject(
            with: GrannyJSON.encode(emptyEnvelope)
        ) as? [String: Any]
        #expect((emptyRaw?["results"] as? [Any])?.isEmpty == true)
    }

    @Test("Fatal error envelope encodes plain {error} JSON with compacted optional fields")
    func errorEnvelopeEncodesStructuredPayload() throws {
        let err = GrannyError(
            code: "permission_denied",
            message: "Contacts access is denied for Granny.app.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "contacts",
            status: "denied",
            remediation: "Run granny authorize in Terminal.",
            retrySafe: true,
            hint: ""
        )

        let jsonData = try GrannyJSON.encode(GrannyErrorEnvelope(error: err.payload))
        let raw = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let errObj = raw?["error"] as? [String: Any]

        #expect(raw?["meta"] == nil)
        #expect(raw?["results"] == nil)
        #expect(errObj?["code"] as? String == "permission_denied")
        #expect(errObj?["missingPermission"] as? String == "contacts")
        #expect(errObj?["status"] as? String == "denied")
        #expect(errObj?["retrySafe"] as? Bool == true)
        #expect(errObj?["hint"] == nil)
        #expect(errObj?["candidates"] == nil)
    }

    @Test("Entity deduplication preserves first-seen order by identifier")
    func deduplicationPreservesOrder() {
        struct ContactStub: Identifiable, Equatable, Sendable {
            let id: String
            let label: String
        }

        let input = [
            ContactStub(id: "+14155550101", label: "Casey Jordan"),
            ContactStub(id: "+14155550102", label: "Morgan Lee"),
            ContactStub(id: "+14155550101", label: "Duplicate Jordan")
        ]

        let deduped = GrannyDeduplication.deduplicate(input)
        #expect(deduped == [
            ContactStub(id: "+14155550101", label: "Casey Jordan"),
            ContactStub(id: "+14155550102", label: "Morgan Lee")
        ])
    }

    @Test("Shared exit codes match the CLI contract")
    func exitCodeMappingMatchesSpec() {
        #expect(GrannyExitCode.success.rawValue == 0)
        #expect(GrannyExitCode.genericFailure.rawValue == 1)
        #expect(GrannyExitCode.usageError.rawValue == 2)
        #expect(GrannyExitCode.notFound.rawValue == 3)
        #expect(GrannyExitCode.permissionOrGuardBlocked.rawValue == 4)
        #expect(GrannyExitCode.runtimeOrUncertainFailure.rawValue == 5)
        #expect(GrannyExitCode.ambiguousTarget.rawValue == 10)
    }

    @Test("Configuration loader returns defaults when missing, errors on malformed JSON, and honors CLI overrides")
    func configLoaderHandlesMissingMalformedAndOverrides() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-config-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appendingPathComponent("config.json")
        let defaultConfig = try GrannyConfigLoader.load(from: missingURL)
        #expect(defaultConfig == GrannyConfig.default)
        #expect(defaultConfig.direct == false)

        let validURL = tempDir.appendingPathComponent("valid-config.json")
        try Data(#"{"direct": false, "writeHostIdleSeconds": 3600}"#.utf8).write(to: validURL)
        let loaded = try GrannyConfigLoader.load(from: validURL)
        #expect(loaded.direct == false)
        #expect(loaded.writeHostIdleSeconds == 3600)

        let overridden = loaded.applyingOverrides(direct: true, writeHostIdleSeconds: 900)
        #expect(overridden.direct == true)
        #expect(overridden.writeHostIdleSeconds == 900)

        let malformedURL = tempDir.appendingPathComponent("malformed-config.json")
        try Data("{not-valid-json".utf8).write(to: malformedURL)
        #expect(throws: GrannyError.self) {
            _ = try GrannyConfigLoader.load(from: malformedURL)
        }
    }

    @Test("granny CLI exposes --version with commit metadata, --help, --direct, and omits --json/--human switches")
    func cliExposesVersionHelpAndDirectFlags() throws {
        let binaryURL = try Self.locateGrannyExecutable(repoRoot: repoRoot)

        let helpRun = try Self.runProcess(executable: binaryURL, arguments: ["--help"])
        #expect(helpRun.exitCode == 0)
        #expect(helpRun.stdout.contains("--direct"))
        #expect(helpRun.stdout.contains("--version"))
        #expect(!helpRun.stdout.contains("--json"))
        #expect(!helpRun.stdout.contains("--human"))

        let versionRun = try Self.runProcess(executable: binaryURL, arguments: ["--version"])
        #expect(versionRun.exitCode == 0)
        #expect(versionRun.stdout.contains(GrannyCore.version))
        #expect(versionRun.stdout.contains(GrannyCore.buildCommit))

        let badFlagRun = try Self.runProcess(executable: binaryURL, arguments: ["--unknown-nonexistent-flag"])
        #expect(badFlagRun.exitCode == GrannyExitCode.usageError.rawValue)
    }

    private static func locateGrannyExecutable(repoRoot: URL) throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        let buildProc = Process()
        buildProc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        buildProc.arguments = ["swift", "build", "--product", "granny"]
        buildProc.currentDirectoryURL = repoRoot
        try buildProc.run()
        buildProc.waitUntilExit()
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw GrannyError(
            code: "binary_not_found",
            message: "Built granny binary not found under .build.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private struct ProcessRunResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runProcess(
        executable: URL,
        arguments: [String]
    ) throws -> ProcessRunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        return ProcessRunResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

private enum PackageManifestParser {
    static func extractTargetBlock(named targetName: String, from manifest: String) throws -> String {
        guard let targetsStart = manifest.range(of: "targets: [") else {
            throw GrannyError(code: "manifest_parse_error", message: "Could not locate targets section.")
        }
        let targetsSlice = manifest[targetsStart.upperBound...]
        let marker = "name: \"\(targetName)\""
        guard let markerRange = targetsSlice.range(of: marker),
              let openTarget = targetsSlice[..<markerRange.lowerBound].range(
                of: ".target(",
                options: .backwards
              ) else {
            throw GrannyError(code: "manifest_parse_error", message: "Could not locate .target block.")
        }
        var depth = 0
        var index = openTarget.lowerBound
        var sawOpen = false
        while index < manifest.endIndex {
            let char = manifest[index]
            if char == "(" {
                depth += 1
                sawOpen = true
            } else if char == ")" {
                depth -= 1
                if sawOpen && depth == 0 {
                    return String(manifest[openTarget.lowerBound...index])
                }
            }
            index = manifest.index(after: index)
        }
        throw GrannyError(code: "manifest_parse_error", message: "Unterminated .target block for \(targetName).")
    }
}
