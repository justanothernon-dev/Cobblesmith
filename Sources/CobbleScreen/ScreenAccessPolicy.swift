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
}
