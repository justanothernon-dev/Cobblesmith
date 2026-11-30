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
}
