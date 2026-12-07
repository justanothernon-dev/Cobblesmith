import Foundation
import SmithCore

public struct CobbleScreenConfig: Codable, Sendable, Equatable {
    public static let `default` = CobbleScreenConfig()
    public let excludeApps: [String]

    public init(excludeApps: [String] = []) {
        self.excludeApps = excludeApps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        excludeApps = try container.decodeIfPresent([String].self, forKey: .excludeApps) ?? []
    }

    public func validated(at configURL: URL) throws {
        guard excludeApps.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw SmithError(code: "invalid_config",
                             message: "screen.excludeApps contains a blank bundle ID in \(configURL.path).",
                             exitCode: .usageError)
        }
    }
}
