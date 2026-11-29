import Foundation
import GrannyCore

enum MessagesTestCLI {
    static func executable() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for path in [".build/arm64-apple-macosx/debug/granny", ".build/debug/granny"] {
            let binary = root.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny executable not found.")
    }

    static func run(executable: URL, arguments: [String]) throws -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
