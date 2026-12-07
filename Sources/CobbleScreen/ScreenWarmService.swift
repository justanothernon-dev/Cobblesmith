import Foundation
import SmithCore

public actor ScreenWarmService {
    private static let unimplemented = SmithError(
        code: "screen_replay_unimplemented", message: "Replay Buffer is not implemented in this acceptance scaffold."
    )

    public init(
        videoBackend: any ScreenVideoBackend,
        captureBackend: any ScreenCaptureBackend = LiveScreenCaptureBackend(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {}

    public func hasActiveSession() -> Bool { false }

    public func start(
        windowId: UInt32, options: ScreenBufferStartOptions, config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> ScreenBufferStatus {
        throw Self.unimplemented
    }

    public func status(scope: ScreenScopeContext) -> ScreenBufferStatus? { nil }

    // Preserve the approved public Replay Buffer signature.
    // swiftlint:disable:next function_parameter_count
    public func exportClip(
        outPath: String, seconds: Double, sessionId: String?, overwrite: Bool,
        config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> ScreenRecordingReceipt {
        throw Self.unimplemented
    }

    public func stop(sessionId: String?, scope: ScreenScopeContext) async throws -> ScreenBufferStopReceipt {
        throw Self.unimplemented
    }

    public func dispose() async {}
}
