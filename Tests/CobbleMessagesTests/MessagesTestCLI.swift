import Foundation
import SmithCore

enum MessagesTestCLI {
    static func executable() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for path in [".build/arm64-apple-macosx/debug/cobble", ".build/debug/cobble"] {
            let binary = root.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble executable not found.")
    }
}
