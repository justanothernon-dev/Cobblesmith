import Foundation
import SmithCore
import Synchronization

/// Holds the Permission Host's one Replay Buffer and binds it to the caller that started it.
public actor ScreenWarmService {
    /// The unscoped owner, or one Scope Token identified by its digest.
    private enum Holder: Equatable {
        case owner
        case token(String)
    }

    private struct Session {
        let id: String
        let window: ScreenWindowInfo
        let holder: Holder
        let handle: any ScreenReplayHandle
        let startedAt: Date
        let expiresAt: Date
        var watchers: [Task<Void, Never>] = []
    }

    private let videoBackend: any ScreenVideoBackend
    private let captureBackend: any ScreenCaptureBackend
    private let homeDirectoryURL: URL
    private let now: @Sendable () -> Date
    private let activeFlag = Atomic<Bool>(false)
    private var session: Session?
    private var isStarting = false
    private var lastTermination: (holder: Holder, reason: ScreenReplayTermination)?

    public init(
        videoBackend: any ScreenVideoBackend = LiveScreenVideoBackend(),
        captureBackend: any ScreenCaptureBackend = LiveScreenCaptureBackend(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.videoBackend = videoBackend
        self.captureBackend = captureBackend
        self.homeDirectoryURL = homeDirectoryURL
        self.now = now
    }

    /// Readable without awaiting the actor, so the host's idle check never waits on capture work.
    public nonisolated var hasActiveBackgroundWork: Bool { activeFlag.load(ordering: .relaxed) }

    public func hasActiveSession() -> Bool { session != nil }

    public func start(
        windowId: UInt32, options: ScreenBufferStartOptions, config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> ScreenBufferStatus {
        try options.validate(windowId: windowId)
        try ScreenVideoGate.requireVideoOnly(audio: options.audio, scope: scope)
        guard let holder = holder(of: scope) else {
            throw SmithError(code: "scope_denied", message: "This Scope Token cannot own a Replay Buffer.",
                             exitCode: .permissionOrGuardBlocked)
        }
        if let session { throw Self.alreadyActive(ownedByCaller: canUse(session.holder, scope)) }
        guard !isStarting else { throw Self.alreadyActive(ownedByCaller: false) }
        // The actor is re-entrant across the awaits below; hold the single slot while the stream starts.
        isStarting = true
        defer { isStarting = false }
        let window = try await ScreenVideoGate.permittedWindow(windowId, backend: captureBackend, config: config,
                                                               scope: scope)
        let handle = try await videoBackend.startReplaySession(windowId: windowId, options: options)
        let startedAt = now()
        var started = Session(
            id: UUID().uuidString, window: window, holder: holder, handle: handle, startedAt: startedAt,
            expiresAt: startedAt.addingTimeInterval(TimeInterval(options.lifetimeSeconds))
        )
        let id = started.id
        started.watchers = [
            Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(options.lifetimeSeconds))) != nil else { return }
                await self?.end(id, reason: .expired)
            },
            Task { [weak self] in
                guard let reason = await handle.unexpectedTermination() else { return }
                await self?.end(id, reason: reason)
            }
        ]
        session = started
        lastTermination = nil
        activeFlag.store(true, ordering: .relaxed)
        return Self.status(of: started)
    }

    /// The caller's active buffer, or only `lastTerminationReason` when its last buffer ended by itself.
    public func status(scope: ScreenScopeContext) -> ScreenBufferStatus? {
        if let session, canUse(session.holder, scope) { return Self.status(of: session) }
        guard let lastTermination, canUse(lastTermination.holder, scope) else { return nil }
        return ScreenBufferStatus(
            sessionId: nil, windowId: nil, appName: nil, bundleId: nil, audio: nil, maxClipSeconds: nil,
            startedAt: nil, expiresAt: nil, lastTerminationReason: lastTermination.reason.rawValue
        )
    }

    // Preserve the approved public Replay Buffer signature.
    // swiftlint:disable:next function_parameter_count
    public func exportClip(
        outPath: String, seconds: Double, sessionId: String?, overwrite: Bool,
        config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> ScreenRecordingReceipt {
        try ScreenVideoValidation.export(seconds: seconds, out: outPath)
        let session = try ownedSession(sessionId, scope: scope)
        let window = session.window
        // An exclusion added while the buffer runs still applies to footage that has not left the host.
        guard ScreenAccessPolicy.isWindowPermitted(bundleId: window.bundleId, config: config, scope: scope) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        let handle = session.handle
        let published = try await ScreenVideoPublisher.publish(
            outPath: outPath, format: .mp4, overwrite: overwrite, homeDirectoryURL: homeDirectoryURL
        ) { temp in
            try await handle.exportClip(to: temp, durationSeconds: seconds)
        }
        return ScreenRecordingReceipt(
            path: published.url.path, format: .mp4, durationSeconds: published.durationSeconds,
            bytes: published.bytes, audio: nil, windowId: window.windowId, appName: window.appName,
            bundleId: window.bundleId, sessionId: session.id
        )
    }

    public func stop(sessionId: String?, scope: ScreenScopeContext) async throws -> ScreenBufferStopReceipt {
        // Without --session, a caller with nothing to stop learns nothing about other callers' buffers.
        guard sessionId != nil || session.map({ canUse($0.holder, scope) }) == true else {
            return ScreenBufferStopReceipt(stopped: true, wasRunning: false)
        }
        let owned = try ownedSession(sessionId, scope: scope)
        await end(owned.id, reason: nil)
        return ScreenBufferStopReceipt(stopped: true, wasRunning: true)
    }

    public func dispose() async {
        guard let session else { return }
        await end(session.id, reason: nil)
    }

    /// Releases the stream once; a reason records that the buffer ended without `buffer stop`.
    private func end(_ id: String, reason: ScreenReplayTermination?) async {
        guard let ending = session, ending.id == id else { return }
        session = nil
        activeFlag.store(false, ordering: .relaxed)
        if let reason { lastTermination = (ending.holder, reason) }
        for watcher in ending.watchers { watcher.cancel() }
        await ending.handle.stop()
    }

    private func ownedSession(_ sessionId: String?, scope: ScreenScopeContext) throws -> Session {
        guard let session, canUse(session.holder, scope),
              sessionId.map({ $0.caseInsensitiveCompare(session.id) == .orderedSame }) ?? true else {
            throw SmithError(code: "buffer_not_active", message: "No matching Replay Buffer is active.",
                             exitCode: .notFound, remediation: "Start one with cobble screen buffer start.")
        }
        return session
    }

    private func holder(of scope: ScreenScopeContext) -> Holder? {
        scope.isOwner ? .owner : scope.ownerTokenDigest.map(Holder.token)
    }

    /// The owner reaches every buffer; a Scope Token reaches only the one it started.
    private func canUse(_ holder: Holder, _ scope: ScreenScopeContext) -> Bool {
        guard let caller = self.holder(of: scope) else { return false }
        return caller == .owner || caller == holder
    }

    private static func status(of session: Session) -> ScreenBufferStatus {
        ScreenBufferStatus(
            sessionId: session.id, windowId: session.window.windowId, appName: session.window.appName,
            bundleId: session.window.bundleId, audio: nil, maxClipSeconds: ScreenVideoValidation.maxClipSeconds,
            startedAt: session.startedAt, expiresAt: session.expiresAt, lastTerminationReason: nil
        )
    }

    private static func alreadyActive(ownedByCaller: Bool) -> SmithError {
        // Another caller's buffer is reported without its target or session.
        SmithError(
            code: "buffer_already_active",
            message: ownedByCaller ? "A Replay Buffer is already active." : "The Replay Buffer is busy.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: ownedByCaller ? "Run cobble screen buffer stop before starting another." : nil
        )
    }
}
