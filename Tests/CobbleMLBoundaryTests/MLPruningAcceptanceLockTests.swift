import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("ML Pruning Lock — Slice 1: Target Collapse & Tier 1 Seams")
struct MLPruningSlice1LockTests {
    @Test("Collapsed CobbleMLRuntime target is internal-only with zero external library products")
    func collapsedMLRuntimeTargetAndProducts() async throws {
        let packageJSON = try await MLPruningLockSupport.loadPackageDescribeJSON()
        let targets = try #require(packageJSON["targets"] as? [[String: Any]])
        let targetsByName = Dictionary(uniqueKeysWithValues: targets.compactMap { target -> (String, [String: Any])? in
            guard let name = target["name"] as? String else { return nil }
            return (name, target)
        })

        #expect(targetsByName["CobbleMLRuntime"] != nil)
        #expect(targetsByName["CobbleMLModels"] == nil)
        #expect(targetsByName["CobbleAudioRuntime"] == nil)
        #expect(targetsByName["CobbleModelListener"] == nil)

        let cobbleMLDeps = targetsByName["cobble-ml"]?["target_dependencies"] as? [String] ?? []
        #expect(cobbleMLDeps.contains("CobbleMLRuntime"))
        #expect(!cobbleMLDeps.contains("CobbleMLModels"))
        #expect(!cobbleMLDeps.contains("CobbleAudioRuntime"))
        #expect(!cobbleMLDeps.contains("CobbleModelListener"))

        let products = try #require(packageJSON["products"] as? [[String: Any]])
        let productNames = Set(products.compactMap { $0["name"] as? String })
        #expect(!productNames.contains("CobbleMLRuntime"))
        #expect(!productNames.contains("CobbleMLModels"))
        #expect(!productNames.contains("CobbleAudioRuntime"))
        #expect(!productNames.contains("CobbleModelListener"))
    }

    @Test("Tier 1 seams moved to SmithMLContract, CI regex updated, and Maps tests relocated")
    func tier1SeamsCIAndMapsTests() throws {
        let root = TestCLI.repoRoot
        let fileManager = FileManager.default
        let expectedPresent = [
            "Sources/SmithMLContract/AppleSpeechTranscriptionEngine.swift",
            "Sources/SmithMLContract/AudioFormatEncoder.swift",
            "Tests/CobbleMapsTests/MapsSlice1AcceptanceTests.swift",
            "Tests/CobbleMapsTests/MapsSlice2AcceptanceTests.swift"
        ]
        for path in expectedPresent {
            #expect(fileManager.fileExists(atPath: root.appendingPathComponent(path).path), "Missing \(path)")
        }

        let expectedAbsent = [
            "Sources/CobbleVoiceMemos/AppleSpeechTranscriptionEngine.swift",
            "Sources/CobbleMLModels",
            "Sources/CobbleAudioRuntime",
            "Sources/CobbleModelListener",
            "Tests/CobbleMLBoundaryTests/MapsSlice1AcceptanceTests.swift",
            "Tests/CobbleMLBoundaryTests/MapsSlice2AcceptanceTests.swift"
        ]
        for path in expectedAbsent {
            #expect(
                !fileManager.fileExists(atPath: root.appendingPathComponent(path).path),
                "Should be absent: \(path)"
            )
        }

        let ciText = try String(contentsOf: root.appendingPathComponent(".github/workflows/ci.yml"), encoding: .utf8)
        let mlTraitsLine = try #require(ciText.split(separator: "\n").first { $0.contains("ml_traits_re=") })
        #expect(mlTraitsLine.contains("CobbleMLRuntime"))
        #expect(!mlTraitsLine.contains("CobbleMLModels"))
        #expect(!mlTraitsLine.contains("CobbleAudioRuntime"))
        #expect(!mlTraitsLine.contains("CobbleModelListener"))
    }
}

