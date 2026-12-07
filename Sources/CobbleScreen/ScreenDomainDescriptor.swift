import CoreGraphics
import Foundation
import SmithCore

public enum CobbleScreenDomain {
    private static let permission = "screenRecording"

    private static func granted(_ environment: any SystemEnvironment) -> Bool? {
        if environment.isLiveEnvironment { return CGPreflightScreenCaptureAccess() }
        return environment.fixturePermissionStatus(for: permission).map { $0 == "granted" }
    }

    public static let descriptor = DomainDescriptor(
        id: "screen", capabilityLevels: ["r"], allowDirect: false,
        inspectPermissions: { _, environment in
            guard let granted = granted(environment) else { return [] }
            return [DomainPermissionProbe(key: permission, status: granted ? "granted" : "not_determined",
                                          manualAuthorizeSteps: granted ? [] : [ScreenErrorTranslator.remediation])]
        },
        authorizePermissions: { _, environment in
            guard let granted = granted(environment) else { return [] }
            if !granted {
                if environment.isLiveEnvironment {
                    _ = CGRequestScreenCaptureAccess()
                } else {
                    _ = try environment.requestFixturePermission(for: permission)
                }
            }
            return [DomainAuthorizeOutcome(promptedKey: "screenRecordingPrompted", wasPrompted: !granted)]
        },
        validateConfig: { data, url in
            guard let config = try? JSONDecoder().decode(CobbleScreenConfig.self, from: data) else {
                throw SmithError(code: "invalid_config", message: "screen.excludeApps must be an array of bundle IDs.",
                                 exitCode: .usageError)
            }
            try config.validated(at: url)
        },
        makeWarmService: { _ in ScreenWarmService() },
        hostHooks: DomainHostHooks(
            onDispose: { await ($0 as? ScreenWarmService)?.dispose() },
            hasActiveBackgroundWork: { ($0 as? ScreenWarmService)?.hasActiveBackgroundWork ?? false }
        )
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}
