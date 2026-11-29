import Foundation

/// Persistent user configuration loaded from `~/.config/granny/config.json`.
public struct GrannyConfig: Codable, Sendable, Equatable {
    public static let `default` = GrannyConfig()

    public let direct: Bool
    public let writeHostIdleSeconds: Int

    public init(
        direct: Bool = false,
        writeHostIdleSeconds: Int = 7200
    ) {
        self.direct = direct
        self.writeHostIdleSeconds = writeHostIdleSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case direct
        case writeHostIdleSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        self.direct = try container.decodeIfPresent(Bool.self, forKey: .direct) ?? defaults.direct
        self.writeHostIdleSeconds = try container.decodeIfPresent(
            Int.self,
            forKey: .writeHostIdleSeconds
        ) ?? defaults.writeHostIdleSeconds
    }

    public func applyingOverrides(
        direct: Bool? = nil,
        writeHostIdleSeconds: Int? = nil
    ) -> GrannyConfig {
        GrannyConfig(
            direct: direct ?? self.direct,
            writeHostIdleSeconds: writeHostIdleSeconds ?? self.writeHostIdleSeconds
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

        do {
            return try JSONDecoder().decode(GrannyConfig.self, from: data)
        } catch {
            throw GrannyError(
                code: "invalid_config",
                message: "Malformed JSON configuration at \(targetURL.path): \(error.localizedDescription)",
                exitCode: .usageError,
                remediation: "Fix the JSON syntax in \(targetURL.path) or remove the file to use defaults."
            )
        }
    }
}