@Suite("ML Pruning Lock — Slice 2: Mach XPC, Package Pruning & HTTP Removal")
struct MLPruningSlice2LockTests {
    @Test("Package.resolved drops Hummingbird, MultipartKit, and SwiftNIO to at most 18 packages")
    func packageResolvedDropsHTTPAndNIOStack() throws {
        let resolvedURL = TestCLI.repoRoot.appendingPathComponent("Package.resolved")
        let data = try Data(contentsOf: resolvedURL)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let pins = try #require(json["pins"] as? [[String: Any]])
        let identities = Set(pins.compactMap { $0["identity"] as? String })

        #expect(pins.count <= 18, "Expected <= 18 resolved packages after HTTP removal, got \(pins.count)")
        for retired in [
            "hummingbird", "multipart-kit", "swift-nio", "swift-nio-http2",
            "swift-nio-ssl", "swift-nio-extras", "swift-nio-transport-services", "async-http-client"
        ] {
            #expect(!identities.contains(retired), "Retired package still pinned: \(retired)")
        }
    }

    @Test("Mach XPC files replace HTTP listener files and serve CLI removes HTTP flags")
    func xpcFilesAndServeCLISurface() async throws {
        let root = TestCLI.repoRoot
        let fileManager = FileManager.default
        let requiredFiles = [
            "Sources/SmithMLContract/ModelListenerXPCContract.swift",
            "Sources/SmithMLContract/ModelListenerXPCClient.swift",
            "Sources/SmithMLContract/XPCModelTransports.swift",
            "Sources/CobbleMLRuntime/Listener/ModelListenerXPCServer.swift",
            "Sources/CobbleMLRuntime/Listener/ListenerActivity.swift",
            "Sources/CobbleMLRuntime/Listener/ListenerClassifier.swift",
            "Sources/CobbleMLRuntime/Listener/LiveListenerAudio.swift",
            "Sources/CobbleMLRuntime/Models/UprightImageLoader.swift"
        ]
        for path in requiredFiles {
            #expect(fileManager.fileExists(atPath: root.appendingPathComponent(path).path), "Missing \(path)")
        }

        let retiredFiles = [
            "Sources/SmithMLContract/ModelListenerClient.swift",
            "Sources/SmithMLContract/AudioListenerTransport.swift",
            "Sources/CobbleMLRuntime/Listener/ModelListenerServer.swift",
            "Sources/CobbleMLRuntime/Listener/LaunchdSocket.swift",
            "Sources/CobbleMLRuntime/Listener/ListenerSecurity.swift",
            "Sources/CobbleMLRuntime/Listener/AudioRoutes.swift",
            "Sources/CobbleMLRuntime/Listener/ClassifyRoutes.swift",
            "Sources/CobbleMLRuntime/Listener/EmbeddingsRoutes.swift"
        ]
        for path in retiredFiles {
            #expect(
                !fileManager.fileExists(atPath: root.appendingPathComponent(path).path),
                "Retired HTTP file remains: \(path)"
            )
        }

        let cobbleML = try await MLPruningLockSupport.cobbleMLExecutable()
        let help = try await TestCLI.run(cobbleML, ["serve", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("--idle-timeout"))
        #expect(!help.stdout.contains("--port"))
        #expect(!help.stdout.contains("--socket-activated"))

        let staleMatches = try MLPruningLockSupport.grepSources(
            patterns: ["COBBLE_ML_LISTENER_URL", "127.0.0.1:30000"]
        )
        #expect(staleMatches.isEmpty, "Stale HTTP listener symbols remain: \(staleMatches)")
    }
}

