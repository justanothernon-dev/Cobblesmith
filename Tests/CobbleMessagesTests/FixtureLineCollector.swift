import Foundation
import SmithCore
import Synchronization

/// Thread-safe sink for the NDJSON lines a watch run emits.
final class FixtureLineCollector: Sendable {
    private let lines = Mutex<[String]>([])

    var all: [String] { lines.withLock { $0 } }

    func append(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    func contains(_ needle: String) -> Bool {
        all.contains { $0.contains(needle) }
    }

    /// Every line as a JSON object, failing on anything that is not single-line JSON.
    func frames() throws -> [[String: Any]] {
        try all.map { line in
            guard !line.contains("\n"),
                  let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                throw SmithError(code: "invalid_ndjson", message: "Expected single-line JSON object.")
            }
            return object
        }
    }
}
