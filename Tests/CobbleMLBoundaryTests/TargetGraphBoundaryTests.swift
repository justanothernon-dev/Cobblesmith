import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Cobble ML Target Graph and Binary Boundary")
struct TargetGraphBoundaryTests {
    private static let zeroMLRoots: Set<String> = [
        "CobbleMaps",
        "CobbleScreen",
        "cobble",
        "CobbleVoiceMemos",
        "CobbleSemanticIndex",
        "SmithMLContract"
    ]

    private static let requiredTargets: Set<String> = [
        "cobble",
        "CobbleVoiceMemos",
        "CobbleSemanticIndex",
        "SmithMLContract",
        "cobble-ml",
        "CobbleMLRuntime"
    ]

    private static let forbiddenDependencies: Set<String> = [
        "FluidAudio",
        "CobbleMLRuntime",
        "Hummingbird",
        "HummingbirdCore",
        "MultipartKit",
        "NIO",
        "NIOCore",
        "NIOPosix",
        "NIOHTTP1"
    ]

    @Test("S-01: Zero ML or SwiftNIO targets and symbols in cobble and its non-ML libraries")
    func zeroMLOrSwiftNIOTargetsAndSymbolsInCobble() async throws {
        let targetsByName = try await Self.loadPackageTargets()
        #expect(targetsByName["CobbleTranscription"] == nil)
        #expect(targetsByName["CobbleMail"] == nil)
        #expect(targetsByName["CobbleSchemas"] == nil)
        #expect(targetsByName["CobbleSchemaContractTests"] == nil)
        let mapsDependencies = targetsByName["CobbleMaps"]?["target_dependencies"] as? [String]
        #expect(mapsDependencies == ["SmithCore", "CGeoServices"])
        #expect(targetsByName["CobbleScreen"]?["target_dependencies"] as? [String] == ["SmithCore", "SmithVision"])
        for required in Self.requiredTargets {
            #expect(targetsByName[required] != nil, "Missing expected target \(required)")
        }

        for root in Self.zeroMLRoots {
            let reachable = Self.reachableDependencies(from: root, targetsByName: targetsByName)
            for dependency in reachable {
                let isForbidden = Self.forbiddenDependencies.contains(dependency)
                    || dependency.hasPrefix("NIO")
                    || dependency.hasPrefix("Hummingbird")
                #expect(!isForbidden, "Zero-ML target \(root) transitively depends on \(dependency)")
            }
        }

        let lintConfig = try String(
            contentsOf: TestCLI.repoRoot.appendingPathComponent(".swiftlint.yml"),
            encoding: .utf8
        )
        #expect(lintConfig.contains("MLAudioTTS"))
        #expect(lintConfig.contains("Sources/cobble"))

        let cobbleBinary = try await TestCLI.buildIfMissing()
        let leakingLines = try await Self.leakingMLOrNIOSymbols(in: cobbleBinary)
        #expect(leakingLines.isEmpty, "Unexpected ML/NIO symbols in cobble: \(leakingLines.prefix(5))")
    }

