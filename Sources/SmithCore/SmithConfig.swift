import Foundation

/// Persistent user configuration loaded from `~/.config/cobble/config.json`.
/// Every top-level key outside the host's own settings belongs to the registered domain of that name.
public struct SmithConfig: Codable, Sendable, Equatable {
    public static let `default` = SmithConfig()

    public let hostIdleTimeout: String?
    public let direct: Bool
    public let writeHostIdleSeconds: Int
    public let domainConfigs: [String: Data]
    /// An idle timeout a registered domain's section still carries, set by `SmithConfigLoader`.
    public let domainHostIdleTimeout: String?

    public init(
        direct: Bool = false,
        hostIdleTimeout: String? = nil,
        writeHostIdleSeconds: Int = 7200,
        domainConfigs: [String: Data] = [:],
        domainHostIdleTimeout: String? = nil
    ) {
        self.hostIdleTimeout = hostIdleTimeout
        self.direct = direct
        self.writeHostIdleSeconds = writeHostIdleSeconds
        self.domainConfigs = domainConfigs
        self.domainHostIdleTimeout = domainHostIdleTimeout
    }

    public func domainConfig<T: Decodable>(_ type: T.Type, for id: String) -> T? {
        guard let data = domainConfigs[id] else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// A copy whose section for one domain is replaced by `value`.
    public func settingDomainConfig(_ value: some Encodable, for id: String) -> SmithConfig {
        var configs = domainConfigs
        configs[id] = try? JSONEncoder().encode(value)
        return SmithConfig(
            direct: direct, hostIdleTimeout: hostIdleTimeout, writeHostIdleSeconds: writeHostIdleSeconds,
            domainConfigs: configs, domainHostIdleTimeout: domainHostIdleTimeout
        )
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case hostIdleTimeout, direct, writeHostIdleSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        hostIdleTimeout = try container.decodeIfPresent(String.self, forKey: .hostIdleTimeout)
        self.direct = try container.decodeIfPresent(Bool.self, forKey: .direct) ?? defaults.direct
        self.writeHostIdleSeconds = try container.decodeIfPresent(
            Int.self,
            forKey: .writeHostIdleSeconds
        ) ?? defaults.writeHostIdleSeconds
        self.domainHostIdleTimeout = nil

        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        var extras: [String: Data] = [:]
        let encoder = JSONEncoder()
        for key in dynamic.allKeys where !known.contains(key.stringValue) {
            if let value = try? dynamic.decode(JSONValue.self, forKey: key),
               let encoded = try? encoder.encode(value) {
                extras[key.stringValue] = encoded
            }
        }
        self.domainConfigs = extras
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(hostIdleTimeout, forKey: .hostIdleTimeout)
        try container.encode(direct, forKey: .direct)
        try container.encode(writeHostIdleSeconds, forKey: .writeHostIdleSeconds)

        var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
        let decoder = JSONDecoder()
        for key in domainConfigs.keys.sorted() {
            if let data = domainConfigs[key],
               let value = try? decoder.decode(JSONValue.self, from: data) {
                try dynamic.encode(value, forKey: DynamicCodingKey(key))
            }
        }
    }

    /// Resolves the effective host idle time in seconds (`nil` for `"never"`): `hostIdleTimeout`, then a
    /// registered domain's own idle timeout, then `writeHostIdleSeconds`. `SmithConfigLoader.load` rejects
    /// unparseable values before they reach here.
    public var resolvedHostIdleSeconds: Int? {
        SmithDurationParser.seconds(
            hostIdleTimeout,
            fallback: SmithDurationParser.seconds(domainHostIdleTimeout, fallback: writeHostIdleSeconds)
        )
    }

    public func applyingOverrides(direct: Bool? = nil, writeHostIdleSeconds: Int? = nil) -> SmithConfig {
        SmithConfig(
            direct: direct ?? self.direct,
            hostIdleTimeout: hostIdleTimeout,
            writeHostIdleSeconds: writeHostIdleSeconds ?? self.writeHostIdleSeconds,
            domainConfigs: domainConfigs,
            domainHostIdleTimeout: domainHostIdleTimeout
        )
    }
}

/// Loads `SmithConfig` from disk with safe defaults when absent and structured errors on invalid JSON.
public enum SmithConfigLoader {
    public static var defaultURL: URL {
        defaultURL(environment: ProcessInfo.processInfo.environment)
    }

