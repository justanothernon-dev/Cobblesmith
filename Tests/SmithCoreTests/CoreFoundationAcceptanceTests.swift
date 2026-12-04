import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Core Foundation Acceptance")
struct CoreFoundationAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Package.swift uses tools 6.2, a macOS 27 floor and an exact resolved PhoneNumberKit pin; CI uses xcode-27")
    func packageManifestStaysSlimAndUpgraded() throws {
        let manifestURL = repoRoot.appendingPathComponent("Package.swift")
        let manifest = try String(contentsOf: manifestURL, encoding: .utf8)

        #expect(manifest.hasPrefix("// swift-tools-version: 6.2"))
        #expect(manifest.contains(#".macOS("27.0")"#))
        let phoneNumberKit = PackagePins.exactRequirement(
            for: "https://github.com/PhoneNumberKit/PhoneNumberKit", in: manifest
        )
        #expect(phoneNumberKit != nil)
        #expect(phoneNumberKit == (try PackagePins.resolvedVersion(identity: "phonenumberkit", repoRoot: repoRoot)))
        #expect(manifest.contains("SwiftLintBuildToolPlugin"))

        let ciURL = repoRoot.appendingPathComponent(".github/workflows/ci.yml")
        let ciWorkflow = try String(contentsOf: ciURL, encoding: .utf8)
        #expect(ciWorkflow.contains("runs-on: xcode-27"))

        let coreTargetBlock = try PackageManifestParser.extractTargetBlock(named: "SmithCore", from: manifest)
        #expect(!coreTargetBlock.contains("PhoneNumberKit"))
        #expect(!coreTargetBlock.contains("SmithIdentity"))
        let identityTargetBlock = try PackageManifestParser.extractTargetBlock(named: "SmithIdentity", from: manifest)
        #expect(identityTargetBlock.contains("PhoneNumberKit"))
        let forbiddenInCore = ["platform-imessage", "IMessage", "PlatformSDK", "FluidAudio", "TSRP", "EventKit"]
        for forbidden in forbiddenInCore {
            #expect(!coreTargetBlock.contains(forbidden))
        }

        #expect(!SmithCore.version.isEmpty)
        #expect(!SmithCore.buildCommit.isEmpty)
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
        let meta = SmithMeta(command: "sample.list", warnings: [])
        let envelope = SmithResponseEnvelope(meta: meta, results: [item])
        let jsonData = try SmithJSON.encode(envelope)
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

        let emptyEnvelope = SmithResponseEnvelope<SampleResult>(
            meta: SmithMeta(command: "sample.empty"),
            results: []
        )
        let emptyRaw = try JSONSerialization.jsonObject(
            with: SmithJSON.encode(emptyEnvelope)
        ) as? [String: Any]
        #expect((emptyRaw?["results"] as? [Any])?.isEmpty == true)
    }

    @Test("Fatal error envelope encodes plain {error} JSON with compacted optional fields")
    func errorEnvelopeEncodesStructuredPayload() throws {
        let err = SmithError(
            code: "permission_denied",
            message: "Contacts access is denied for Cobblesmith.app.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "contacts",
            status: "denied",
            remediation: "Run cobble authorize in Terminal.",
            retrySafe: true,
            hint: ""
        )

        let jsonData = try SmithJSON.encode(SmithErrorEnvelope(error: err.payload))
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

        let deduped = SmithDeduplication.deduplicate(input)
        #expect(deduped == [
            ContactStub(id: "+14155550101", label: "Casey Jordan"),
            ContactStub(id: "+14155550102", label: "Morgan Lee")
        ])
    }

    @Test("Shared exit codes match the CLI contract")
    func exitCodeMappingMatchesSpec() {
        #expect(SmithExitCode.success.rawValue == 0)
        #expect(SmithExitCode.genericFailure.rawValue == 1)
        #expect(SmithExitCode.usageError.rawValue == 2)
        #expect(SmithExitCode.notFound.rawValue == 3)
        #expect(SmithExitCode.permissionOrGuardBlocked.rawValue == 4)
        #expect(SmithExitCode.runtimeOrUncertainFailure.rawValue == 5)
        #expect(SmithExitCode.ambiguousTarget.rawValue == 10)
    }

    @Test("Configuration loader returns defaults when missing, errors on malformed JSON, and honors CLI overrides")
    func configLoaderHandlesMissingMalformedAndOverrides() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-config-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appendingPathComponent("config.json")
        let defaultConfig = try SmithConfigLoader.load(from: missingURL)
        #expect(defaultConfig == SmithConfig.default)
        #expect(defaultConfig.direct == false)

        let validURL = tempDir.appendingPathComponent("valid-config.json")
        try Data(#"{"direct": false, "writeHostIdleSeconds": 3600}"#.utf8).write(to: validURL)
        let loaded = try SmithConfigLoader.load(from: validURL)
        #expect(loaded.direct == false)
        #expect(loaded.writeHostIdleSeconds == 3600)

        let overridden = loaded.applyingOverrides(direct: true, writeHostIdleSeconds: 900)
        #expect(overridden.direct == true)
        #expect(overridden.writeHostIdleSeconds == 900)

        let malformedURL = tempDir.appendingPathComponent("malformed-config.json")
        try Data("{not-valid-json".utf8).write(to: malformedURL)
        #expect(throws: SmithError.self) {
            _ = try SmithConfigLoader.load(from: malformedURL)
        }
    }

    @Test("cobble CLI exposes --version with commit metadata, --help, --direct, and omits --json/--human switches")
    func cliExposesVersionHelpAndDirectFlags() async throws {
        let binaryURL = try await Self.locateCobbleExecutable(repoRoot: repoRoot)

        let helpRun = try await TestProcess.run(executable: binaryURL, arguments: ["--help"])
        #expect(helpRun.exitCode == 0)
        #expect(helpRun.stdout.contains("--direct"))
        #expect(helpRun.stdout.contains("--version"))
        #expect(!helpRun.stdout.contains("--json"))
        #expect(!helpRun.stdout.contains("--human"))

        let versionRun = try await TestProcess.run(executable: binaryURL, arguments: ["--version"])
        #expect(versionRun.exitCode == 0)
        #expect(versionRun.stdout.contains(SmithCore.version))
        #expect(versionRun.stdout.contains(SmithCore.buildCommit))

        let badFlagRun = try await TestProcess.run(executable: binaryURL, arguments: ["--unknown-nonexistent-flag"])
        #expect(badFlagRun.exitCode == SmithExitCode.usageError.rawValue)
    }

    private static func locateCobbleExecutable(repoRoot: URL) async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"], workingDirectory: repoRoot
        )
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw SmithError(
            code: "binary_not_found",
            message: "Built cobble binary not found under .build.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

private enum PackageManifestParser {
    static func extractTargetBlock(named targetName: String, from manifest: String) throws -> String {
        guard let targetsStart = manifest.range(of: "targets: [") else {
            throw SmithError(code: "manifest_parse_error", message: "Could not locate targets section.")
        }
        let targetsSlice = manifest[targetsStart.upperBound...]
        let marker = "name: \"\(targetName)\""
        guard let markerRange = targetsSlice.range(of: marker),
              let openTarget = targetsSlice[..<markerRange.lowerBound].range(
                of: ".target(",
                options: .backwards
              ) else {
            throw SmithError(code: "manifest_parse_error", message: "Could not locate .target block.")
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
        throw SmithError(code: "manifest_parse_error", message: "Unterminated .target block for \(targetName).")
    }
}