    @Test("S-02a: cobble transcribe --engine fluid returns capability_not_built when cobble-ml is absent")
    func transcribeFluidWithoutCobbleMLReturnsCapabilityNotBuilt() async throws {
        let builtCobble = try await TestCLI.buildIfMissing()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s02a-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let isolatedHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let isolatedCobble = try Self.stageIsolatedCobble(from: builtCobble, in: tempRoot, home: isolatedHome)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let wavURL = tempRoot.appendingPathComponent("clip.wav")
        try Self.writeMinimalPCM16WAV(to: wavURL)

        let env = ["HOME": isolatedHome.path, "PATH": "/usr/bin:/bin"]
        let fluidRun = try await TestCLI.runIsolated(
            isolatedCobble,
            ["transcribe", "--engine", "fluid", wavURL.path],
            home: isolatedHome.path,
            environment: env
        )
        #expect(fluidRun.exitCode == SmithExitCode.usageError.rawValue)
        let errorPayload = try #require(
            (try JSONSerialization.jsonObject(with: Data(fluidRun.stdout.utf8)) as? [String: Any])?["error"]
                as? [String: Any]
        )
        #expect(errorPayload["code"] as? String == "capability_not_built")
        let combinedGuidance = [
            errorPayload["message"] as? String,
            errorPayload["hint"] as? String,
            errorPayload["remediation"] as? String
        ].compactMap { $0 }.joined(separator: " ")
        #expect(combinedGuidance.contains("cobble-ml"))
    }

    @Test func retiredListenerAndSpeechSettingsHaveNoLiveReferences() throws {
        let negativeContractTests = [
            "MLPruningAcceptanceLockTests.swift", "PackagingAndSkillAcceptanceTests.swift",
            "TargetGraphBoundaryTests.swift"
        ]
        let retired = ["COBBLE_ML_LISTENER_URL", "127.0.0.1:30000", "--kokoro-folded", "kokoroFolded"]
        for directory in ["Sources", "Tests"] {
            let root = TestCLI.repoRoot.appendingPathComponent(directory)
            let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                if directory == "Tests", negativeContractTests.contains(url.lastPathComponent) { continue }
                var source = try String(contentsOf: url, encoding: .utf8)
                if url.lastPathComponent == "SpeechSynthesisTests.swift" {
                    source = source.replacingOccurrences(of: "kokoroFoldedGenerator", with: "")
                }
                for name in retired {
                    #expect(!source.contains(name), "Retired setting in \(url.lastPathComponent): \(name)")
                }
            }
        }
    }

    private static func loadPackageTargets() async throws -> [String: [String: Any]] {
        let describeRun = try await TestPackageInspection.shared.packageDescribeJSON()
        #expect(describeRun.exitCode == 0, "swift package describe failed: \(describeRun.stderr)")
        let packageJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(describeRun.stdout.utf8)) as? [String: Any]
        )
        let targets = try #require(packageJSON["targets"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: targets.compactMap { target -> (String, [String: Any])? in
            guard let name = target["name"] as? String else { return nil }
            return (name, target)
        })
    }

    private static func leakingMLOrNIOSymbols(in binary: URL) async throws -> [Substring] {
        let nmRun = try await TestPackageInspection.shared.nmOutput(flags: ["-gU"], for: binary)
        #expect(nmRun.exitCode == 0)
        return nmRun.stdout.split(separator: "\n").filter { line in
            line.contains("FluidAudio")
                || line.contains("CoreML")
                || line.contains("NIOCore")
                || line.contains("NIOPosix")
                || line.contains("Hummingbird")
                || line.contains("MLAudioTTS")
        }
    }

    private static func stageIsolatedCobble(from builtCobble: URL, in tempRoot: URL, home: URL) throws -> URL {
        let isolatedBin = tempRoot.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let isolatedCobble = isolatedBin.appendingPathComponent("cobble")
        try FileManager.default.copyItem(at: builtCobble, to: isolatedCobble)
        let phoneBundle = builtCobble.deletingLastPathComponent()
            .appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
        if FileManager.default.fileExists(atPath: phoneBundle.path) {
            try FileManager.default.copyItem(
                at: phoneBundle,
                to: isolatedBin.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            )
        }
        return isolatedCobble
    }

    private static func reachableDependencies(
        from root: String,
        targetsByName: [String: [String: Any]]
    ) -> Set<String> {
        var visitedTargets: Set<String> = []
        var collected: Set<String> = []
        var queue: [String] = [root]

        while let current = queue.popLast() {
            guard visitedTargets.insert(current).inserted,
                  let target = targetsByName[current] else {
                continue
            }
            let targetDeps = target["target_dependencies"] as? [String] ?? []
            let productDeps = target["product_dependencies"] as? [String] ?? []
            for dep in targetDeps {
                collected.insert(dep)
                queue.append(dep)
            }
            for product in productDeps {
                collected.insert(product)
            }
        }
        return collected
    }

    private static func writeMinimalPCM16WAV(to url: URL) throws {
        let sampleRate: UInt32 = 16_000
        let dataByteCount = UInt32(1_600 * 2)
        var wav = Data("RIFF".utf8)
        var chunkSize = (36 + dataByteCount).littleEndian
        withUnsafeBytes(of: &chunkSize) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "WAVEfmt ".utf8)
        var fmtChunkSize = UInt32(16).littleEndian
        var audioFormat = UInt16(1).littleEndian
        var channels = UInt16(1).littleEndian
        var rate = sampleRate.littleEndian
        var byteRate = (sampleRate * 2).littleEndian
        var blockAlign = UInt16(2).littleEndian
        var bitsPerSample = UInt16(16).littleEndian
        withUnsafeBytes(of: &fmtChunkSize) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &audioFormat) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &channels) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &rate) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &byteRate) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &blockAlign) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &bitsPerSample) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "data".utf8)
        var subchunk2Size = dataByteCount.littleEndian
        withUnsafeBytes(of: &subchunk2Size) { wav.append(contentsOf: $0) }
        wav.append(Data(count: Int(dataByteCount)))
        try wav.write(to: url)
    }
}
