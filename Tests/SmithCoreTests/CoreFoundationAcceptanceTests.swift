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
        #expect(!manifest.contains("SwiftLintBuildToolPlugin"))

        let ciURL = repoRoot.appendingPathComponent(".github/workflows/ci.yml")
        let ciWorkflow = try String(contentsOf: ciURL, encoding: .utf8)
        #expect(ciWorkflow.contains("runs-on: xcode-27"))
        #expect(ciWorkflow.contains("swiftlint lint --strict"))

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

    @Test("A rendered page omits absent fields and preserves explicit empty strings and collections")
    func pagePreservesExplicitEmptyValues() throws {
        struct SampleResult: Codable, Sendable, Equatable {
            let id: String
            let displayName: String
            let emptyNote: String
            let optionalTag: String?
            let emptyItems: [String]
            let isPinned: Bool?
            let isUnread: Bool
        }

        let item = SampleResult(
            id: "card-1",
            displayName: "Alex Rivera",
            emptyNote: "",
            optionalTag: nil,
            emptyItems: [],
            isPinned: nil,
            isUnread: true
        )
        let page = SmithPage(outcome: SmithOutcome(warnings: []), results: [item])
        let jsonData = try SmithRenderer.renderList(page).stdout
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""

        #expect(!jsonString.contains("@context"))
        #expect(!jsonString.contains("@id"))
        #expect(!jsonString.contains("@graph"))

        let raw = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let resultsArr = raw?["results"] as? [[String: Any]]

        #expect(raw?.keys.sorted() == ["results"])
        #expect(resultsArr?.count == 1)

        let encodedItem = resultsArr?.first
        #expect(encodedItem?["id"] as? String == "card-1")
        #expect(encodedItem?["displayName"] as? String == "Alex Rivera")
        #expect(encodedItem?["isUnread"] as? Bool == true)
        #expect(encodedItem?["emptyNote"] as? String == "")
        #expect(encodedItem?["optionalTag"] == nil)
        #expect((encodedItem?["emptyItems"] as? [Any])?.isEmpty == true)
        #expect(encodedItem?["isPinned"] == nil)

        let empty = try SmithRenderer.renderList(SmithPage(results: [SampleResult]()))
        #expect(empty.stdout == Data("{\"results\":[]}\n".utf8))
    }

    @Test("Fatal error rendering preserves explicit values and adds build info")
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

        let jsonData = SmithRenderer.renderError(err).stdout
        let raw = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        let errObj = raw?["error"] as? [String: Any]

        #expect(raw?["meta"] == nil)
        #expect(raw?["results"] == nil)
        #expect(errObj?["code"] as? String == "permission_denied")
        #expect(errObj?["missingPermission"] as? String == "contacts")
        #expect(errObj?["status"] as? String == "denied")
        #expect(errObj?["retrySafe"] as? Bool == true)
        #expect(errObj?["hint"] as? String == "")
        #expect(errObj?["version"] as? String == SmithCore.version)
        #expect(errObj?["commit"] as? String == SmithCore.buildCommit)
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

    @Test("cobble CLI exposes --version with commit metadata, --help, hides --direct, omits --json/--human switches")
    func cliExposesVersionHelpAndDirectFlags() async throws {
        let binaryURL = try await Self.locateCobbleExecutable(repoRoot: repoRoot)

        let helpRun = try await TestProcess.run(executable: binaryURL, arguments: ["--help"])
        #expect(helpRun.exitCode == 0)
        #expect(!helpRun.stdout.contains("--direct"))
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

    @Test("CLI doctor defaults to flat summary view and expands metadata under --view full")
    func cliDoctorSummaryVersusFullView() async throws {
        let binary = try await Self.locateCobbleExecutable(repoRoot: repoRoot)
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-json-full-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let summaryRun = try await TestCLI.runIsolated(binary, ["doctor", "--direct"], home: home.path)
        let summaryObj = try JSONSerialization.jsonObject(with: Data(summaryRun.stdout.utf8)) as? [String: Any]
        #expect(summaryObj?["meta"] == nil && summaryObj?["results"] == nil)
        #expect(summaryObj?["healthy"] is Bool)
        #expect(summaryObj?["entitlements"] == nil && summaryObj?["bundledSkills"] == nil)

        let fullRun = try await TestCLI.runIsolated(binary, ["doctor", "--direct", "--view", "full"], home: home.path)
        let fullObj = try JSONSerialization.jsonObject(with: Data(fullRun.stdout.utf8)) as? [String: Any]
        #expect(fullObj?["meta"] == nil && fullObj?["results"] == nil)
        #expect(fullObj?["healthy"] is Bool)
        #expect(fullObj?["version"] as? String == SmithCore.version)

        let removedFull = try await TestCLI.runIsolated(binary, ["doctor", "--direct", "--full"], home: home.path)
        #expect(removedFull.exitCode == SmithExitCode.usageError.rawValue)
    }

    @Test("SmithTextTruncation enforces exact maxCharacters grapheme bounds for 0, 1, 8, and 300")
    func textTruncationEnforcesExactGraphemeBounds() {
        #expect(SmithTextTruncation.truncate("hello", maxCharacters: 0) == ("", true))
        #expect(SmithTextTruncation.truncate("   ", maxCharacters: 0) == ("", false))
        #expect(SmithTextTruncation.truncate("hello", maxCharacters: 1) == ("…", true))
        #expect(SmithTextTruncation.truncate("A", maxCharacters: 1) == ("A", false))

        let emoji12 = String(repeating: "👨‍👩‍👧‍👦", count: 12)
        let emoji8 = SmithTextTruncation.truncate(emoji12, maxCharacters: 8)
        #expect(emoji8.truncated == true)
        #expect(emoji8.text.count == 8)
        #expect(emoji8.text == String(repeating: "👨‍👩‍👧‍👦", count: 7) + "…")

        let longText = String(repeating: "a", count: 400)
        let clipped300 = SmithTextTruncation.truncate(longText, maxCharacters: 300)
        #expect(clipped300.truncated == true)
        #expect(clipped300.text.count == 300)
        #expect(clipped300.text.hasSuffix("…"))

        let exact300 = String(repeating: "b", count: 300)
        let kept300 = SmithTextTruncation.truncate(exact300, maxCharacters: 300)
        #expect(kept300.truncated == false && kept300.text.count == 300)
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
