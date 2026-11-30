import Foundation
import GrannyCore
import Synchronization

struct PhotosCLIRunResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum PhotosCLITestHelper {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func run(_ arguments: [String]) throws -> PhotosCLIRunResult {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw GrannyError(code: "missing_binary", message: "granny debug binary not found")
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()

        let group = DispatchGroup()
        let errText = Mutex("")
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            errText.withLock { $0 = text }
            group.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return PhotosCLIRunResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: errText.withLock { $0 }
        )
    }

    static func parseJSON(_ text: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw GrannyError(code: "invalid_json", message: "Expected top-level JSON object.")
        }
        return object
    }

    static func makeTempDir(prefix: String) throws -> URL {
        try Stage2DecoderSupport.makeTempDir(prefix: prefix)
    }

    static func bindPlaceArchive(_ handle: OpaquePointer, attrPK: Int, blob: Data) throws {
        try Stage2DecoderSupport.bindPlaceArchive(handle, attrPK: attrPK, blob: blob, isValid: 1)
    }
}
