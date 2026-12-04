import Foundation

/// Reads a dependency's pin from `Package.swift` and `Package.resolved`, so tests can check that the two
/// agree without copying the version number into an assertion.
package enum PackagePins {
    /// The version in `exact: "…"` on the `.package(url:)` line for `url`, or `nil` when it is not pinned exactly.
    package static func exactRequirement(for url: String, in manifest: String) -> String? {
        let line = manifest.split(separator: "\n").first { $0.contains(".package(url: \"\(url)") }
        guard let line, let start = line.range(of: "exact: \"") else { return nil }
        return line[start.upperBound...].split(separator: "\"").first.map(String.init)
    }

    /// The resolved version of the package with this identity in `Package.resolved`.
    package static func resolvedVersion(identity: String, repoRoot: URL) throws -> String? {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("Package.resolved"))
        let pins = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["pins"] as? [[String: Any]]
        let pin = pins?.first { $0["identity"] as? String == identity }
        return (pin?["state"] as? [String: Any])?["version"] as? String
    }
}
