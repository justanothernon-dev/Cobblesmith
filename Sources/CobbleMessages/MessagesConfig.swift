import Foundation
import SmithCore

/// Messages-specific user defaults nested under `"messages"` in `~/.config/cobble/config.json`.
/// Retired keys (`defaultDryRun`, `primaryInstance`, `writeHostIdleTimeout`) are ignored.
public struct CobbleMessagesConfig: Codable, Sendable, Equatable {
    public static let `default` = CobbleMessagesConfig()

    public let autoMarkRead: Bool
    /// How long the hidden `Messages.app` stays after the last write: a duration such as `"2h"`, or `"never"`.
    public let secondaryIdleTimeout: String

    public init(autoMarkRead: Bool = true, secondaryIdleTimeout: String = "2h") {
        self.autoMarkRead = autoMarkRead
        self.secondaryIdleTimeout = secondaryIdleTimeout
    }

    /// Idle seconds before the hidden instance is released; `nil` for `"never"`.
    public var resolvedSecondaryIdleSeconds: Int? {
        SmithDurationParser.seconds(secondaryIdleTimeout, fallback: 7_200)
    }

    /// Fails closed, naming the config file, on a malformed `messages` section or an invalid duration.
    static func validate(rawData: Data, url: URL) throws {
        let messages: CobbleMessagesConfig
        do {
            messages = try JSONDecoder().decode(CobbleMessagesConfig.self, from: rawData)
        } catch {
            throw SmithError.malformedConfig(at: url, underlying: error)
        }
        try SmithDurationParser.validate(messages.secondaryIdleTimeout, key: "messages.secondaryIdleTimeout", at: url)
    }

    private enum CodingKeys: String, CodingKey {
        case autoMarkRead
        case secondaryIdleTimeout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoMarkRead = try container.decodeIfPresent(Bool.self, forKey: .autoMarkRead) ?? Self.default.autoMarkRead
        secondaryIdleTimeout = try container.decodeIfPresent(String.self, forKey: .secondaryIdleTimeout)
            ?? Self.default.secondaryIdleTimeout
    }
}

public extension SmithConfig {
    /// Messages defaults from the `messages` section of the config file.
    var messages: CobbleMessagesConfig {
        domainConfig(CobbleMessagesConfig.self, for: CobbleMessagesDomain.descriptor.id) ?? .default
    }

    init(messages: CobbleMessagesConfig) {
        self = SmithConfig().settingDomainConfig(messages, for: CobbleMessagesDomain.descriptor.id)
    }
}
