import Foundation
import GrannyCore
import SQLite3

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
        let errBox = LockedStringBox()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errBox.set(String(data: data, encoding: .utf8) ?? "")
            group.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return PhotosCLIRunResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: errBox.get()
        )
    }

    static func parseJSON(_ text: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw GrannyError(code: "invalid_json", message: "Expected top-level JSON object.")
        }
        return object
    }

    static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func bindPlaceArchive(_ handle: OpaquePointer, attrPK: Int, blob: Data) throws {
        var stmt: OpaquePointer?
        let sql = "UPDATE ZADDITIONALASSETATTRIBUTES SET ZREVERSELOCATIONDATA = ?, "
            + "ZREVERSELOCATIONDATAISVALID = 1 WHERE Z_PK = ?;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw GrannyError(code: "prep_failed", message: "Failed preparing place update.")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = blob.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(blob.count), transient)
        }
        sqlite3_bind_int(stmt, 2, Int32(attrPK))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw GrannyError(code: "step_failed", message: "Failed updating place blob.")
        }
    }
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    func set(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