@Suite("ML Pruning Lock — Slice 3: Tier 1 Apple Core & Atomic Kokoro Cut")
struct MLPruningSlice3LockTests {
    @Test("Tier 1 Apple engines exist and CLI flags match transcribe, speak, and classify contracts")
    func tier1AppleEnginesAndCLIFlags() async throws {
        let root = TestCLI.repoRoot
        let fileManager = FileManager.default
        let classifyPath = root.appendingPathComponent(
            "Sources/SmithMLContract/AppleFoundationClassifyEngine.swift"
        ).path
        #expect(fileManager.fileExists(atPath: classifyPath))

        let cobble = try await TestCLI.buildIfMissing()
        let cobbleML = try await MLPruningLockSupport.cobbleMLExecutable()

        let transcribeHelp = try await TestCLI.run(cobble, ["transcribe", "--help"])
        #expect(transcribeHelp.exitCode == 0)
        #expect(transcribeHelp.stdout.contains("--language"))

        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("cbl-lock-s3-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempDir) }
        let wavURL = tempDir.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.2)

        let fluidLang = try await TestCLI.runIsolated(
            cobble,
            ["transcribe", "--engine", "fluid", "--language", "en-US", wavURL.path],
            home: tempDir.path
        )
        #expect(fluidLang.exitCode == SmithExitCode.usageError.rawValue)

        let speakHelp = try await TestCLI.run(cobble, ["speak", "--help"])
        #expect(speakHelp.exitCode == 0)
        #expect(!speakHelp.stdout.contains("--kokoro-folded"))

        let mlSpeakHelp = try await TestCLI.run(cobbleML, ["speak", "--help"])
        #expect(mlSpeakHelp.exitCode == 0)
        #expect(!mlSpeakHelp.stdout.contains("--kokoro-folded"))

        let cobbleSpeakApple = try await TestCLI.runIsolated(
            cobble,
            ["speak", "--model", "apple", "--out", tempDir.appendingPathComponent("out.wav").path, "hello"],
            home: tempDir.path
        )
        #expect(cobbleSpeakApple.exitCode == SmithExitCode.usageError.rawValue)

        let mlSpeakApple = try await TestCLI.runIsolated(
            cobbleML,
            ["speak", "--model", "apple", "--out", tempDir.appendingPathComponent("out.wav").path, "hello"],
            home: tempDir.path
        )
        #expect(mlSpeakApple.exitCode == SmithExitCode.usageError.rawValue)

        let classifyHelp = try await TestCLI.run(cobble, ["classify", "--help"])
        #expect(classifyHelp.exitCode == 0)
        #expect(classifyHelp.stdout.contains("--engine"))

        let mlClassifyHelp = try await TestCLI.run(cobbleML, ["classify", "--help"])
        #expect(mlClassifyHelp.exitCode == 0)
        #expect(!mlClassifyHelp.stdout.contains("--engine"))

        let standards = try String(contentsOf: root.appendingPathComponent("CODING_STANDARDS.md"), encoding: .utf8)
        #expect(standards.contains("CobbleMLRuntime"))
        #expect(!standards.contains("Sources/CobbleMLModels/"))
    }
}

@Suite("ML Pruning Lock — Slice 4: Schema v4 FTS5 & Freshness")
struct MLPruningSlice4LockTests {
    @Test("Schema v4 FTS5, SemanticLexicalKey, NLTokenizer, AsyncThrowingChannel, and media revisions exist")
    func schemaV4AndFreshnessContracts() throws {
        let root = TestCLI.repoRoot
        let fileManager = FileManager.default
        let mediaRevPath = root.appendingPathComponent(
            "Sources/SmithMLContract/EmbeddingGemma2MediaRevisions.swift"
        ).path
        let lexicalKeyPath = root.appendingPathComponent(
            "Sources/CobbleSemanticIndex/SemanticLexicalKey.swift"
        ).path
        #expect(fileManager.fileExists(atPath: mediaRevPath))
        #expect(fileManager.fileExists(atPath: lexicalKeyPath))

        let dbSource = try String(
            contentsOf: root.appendingPathComponent("Sources/CobbleSemanticIndex/SemanticIndexDatabase.swift"),
            encoding: .utf8
        )
        #expect(dbSource.contains("schemaVersion = \"4\""))
        #expect(dbSource.contains("index_lexical_fts"))
        #expect(dbSource.contains("contentless_delete = 1"))
        #expect(dbSource.contains("trg_index_items_delete_fts"))
        #expect(!dbSource.contains("ensureTextCompletenessColumn"))
        #expect(!dbSource.contains("sqlObserver"))

        let syncSource = try String(
            contentsOf: root.appendingPathComponent("Sources/CobbleSemanticIndex/SemanticIndexSyncService.swift"),
            encoding: .utf8
        )
        #expect(syncSource.contains("AsyncThrowingChannel"))
        #expect(!syncSource.contains("PagePrefetchChannel"))

        let chunkerSource = try String(
            contentsOf: root.appendingPathComponent("Sources/CobbleSemanticIndex/SemanticDocumentChunker.swift"),
            encoding: .utf8
        )
        #expect(chunkerSource.contains("NLTokenizer"))
    }
}

