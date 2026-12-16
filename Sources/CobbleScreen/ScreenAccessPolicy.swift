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

    public static let minCapturableWindowDimension: Double = 50

    /// Normal app windows live at layer 0 and are at least 50x50 pt, excluding invisible menubar strips
    /// and tiny system helper surfaces from listings and `--app`/`--title` resolution.
    public static func isCapturableListingWindow(_ window: ScreenWindowInfo) -> Bool {
        window.windowLayer == 0
            && window.frame.width >= minCapturableWindowDimension
            && window.frame.height >= minCapturableWindowDimension
    }

    public static func filterWindows(
        _ windows: [ScreenWindowInfo], config: CobbleScreenConfig
    ) -> [ScreenWindowInfo] {
        windows.filter { isWindowPermitted(bundleId: $0.bundleId, config: config) && isCapturableListingWindow($0) }
    }

    /// Matches permitted, capturable windows by bundle ID or app name substring (plus optional title substring),
    /// ordered on-screen first and then offscreen.
    static func matchWindows(
        _ windows: [ScreenWindowInfo], app: String, title: String?, config: CobbleScreenConfig
    ) -> [ScreenWindowInfo] {
        let matched = filterWindows(windows, config: config).filter { window in
            let appMatches = window.bundleId?.caseInsensitiveCompare(app) == .orderedSame
                || window.appName.range(of: app, options: .caseInsensitive) != nil
            guard appMatches else { return false }
            guard let title else { return true }
            return window.title?.range(of: title, options: .caseInsensitive) != nil
        }
        return matched.filter(\.onScreen) + matched.filter { !$0.onScreen }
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

    /// Resolves a single target by window ID or `--app`/`--title`, failing with `ambiguous_target` if >1 match.
    static func permittedSingleTarget(
        query: ScreenTargetQuery, backend: any ScreenBackend, config: CobbleScreenConfig
    ) async throws -> ScreenTarget {
        switch query {
        case .windowId(let windowId):
            return try await permittedTarget(windowId: windowId, backend: backend, config: config)
        case .app(let app, let title):
            guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
            let listed = try await backend.listWindows(onScreenOnly: false)
            let matches = matchWindows(listed, app: app, title: title, config: config)
            guard !matches.isEmpty else { throw ScreenErrorTranslator.windowNotFound }
            guard matches.count == 1 else { throw ScreenErrorTranslator.ambiguousTarget(matches) }
            return try await permittedTarget(windowId: matches[0].windowId, backend: backend, config: config)
        }
    }

    /// Resolves matched windows for capture (ordered on-screen first), capped at `maxTargets`.
    static func matchedCaptureWindows(
        app: String, title: String?, maxTargets: Int, backend: any ScreenBackend, config: CobbleScreenConfig
    ) async throws -> (windows: [ScreenWindowInfo], totalMatches: Int) {
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let listed = try await backend.listWindows(onScreenOnly: false)
        let matches = matchWindows(listed, app: app, title: title, config: config)
        guard !matches.isEmpty else { throw ScreenErrorTranslator.windowNotFound }
        return (Array(matches.prefix(maxTargets)), matches.count)
    }
}
