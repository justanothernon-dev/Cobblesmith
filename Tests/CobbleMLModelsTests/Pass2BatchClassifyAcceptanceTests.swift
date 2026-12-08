import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Pass 2 S-01 & S-02: Batch classify --jsonl acceptance")
struct Pass2BatchClassifyAcceptanceTests {
    @Test("S-01 & S-02: classify --jsonl parses stdin JSONL and rejects bad, oversized, or conflicting input")
    func classifyJSONLValidationAndOfflineEntry() async throws {
        let fixture = try await MLCLIHelper()
        defer { fixture.remove() }

        let validJSONL = """
        {"id":"item-1","text":"First test message"}
        {"id":"item-2","text":"Second test message"}
        """
        let offline = try await fixture.run(
            ["classify", "--offline", "--schema", "noul", "--question", "Relevant?", "--jsonl", "-"],
            input: validJSONL
        )
        #expect(offline.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(try offline.errorCode() == "model_not_cached")

        let malformed = try await fixture.run(
            ["classify", "--offline", "--schema", "noul", "--question", "Relevant?", "--jsonl", "-"],
            input: "{not-json\n"
        )
        #expect(malformed.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try malformed.errorCode() == "usage_error")

        let tooMany = (1...501).map { #"{"id":"i-\#($0)","text":"hello"}"# }.joined(separator: "\n")
        let overCap = try await fixture.run(
            ["classify", "--offline", "--schema", "noul", "--question", "Relevant?", "--jsonl", "-"],
            input: tooMany
        )
        #expect(overCap.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try overCap.errorCode() == "usage_error")

        let conflict = try await fixture.run(
            ["classify", "--offline", "--schema", "noul", "--question", "Relevant?", "--jsonl", "-", "--text", "hi"],
            input: validJSONL
        )
        #expect(conflict.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try conflict.errorCode() == "usage_error")
    }
}

private struct MLCLIHelper {
    let home: URL
    private let executable: URL

    init() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        executable = cobble.deletingLastPathComponent().appendingPathComponent(MLRuntimePaths.executableName)
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "cobble-ml is not built")
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-p2-cls-\(UUID().uuidString.prefix(8))", isDirectory: true)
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
