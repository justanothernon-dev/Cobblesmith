import Foundation

/// Messages-specific user defaults nested under `"messages"` in `~/.config/granny/config.json`.
public struct GrannyMessagesConfig: Codable, Sendable, Equatable {
    public static let `default` = GrannyMessagesConfig()

    public let autoMarkRead: Bool
    public let defaultDryRun: Bool
    public let writeHostIdleTimeout: String?

    public init(
        autoMarkRead: Bool = true,
        defaultDryRun: Bool = false,
        writeHostIdleTimeout: String? = nil
    ) {
        self.autoMarkRead = autoMarkRead
        self.defaultDryRun = defaultDryRun
        self.writeHostIdleTimeout = writeHostIdleTimeout
    }

    private enum CodingKeys: String, CodingKey {
        case autoMarkRead
        case defaultDryRun
        case writeHostIdleTimeout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        self.autoMarkRead = try container.decodeIfPresent(Bool.self, forKey: .autoMarkRead) ?? defaults.autoMarkRead
        self.defaultDryRun = try container.decodeIfPresent(Bool.self, forKey: .defaultDryRun) ?? defaults.defaultDryRun
        self.writeHostIdleTimeout = try container.decodeIfPresent(String.self, forKey: .writeHostIdleTimeout)
    }
}

/// Persistent user configuration loaded from `~/.config/granny/config.json`.
public struct GrannyConfig: Codable, Sendable, Equatable {
    public static let `default` = GrannyConfig()

    public let direct: Bool
    public let writeHostIdleSeconds: Int
    public let messages: GrannyMessagesConfig

    public init(
        direct: Bool = false,
        writeHostIdleSeconds: Int = 7200,
        messages: GrannyMessagesConfig = .default
    ) {
        self.direct = direct
        self.writeHostIdleSeconds = writeHostIdleSeconds
        self.messages = messages
    }

    private enum CodingKeys: String, CodingKey {
        case direct
        case writeHostIdleSeconds
        case messages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        self.direct = try container.decodeIfPresent(Bool.self, forKey: .direct) ?? defaults.direct
        self.writeHostIdleSeconds = try container.decodeIfPresent(
            Int.self,
            forKey: .writeHostIdleSeconds
        ) ?? defaults.writeHostIdleSeconds
        self.messages = try container.decodeIfPresent(
            GrannyMessagesConfig.self,
            forKey: .messages
        ) ?? defaults.messages
    }

    /// Resolves effective idle timeout in seconds (`nil` when `writeHostIdleTimeout` is `"never"`).
    /// Falls back to `writeHostIdleSeconds` when `writeHostIdleTimeout` is unset or unparseable;
    /// `GrannyConfigLoader.load` rejects unparseable values before they reach here.
    public var resolvedWriteHostIdleSeconds: Int? {
        guard let timeout = messages.writeHostIdleTimeout else {
            return writeHostIdleSeconds
        }
        guard let parsed = GrannyDurationParser.idleTimeoutSeconds(timeout) else {
            return writeHostIdleSeconds
        }
        return parsed.seconds
    }

    public func applyingOverrides(
        direct: Bool? = nil,
        writeHostIdleSeconds: Int? = nil,
        autoMarkRead: Bool? = nil,
        defaultDryRun: Bool? = nil,
        writeHostIdleTimeout: String? = nil
    ) -> GrannyConfig {
        GrannyConfig(
            direct: direct ?? self.direct,
            writeHostIdleSeconds: writeHostIdleSeconds ?? self.writeHostIdleSeconds,
            messages: GrannyMessagesConfig(
                autoMarkRead: autoMarkRead ?? self.messages.autoMarkRead,
                defaultDryRun: defaultDryRun ?? self.messages.defaultDryRun,
                writeHostIdleTimeout: writeHostIdleTimeout ?? self.messages.writeHostIdleTimeout
            )
        )
    }
}

/// Loads `GrannyConfig` from disk with safe defaults when absent and structured errors on invalid JSON.
public enum GrannyConfigLoader {
    public static var defaultURL: URL {
        defaultURL(environment: ProcessInfo.processInfo.environment)
    }

    public static func defaultURL(environment: [String: String]) -> URL {
        GrannyPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("granny", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public static func load(from url: URL? = nil) throws -> GrannyConfig {
        let targetURL = url ?? defaultURL
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            return .default
        }

        let data: Data
        do {
            data = try Data(contentsOf: targetURL)
        } catch {
            throw GrannyError(
                code: "invalid_config",
                message: "Unable to read configuration at \(targetURL.path): \(error.localizedDescription)",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Check file permissions on \(targetURL.path) or remove the file to use defaults."
            )
        }

        let config: GrannyConfig
        do {
            config = try JSONDecoder().decode(GrannyConfig.self, from: data)
        } catch {
            throw GrannyError(
                code: "invalid_config",
                message: "Malformed JSON configuration at \(targetURL.path): \(error.localizedDescription)",
                exitCode: .usageError,
                remediation: "Fix the JSON syntax in \(targetURL.path) or remove the file to use defaults."
            )
        }
        if let timeout = config.messages.writeHostIdleTimeout,
           GrannyDurationParser.idleTimeoutSeconds(timeout) == nil {
            throw GrannyError(
                code: "invalid_config",
                message: "Invalid messages.writeHostIdleTimeout \"\(timeout)\" in \(targetURL.path).",
                exitCode: .usageError,
                remediation: "Use a duration such as 30s, 15m, 2h or 1d, or \"never\"."
            )
        }
        return config
    }
}

/// Parses config idle-timeout strings: `<n>s`, `<n>m`, `<n>h`, `<n>d`, or `"never"`.
public enum GrannyDurationParser {
    /// Parsed idle timeout; `seconds` is `nil` for `"never"`.
    public struct IdleTimeout: Sendable, Equatable {
        public let seconds: Int?
    }

    /// Returns `nil` when the value is not a valid duration or `"never"`.
    public static func idleTimeoutSeconds(_ raw: String) -> IdleTimeout? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "never" {
            return IdleTimeout(seconds: nil)
        }
        guard let unit = value.last, let multiplier = unitSeconds[unit],
              let amount = Int(value.dropLast()), amount > 0 else {
            return nil
        }
        let (product, overflow) = amount.multipliedReportingOverflow(by: multiplier)
        return overflow ? nil : IdleTimeout(seconds: product)
    }

    private static let unitSeconds: [Character: Int] = ["s": 1, "m": 60, "h": 3600, "d": 86_400]
}
