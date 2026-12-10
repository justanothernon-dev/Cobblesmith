import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("cobble classify options, schema, and forwarding to cobble-ml")
struct ClassifyContractTests {
    @Test("--options accepts key arrays and description objects for choice, criteria for noul, levels for score")
    func optionsParse() throws {
        let array = try ClassifyOptionSet.parse(#"["receipt","invoice","note"]"#, kind: .choice)
        #expect(array.optionKeys == ["receipt", "invoice", "note"])
        #expect(array.options.allSatisfy { $0.description == nil })

        let described = #"{"receipt":"Payment receipt","note":"Personal note"}"#
        let object = try ClassifyOptionSet.parse(described, kind: .choice)
        #expect(object.options == [
            ClassifyOption(key: "note", description: "Personal note"),
            ClassifyOption(key: "receipt", description: "Payment receipt")
        ])

        let noul = try ClassifyOptionSet.parse(#"{"yes":"It is a receipt"}"#, kind: .noul)
        #expect(noul.options == [ClassifyOption(key: "no"), ClassifyOption(key: "yes", description: "It is a receipt")])
        #expect(try ClassifyOptionSet.parse(nil, kind: .noul).optionKeys == ["no", "yes"])

        let score = try ClassifyOptionSet.parse(#"["low","medium","high"]"#, kind: .score)
        #expect(score.optionKeys == ["low", "medium", "high"])
    }

    @Test("--options rejects malformed JSON and the wrong shape for each schema", arguments: [
        (#"["a","#, ClassifySchemaKind.choice),
        (#"[]"#, .choice),
        (#"["a","a"]"#, .choice),
        (#"[1,2]"#, .choice),
        (#"{"a":1}"#, .choice),
        (#"["no","yes"]"#, .noul),
        (#"{"maybe":"x"}"#, .noul),
        (#"["only"]"#, .score),
        (#"{"low":"x","high":"y"}"#, .score),
        (#"["a","b","c","d","e","f","g","h","i","j","k"]"#, .score)
    ])
    func optionsRejectBadShapes(json: String, kind: ClassifySchemaKind) {
        let error = #expect(throws: SmithError.self) { try ClassifyOptionSet.parse(json, kind: kind) }
        #expect(error?.code == "invalid_classify_options")
        #expect(error?.exitCode == .usageError)
    }

    @Test("A classify answer encodes its expected fields without undeclared keys")
    func classifyOutputMatchesDTOContract() throws {
        let result = ClassifyResult(
            kind: .choice, winner: "receipt", probability: 0.85,
            probabilities: ["receipt": 0.85, "note": 0.15], bucket: "E256", modelRevision: "31d0a53b"
        )
        let rendered = try SmithRenderer.renderList(SmithPage(results: [result])).stdout
        let root = try #require(try JSONSerialization.jsonObject(with: rendered) as? [String: Any])
        let first = try #require((root["results"] as? [[String: Any]])?.first)
        #expect(first["kind"] as? String == "choice")
        #expect(first["winner"] as? String == "receipt")
        #expect(first["bucket"] as? String == "E256")
        #expect(first["modelRevision"] as? String == "31d0a53b")
        #expect(first["tokens"] == nil)
    }

    @Test("An Apple answer encodes only kind, engine, and winner, alone and inside a batch item")
    func appleAnswerOmitsDecisionFields() throws {
        let result = ClassifyResult(kind: .choice, engine: .apple, winner: "receipt")
        let rendered = try SmithRenderer.renderList(SmithPage(results: [
            ClassifyBatchResultItem(id: "a", result: result)
        ])).stdout
        let root = try #require(try JSONSerialization.jsonObject(with: rendered) as? [String: Any])
        let first = try #require((root["results"] as? [[String: Any]])?.first)
        #expect(Set(first.keys) == ["id", "kind", "engine", "winner"])
        #expect(first["engine"] as? String == "apple")
    }

    @Test("cobble classify hands absolute paths to cobble-ml and forwards its answer")
    func cobbleClassifyForwards() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-classify-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cobble = try await Self.stageCobbleBesideStubML(in: root)
        let recorded = root.appendingPathComponent("arguments.txt")
        func run(_ arguments: [String]) async throws -> TestProcessOutput {
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = root.appendingPathComponent("home").path
            environment["PATH"] = "/usr/bin:/bin"
            return try await TestProcess.run(
                executable: cobble, arguments: arguments, environment: environment, workingDirectory: root,
                standardInput: .nullDevice
            )
        }

        let answer = try await run([
            "classify", "--schema", "choice", "--options", #"["receipt","note"]"#,
            "--text-file", "note.txt", "--image", "scan.png", "--offline"
        ])
        #expect(answer.exitCode == 0)
        #expect(answer.stdout.contains(#""results""#))
        // The temporary directory sits behind the /var -> /private/var link, which the child's cwd resolves.
        let forwarded = try String(contentsOf: recorded, encoding: .utf8)
            .replacingOccurrences(of: "/private" + root.path, with: root.path)
        #expect(forwarded == "classify\n--schema\nchoice\n--options\n[\"receipt\",\"note\"]\n"
            + "--text-file\n\(root.path)/note.txt\n--image\n\(root.path)/scan.png\n--offline\n")

        try FileManager.default.removeItem(at: recorded)
        let noInput = try await run(["classify", "--schema", "noul"])
        #expect(noInput.exitCode == SmithExitCode.usageError.rawValue)
        #expect(noInput.stdout.contains("usage_error"))
        let badOptions = try await run(["classify", "--schema", "score", "--options", #"["one"]"#, "--text", "x"])
        #expect(badOptions.exitCode == SmithExitCode.usageError.rawValue)
        #expect(!FileManager.default.fileExists(atPath: recorded.path))
    }

    @Test("cobble classify --jsonl checks input before starting cobble-ml, then hands it the lines on stdin")
    func cobbleClassifyForwardsBatch() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-jsonl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cobble = try await Self.stageCobbleBesideStubML(in: root)
        let recorded = root.appendingPathComponent("arguments.txt")
        let lines = #"{"id":"a","imagePath":"scan.png"}"# + "\n"
        try lines.write(to: root.appendingPathComponent("items.jsonl"), atomically: true, encoding: .utf8)
        try "{nope\n".write(to: root.appendingPathComponent("bad.jsonl"), atomically: true, encoding: .utf8)
        func run(_ arguments: [String]) async throws -> TestProcessOutput {
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = root.appendingPathComponent("home").path
            environment["PATH"] = "/usr/bin:/bin"
            return try await TestProcess.run(
                executable: cobble, arguments: arguments, environment: environment, workingDirectory: root,
                standardInput: .nullDevice
            )
        }

        let malformed = try await run(["classify", "--schema", "noul", "--jsonl", "bad.jsonl"])
        #expect(malformed.exitCode == SmithExitCode.usageError.rawValue)
        #expect(malformed.stdout.contains(#""code":"usage_error""#))
        let empty = try await run(["classify", "--schema", "noul", "--jsonl", "-"])
        #expect(empty.exitCode == SmithExitCode.usageError.rawValue)
        #expect(!FileManager.default.fileExists(atPath: recorded.path))

        let answer = try await run(["classify", "--schema", "noul", "--jsonl", "items.jsonl"])
        #expect(answer.exitCode == 0)
        #expect(try String(contentsOf: recorded, encoding: .utf8) == "classify\n--schema\nnoul\n--jsonl\n-\n")
        #expect(try String(contentsOf: root.appendingPathComponent("stdin.txt"), encoding: .utf8) == lines)
    }

    @Test("cobble-ml classify --offline with no cached model fails with model_not_cached after checking input")
    func cobbleMLClassifyOffline() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let executable = cobble.deletingLastPathComponent().appendingPathComponent(MLRuntimePaths.executableName)
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "cobble-ml is not built")
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-d3-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        func run(_ arguments: [String]) async throws -> TestProcessOutput {
            try await TestProcess.run(
                executable: executable, arguments: arguments, environment: environment, standardInput: .nullDevice
            )
        }

        let offline = try await run([
            "classify", "--schema", "choice", "--options", #"["a","b"]"#, "--text", "hi", "--offline"
        ])
        #expect(offline.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(offline.stdout.contains(#""code":"model_not_cached""#))
        #expect(offline.stderr.isEmpty)

        let missingFile = try await run([
            "classify", "--schema", "noul", "--text-file", home.appendingPathComponent("absent.txt").path, "--offline"
        ])
        #expect(missingFile.exitCode == SmithExitCode.usageError.rawValue)
        #expect(missingFile.stdout.contains(#""code":"text_file_unreadable""#))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Caches").path))
    }

    /// An isolated copy of cobble beside a stand-in cobble-ml that reports cobble's commit, records the
    /// arguments it is handed one per line, and prints an invented answer.
    private static func stageCobbleBesideStubML(in root: URL) async throws -> URL {
        let files = FileManager.default
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        let cobble = bin.appendingPathComponent("cobble")
        try files.copyItem(at: try await TestCLI.buildIfMissing(), to: cobble)
        let answer = #"{"results":[{"bucket":"E256","kind":"choice","modelRevision":"31d0a53b","#
            + #""probabilities":{"note":0.1,"receipt":0.9},"probability":0.9,"winner":"receipt"}]}"#
        let script = """
        #!/bin/bash
        set -euo pipefail
        if [[ "$1" == "status" ]]; then
            printf '{"cachedModels":[],"commit":"%s","traits":["Diarizer"],"version":"%s"}\\n' \\
                "\(SmithCore.buildCommit)" "\(SmithCore.version)"
            exit 0
        fi
        printf '%s\\n' "$@" > "\(root.appendingPathComponent("arguments.txt").path)"
        if [[ " $* " == *" --jsonl "* ]]; then cat > "\(root.appendingPathComponent("stdin.txt").path)"; fi
        printf '%s\\n' '\(answer)'
        """
        let stub = bin.appendingPathComponent(MLRuntimePaths.executableName)
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return cobble
    }
}