    public static func defaultURL(environment: [String: String]) -> URL {
        SmithPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("cobble", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public static func load(from url: URL? = nil, registry: DomainRegistry = .shared) throws -> SmithConfig {
        let targetURL = url ?? defaultURL
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            return .default
        }

        let data: Data
        do {
            data = try Data(contentsOf: targetURL)
        } catch {
            throw SmithError(
                code: "invalid_config",
                message: "Unable to read configuration at \(targetURL.path): \(error.localizedDescription)",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Check file permissions on \(targetURL.path) or remove the file to use defaults."
            )
        }

        let decoded: SmithConfig
        do {
            decoded = try JSONDecoder().decode(SmithConfig.self, from: data)
        } catch {
            throw SmithError.malformedConfig(at: targetURL, underlying: error)
        }
        guard decoded.writeHostIdleSeconds >= 0 else {
            throw SmithError(code: "invalid_config", message: "writeHostIdleSeconds must be nonnegative.",
                              exitCode: .usageError)
        }
        try SmithDurationParser.validate(decoded.hostIdleTimeout, key: "hostIdleTimeout", at: targetURL)
        let domainIdle = try validateRegisteredDomains(data: data, url: targetURL, registry: registry)
        return SmithConfig(
            direct: decoded.direct, hostIdleTimeout: decoded.hostIdleTimeout,
            writeHostIdleSeconds: decoded.writeHostIdleSeconds, domainConfigs: decoded.domainConfigs,
            domainHostIdleTimeout: domainIdle
        )
    }

    /// Runs each registered domain's own validation on its section and returns the first idle timeout one supplies.
    private static func validateRegisteredDomains(data: Data, url: URL, registry: DomainRegistry) throws -> String? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var hostIdleTimeout: String?
        for descriptor in registry.allDescriptors() {
            // An explicit `null` section means the same as leaving it out.
            guard let domainObject = root[descriptor.id], !(domainObject is NSNull) else { continue }
            let domainData = try JSONSerialization.data(
                withJSONObject: domainObject,
                options: [.fragmentsAllowed, .sortedKeys]
            )
            try descriptor.validateConfig?(domainData, url)
            hostIdleTimeout = hostIdleTimeout ?? descriptor.hostIdleTimeout?(domainData)
        }
        return hostIdleTimeout
    }
}

public extension SmithError {
    /// The config file, or one domain's section of it, does not decode into its settings.
    static func malformedConfig(at url: URL, underlying error: any Error) -> SmithError {
        SmithError(
            code: "invalid_config",
            message: "Malformed JSON configuration at \(url.path): \(error.localizedDescription)",
            exitCode: .usageError,
            remediation: "Fix the JSON syntax in \(url.path) or remove the file to use defaults."
        )
    }
}

/// Parses config idle-timeout strings: `<n>s`, `<n>m`, `<n>h`, `<n>d`, or `"never"`.
public enum SmithDurationParser {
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
              value.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
              let amount = Int(value.dropLast()) else {
            return nil
        }
        let (product, overflow) = amount.multipliedReportingOverflow(by: multiplier)
        return overflow ? nil : IdleTimeout(seconds: product)
    }

    /// Seconds for a config duration, or `fallback` when the value is unset or unparseable.
    public static func seconds(_ raw: String?, fallback: @autoclosure () -> Int?) -> Int? {
        guard let raw, let parsed = idleTimeoutSeconds(raw) else { return fallback() }
        return parsed.seconds
    }

    /// Throws `invalid_config` naming `key` when a set value is not a duration or `"never"`.
    public static func validate(_ raw: String?, key: String, at url: URL) throws {
        guard let raw, idleTimeoutSeconds(raw) == nil else { return }
        throw SmithError(
            code: "invalid_config",
            message: "Invalid \(key) \"\(raw)\" in \(url.path).",
            exitCode: .usageError,
            remediation: "Use a duration such as 30s, 15m, 2h or 1d, or \"never\"."
        )
    }

    private static let unitSeconds: [Character: Int] = ["s": 1, "m": 60, "h": 3600, "d": 86_400]
}
