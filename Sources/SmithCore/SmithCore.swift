import Foundation
import PhoneNumberKit
@_exported import SmithPrimitives

enum SmithBuildMetadata {
    /// Release packaging can replace this value with the git commit SHA before building.
    static let embeddedCommit: String? = nil
}

/// Shared filesystem helpers honoring explicit process environment overrides.
public enum SmithPaths {
    public static func resolvePath(
        _ path: String, relativeTo cwd: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if path == "~" { return homeDirectoryURL(environment: environment).path }
        if path.hasPrefix("~/") {
            return homeDirectoryURL(environment: environment).appendingPathComponent(String(path.dropFirst(2))).path
        }
        return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).absoluteURL.path
    }

    public static func homeDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let rawHome = environment["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHome.isEmpty {
            return URL(fileURLWithPath: rawHome, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
}

/// Loads PhoneNumberKit metadata from packaged `.app` and CLI locations without trapping on `Bundle.module`.
enum PhoneNumberMetadataLoader {
    private static let bundleName = "PhoneNumberKit_PhoneNumberKit.bundle"

    static func makeUtility(
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> PhoneNumberUtility? {
        let roots = [
            bundle.resourceURL,
            bundle.bundleURL,
            bundle.executableURL?.deletingLastPathComponent(),
            bundle.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        ]
        for root in roots.compactMap({ $0 }) {
            let resourceURL = root.appendingPathComponent(bundleName, isDirectory: true)
            guard let resourceBundle = Bundle(url: resourceURL),
                  let metadataURL = resourceBundle.url(forResource: "PhoneNumberMetadata", withExtension: "json"),
                  let data = try? Data(contentsOf: metadataURL) else {
                continue
            }
            return PhoneNumberUtility(metadataCallback: { data })
        }
        guard allowModuleFallback else {
            return nil
        }
        return PhoneNumberUtility()
    }
}

/// Shared foundation for Cobblesmith commands and domain modules.
public enum SmithCore {
    public static let version = "0.1.0"

    public static var buildCommit: String {
        if let embedded = SmithBuildMetadata.embeddedCommit?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !embedded.isEmpty {
            return embedded
        }
        if let envCommit = ProcessInfo.processInfo.environment["COBBLE_BUILD_COMMIT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envCommit.isEmpty {
            return envCommit
        }
        return "dev"
    }

    /// Parses a raw phone number and formats it to E.164 using PhoneNumberKit.
    public static func canParseSamplePhoneNumber(
        _ rawNumber: String,
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> String? {
        guard let utility = PhoneNumberMetadataLoader.makeUtility(
            in: bundle,
            allowModuleFallback: allowModuleFallback
        ),
        let parsed = try? utility.parse(rawNumber, withRegion: "US") else {
            return nil
        }
        return utility.format(parsed, toType: .e164)
    }
}
