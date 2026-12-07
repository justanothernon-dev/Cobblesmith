import Foundation
import SmithCore

public struct ScreenScopeContext: Sendable, Equatable {
    public let scopeRule: ScopeDomainRule?
    public let ownerTokenDigest: String?
    public var isOwner: Bool { scopeRule == nil }

    package init(scopeRule: ScopeDomainRule?, ownerTokenDigest: String?) {
        self.scopeRule = scopeRule
        self.ownerTokenDigest = ownerTokenDigest
    }
}

public enum ScreenAccessPolicy {
    public static func isWindowPermitted(
        bundleId: String?, config: CobbleScreenConfig, scope: ScreenScopeContext
    ) -> Bool {
        func matches(_ entry: String) -> Bool {
            guard let bundleId else { return false }
            let bundle = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            return bundle.caseInsensitiveCompare(bundleId) == .orderedSame
        }
        guard !config.excludeApps.contains(where: matches) else { return false }
        guard let allowed = scope.scopeRule?.accounts, !allowed.isEmpty else { return true }
        return allowed.contains(where: matches)
    }

    public static func filterWindows(
        _ windows: [ScreenWindowInfo], config: CobbleScreenConfig, scope: ScreenScopeContext
    ) -> [ScreenWindowInfo] {
        windows.filter { isWindowPermitted(bundleId: $0.bundleId, config: config, scope: scope) }
    }
}
