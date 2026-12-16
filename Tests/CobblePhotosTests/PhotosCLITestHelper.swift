import SmithTestSupport
import Foundation
import SmithCore

enum PhotosCLITestHelper {
    static let repoRoot = TestCLI.repoRoot

    static func run(_ arguments: [String], systemLibrary: URL? = nil) async throws -> TestProcessOutput {
        let executable = try await TestCLI.buildIfMissing()
        guard let systemLibrary else {
            return try await TestProcess.run(
                executable: executable,
                arguments: arguments,
                standardInput: .nullDevice
            )
        }
        let home = try makeTempDir(prefix: "cobble-photos-home")
        defer { try? FileManager.default.removeItem(at: home) }
        try writeSystemLibraryPlist(systemLibrary: systemLibrary, in: home)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        return try await TestProcess.run(
            executable: executable,
            arguments: arguments,
            environment: environment,
            standardInput: .nullDevice
        )
    }

    static func writeSystemLibraryPlist(systemLibrary: URL, in home: URL) throws {
        let plist = home.appendingPathComponent(
            "Library/Group Containers/group.com.apple.photolibraryd.private/Library/Preferences/"
            + "group.com.apple.photolibraryd.private.plist"
        )
        try FileManager.default.createDirectory(
            at: plist.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["SystemLibraryPath": systemLibrary.path],
            format: .binary,
            options: 0
        )
        try data.write(to: plist)
    }

    static func parseJSON(_ text: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw SmithError(code: "invalid_json", message: "Expected top-level JSON object.")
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
