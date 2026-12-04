import Foundation
import SmithCore

/// Messages-specific user defaults nested under `"messages"` in `~/.config/cobble/config.json`.
public struct CobbleMessagesConfig: Codable, Sendable, Equatable {
    public static let `default` = CobbleMessagesConfig()

    public let autoMarkRead: Bool
    public let defaultDryRun: Bool
    public let writeHostIdleTimeout: String?
    public let secondaryIdleTimeout: String
    public let primaryInstance: Bool

    public init(
        autoMarkRead: Bool = true,
        defaultDryRun: Bool = false,
        writeHostIdleTimeout: String? = nil,
        secondaryIdleTimeout: String = "30m",
        primaryInstance: Bool = false
    ) {
        self.secondaryIdleTimeout = secondaryIdleTimeout
        self.primaryInstance = primaryInstance
        self.autoMarkRead = autoMarkRead
        self.defaultDryRun = defaultDryRun
        self.writeHostIdleTimeout = writeHostIdleTimeout
    }

    public var resolvedSecondaryIdleSeconds: Int? {
        SmithDurationParser.seconds(secondaryIdleTimeout, fallback: 1800)
    }

    /// Fails closed on a malformed `messages` section or an idle timeout that is not a duration.
    static func validate(rawData: Data, url: URL) throws {
        let messages: CobbleMessagesConfig
        do {
            messages = try JSONDecoder().decode(CobbleMessagesConfig.self, from: rawData)
        } catch {
            throw SmithError.malformedConfig(at: url, underlying: error)
        }
        try SmithDurationParser.validate(messages.writeHostIdleTimeout, key: "messages.writeHostIdleTimeout", at: url)
        try SmithDurationParser.validate(messages.secondaryIdleTimeout, key: "messages.secondaryIdleTimeout", at: url)
    }

    /// The host idle timeout older configs set under `messages`, read without failing on a malformed section.
    static func hostIdleTimeout(rawData: Data) -> String? {
        (try? JSONDecoder().decode(CobbleMessagesConfig.self, from: rawData))?.writeHostIdleTimeout
    }

    private enum CodingKeys: String, CodingKey {
        case secondaryIdleTimeout
        case primaryInstance
        case autoMarkRead
        case defaultDryRun
        case writeHostIdleTimeout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        secondaryIdleTimeout = try container.decodeIfPresent(String.self, forKey: .secondaryIdleTimeout)
            ?? defaults.secondaryIdleTimeout
        primaryInstance = try container.decodeIfPresent(Bool.self, forKey: .primaryInstance) ?? defaults.primaryInstance
        self.autoMarkRead = try container.decodeIfPresent(Bool.self, forKey: .autoMarkRead) ?? defaults.autoMarkRead
        self.defaultDryRun = try container.decodeIfPresent(Bool.self, forKey: .defaultDryRun) ?? defaults.defaultDryRun
        self.writeHostIdleTimeout = try container.decodeIfPresent(String.self, forKey: .writeHostIdleTimeout)
    }
}

public extension SmithConfig {
    /// Messages defaults from the `messages` section of the config file.
    var messages: CobbleMessagesConfig {
        domainConfig(CobbleMessagesConfig.self, for: CobbleMessagesDomain.descriptor.id) ?? .default
    }

    init(messages: CobbleMessagesConfig) {
        self = SmithConfig().replacingMessages(messages)
    }

    /// Keeps the host idle time in step with the legacy timeout the new section carries.
    private func replacingMessages(_ messages: CobbleMessagesConfig) -> SmithConfig {
        SmithConfig(
            direct: direct, hostIdleTimeout: hostIdleTimeout, writeHostIdleSeconds: writeHostIdleSeconds,
            domainConfigs: settingDomainConfig(messages, for: CobbleMessagesDomain.descriptor.id).domainConfigs,
            domainHostIdleTimeout: messages.writeHostIdleTimeout
        )
    }

    /// Idle time from the legacy `messages.writeHostIdleTimeout` (`nil` for `"never"`), falling back to
    /// `writeHostIdleSeconds`. The top-level `hostIdleTimeout` takes precedence over both.
    var resolvedWriteHostIdleSeconds: Int? {
        SmithDurationParser.seconds(messages.writeHostIdleTimeout, fallback: writeHostIdleSeconds)
    }

    func applyingOverrides(
        autoMarkRead: Bool? = nil,
        defaultDryRun: Bool? = nil,
        writeHostIdleTimeout: String? = nil
    ) -> SmithConfig {
        let current = messages
        return replacingMessages(
            CobbleMessagesConfig(
                autoMarkRead: autoMarkRead ?? current.autoMarkRead,
                defaultDryRun: defaultDryRun ?? current.defaultDryRun,
                writeHostIdleTimeout: writeHostIdleTimeout ?? current.writeHostIdleTimeout,
                secondaryIdleTimeout: current.secondaryIdleTimeout,
                primaryInstance: current.primaryInstance
            )
        )
    }
}