@Suite("ML Pruning Lock — Slice 5: Runtime Hardening, Docs & Hygiene")
struct MLPruningSlice5LockTests {
    @Test("Hardened runtime symbols, PhotosScoreStreamChild timeout, ADR 0017, glossary, and skills match spec")
    func runtimeHardeningDocsAndSkills() throws {
        let root = TestCLI.repoRoot
        let fileManager = FileManager.default

        let diarizerStale = try MLPruningLockSupport.grepDirectory(
            root.appendingPathComponent("Sources/CobbleMLRuntime"),
            patterns: ["QueuedCancellation", "DiarizerBox"]
        )
        #expect(diarizerStale.isEmpty, "Retired diarizer wrappers remain: \(diarizerStale)")

        let audioMatches = try MLPruningLockSupport.grepDirectory(
            root.appendingPathComponent("Sources/CobbleMLRuntime/Audio"),
            patterns: ["loadLocal", "StreamedDiarizer"]
        )
        #expect(audioMatches.contains { $0.contains("loadLocal") })
        #expect(audioMatches.contains { $0.contains("StreamedDiarizer") })

        let streamChild = try String(
            contentsOf: root.appendingPathComponent("Sources/cobble/PhotosScoreStreamChild.swift"),
            encoding: .utf8
        )
        #expect(streamChild.contains("withTimeout"))

        let adr17URL = root.appendingPathComponent(
            "docs/adr/0017-xpc-model-listener-and-zero-download-apple-ml-core.md"
        )
        #expect(fileManager.fileExists(atPath: adr17URL.path))
        let adr17 = try String(contentsOf: adr17URL, encoding: .utf8)
        #expect(adr17.contains("0013"))
        #expect(adr17.contains("Mach XPC") || adr17.contains("MachServices"))

        let adr13 = try String(
            contentsOf: root.appendingPathComponent("docs/adr/0013-opt-in-ml-runtime-outside-permission-host.md"),
            encoding: .utf8
        )
        #expect(adr13.contains("0017"))

        let glossary = try String(contentsOf: root.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        #expect(!glossary.contains("POST /v1/classify"))
        #expect(glossary.contains("Mach XPC"))

        let transcribeSkill = try String(
            contentsOf: root.appendingPathComponent("skills/transcribe/SKILL.md"),
            encoding: .utf8
        )
        #expect(transcribeSkill.contains("--language"))
        #expect(!transcribeSkill.contains("--kokoro-folded"))

        let searchSkill = try String(contentsOf: root.appendingPathComponent("skills/search/SKILL.md"), encoding: .utf8)
        #expect(searchSkill.contains("--engine apple"))
        #expect(!searchSkill.contains("127.0.0.1:30000"))

        let staleLive = try MLPruningLockSupport.grepSources(
            patterns: ["kokoroFolded", "--kokoro-folded", "COBBLE_ML_LISTENER_URL", "127.0.0.1:30000"]
        )
        #expect(staleLive.isEmpty, "Stale live HTTP/Kokoro symbols remain in Sources/: \(staleLive)")
    }
}

private enum MLPruningLockSupport {
    static func loadPackageDescribeJSON() async throws -> [String: Any] {
        let describeRun = try await TestPackageInspection.shared.packageDescribeJSON()
        #expect(describeRun.exitCode == 0, "swift package describe failed: \(describeRun.stderr)")
        return try #require(
            try JSONSerialization.jsonObject(with: Data(describeRun.stdout.utf8)) as? [String: Any]
        )
    }

    static func cobbleMLExecutable() async throws -> URL {
        let cobble = try await TestCLI.buildIfMissing()
        let sibling = cobble.deletingLastPathComponent().appendingPathComponent("cobble-ml")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble-ml"],
            workingDirectory: TestCLI.repoRoot,
            timeout: .seconds(600)
        )
        return sibling
    }

    static func grepSources(patterns: [String]) throws -> [String] {
        try grepDirectory(TestCLI.repoRoot.appendingPathComponent("Sources"), patterns: patterns)
    }

    static func grepDirectory(_ directory: URL, patterns: [String]) throws -> [String] {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return []
        }
        var matches: [String] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            for pattern in patterns where content.contains(pattern) {
                matches.append("\(fileURL.lastPathComponent):\(pattern)")
            }
        }
        return matches
    }
}
