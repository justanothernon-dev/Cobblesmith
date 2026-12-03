import Foundation
@_exported import SmithIdentity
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

    /// Temporary compatibility shim delegating to `SmithIdentity`; removed in the contract slice.
    public static func canParseSamplePhoneNumber(
        _ rawNumber: String,
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> String? {
        SmithIdentity.canParseSamplePhoneNumber(
            rawNumber,
            in: bundle,
            allowModuleFallback: allowModuleFallback
        )
    }
}
