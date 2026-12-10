import Foundation
import SmithCore

public enum ScreenAccessPolicy {
    public static func isWindowPermitted(
        bundleId: String?, config: CobbleScreenConfig
    ) -> Bool {
        func matches(_ entry: String) -> Bool {
            guard let bundleId else { return false }
            let bundle = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            return bundle.caseInsensitiveCompare(bundleId) == .orderedSame
        }
        return !config.excludeApps.contains(where: matches)
    }

    public static func filterWindows(
        _ windows: [ScreenWindowInfo], config: CobbleScreenConfig
    ) -> [ScreenWindowInfo] {
        windows.filter { isWindowPermitted(bundleId: $0.bundleId, config: config) }
    }

    /// The access checks a Screen Snapshot, Window Recording and Replay Buffer share before capture.
    static func permittedTarget(
        windowId: UInt32, backend: any ScreenBackend, config: CobbleScreenConfig
    ) async throws -> ScreenTarget {
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let target = try await backend.target(windowId: windowId)
        guard isWindowPermitted(bundleId: target.info.bundleId, config: config) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return target
    }
}
