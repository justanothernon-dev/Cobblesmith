import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Pass 2 S-05: Single-load SigLIP 2 score-photos --stream acceptance")
struct Pass2PhotosScoreStreamAcceptanceTests {
    @Test("S-05: score-photos --stream accepts stdin framing, rejects --inputs conflict, and fails offline cleanly")
    func scorePhotosStreamFlagsAndOfflineBehavior() async throws {
        let fixture = try await ScoreStreamCLIHelper()
        defer { fixture.remove() }

        let conflict = try await fixture.run(
            ["score-photos", "--stream", "--inputs", "/tmp/unused.json", "--labels", "receipt"]
        )
        #expect(conflict.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try conflict.errorCode() == "usage_error")

        let streamInput = #"{"inputs":[{"mediaAssetId":"ASSET-1","imagePath":"/tmp/missing.jpg"}]}"# + "\n"
        let offline = try await fixture.run(
            ["score-photos", "--stream", "--offline", "--labels", "receipt,document"],
            input: streamInput
        )
        #expect(offline.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(try offline.errorCode() == "model_not_cached")
    }
}

private struct ScoreStreamCLIHelper {
    let home: URL
    private let executable: URL

    init() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        executable = cobble.deletingLastPathComponent().appendingPathComponent(MLRuntimePaths.executableName)
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "cobble-ml is not built")
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-p2-sig-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }

    func run(_ arguments: [String], input: String = "") async throws -> TestProcessOutput {
        let inputFile = home.appendingPathComponent("stdin-\(UUID().uuidString.prefix(8)).jsonl")
        try Data(input.utf8).write(to: inputFile)
        defer { try? FileManager.default.removeItem(at: inputFile) }
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        return try await TestProcess.run(
            executable: executable, arguments: arguments, environment: environment,
            standardInput: try FileHandle(forReadingFrom: inputFile)
        )
    }
}

private extension TestProcessOutput {
    func errorCode() throws -> String? {
        let document = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return (document?["error"] as? [String: Any])?["code"] as? String
    }
}
