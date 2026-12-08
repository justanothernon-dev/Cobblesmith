import SmithTestSupport
import Foundation
import SmithCore

enum PhotosCLITestHelper {
    static let repoRoot = TestCLI.repoRoot

    static func run(_ arguments: [String]) async throws -> TestProcessOutput {
        let executable = try await TestCLI.buildIfMissing()
        return try await TestProcess.run(
            executable: executable,
            arguments: arguments,
            standardInput: .nullDevice
        )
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
