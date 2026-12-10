import Foundation
import SmithCore
import Synchronization

/// Holds the Permission Host's one Replay Buffer.
public actor ScreenWarmService {
    private struct Session {
        let id: String
        let window: ScreenWindowInfo
        let handle: any ScreenReplayHandle
        let startedAt: Date
        let expiresAt: Date
        var watchers: [Task<Void, Never>] = []
    }

    private enum Slot {
        case idle
        case starting
        case active(Session)
        case stopping(id: String)
    }

    private let videoBackend: any ScreenVideoBackend
    private let captureBackend: any ScreenCaptureBackend
    private let homeDirectoryURL: URL
    private let now: @Sendable () -> Date
    private let activeFlag = Atomic<Bool>(false)
    private var slot: Slot = .idle
    private var lastTermination: ScreenReplayTermination?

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

    public func hasActiveSession() -> Bool {
        if case .active = slot { return true }
        return false
    }

    public func start(
        windowId: UInt32, options: ScreenBufferStartOptions, config: CobbleScreenConfig
    ) async throws -> ScreenBufferStatus {
        try options.validate(windowId: windowId)
        try ScreenVideoGate.requireVideoOnly(audio: options.audio)
        switch slot {
        case .active:
            throw Self.alreadyActive(ownedByCaller: true)
        case .starting, .stopping:
            throw Self.alreadyActive(ownedByCaller: false)
        case .idle:
            break
        }
        // Hold the single slot across awaits so no second stream starts while this one opens.
        slot = .starting
        var installed = false
        defer { if !installed, case .starting = slot { slot = .idle } }
        let target = try await ScreenVideoGate.permittedTarget(windowId, backend: captureBackend, config: config)
        let handle: any ScreenReplayHandle
        if let liveWindow = target.nativeWindow, let liveVideo = videoBackend as? LiveScreenVideoBackend {
            handle = try await liveVideo.startReplaySession(nativeWindow: liveWindow, options: options)
        } else {
            handle = try await videoBackend.startReplaySession(windowId: windowId, options: options)
        }
        if Task.isCancelled {
            await handle.stop()
            throw CancellationError()
        }
        let startedAt = now()
        var started = Session(
            id: UUID().uuidString, window: target.info, handle: handle, startedAt: startedAt,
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
        slot = .active(started)
        installed = true
        lastTermination = nil
        activeFlag.store(true, ordering: .relaxed)
        return Self.status(of: started)
    }

    /// The active buffer, or only `lastTerminationReason` when the last buffer ended by itself.
    public func status() -> ScreenBufferStatus? {
        if case .active(let session) = slot { return Self.status(of: session) }
        guard let lastTermination else { return nil }
        return ScreenBufferStatus(
            sessionId: nil, windowId: nil, appName: nil, bundleId: nil, audio: nil, maxClipSeconds: nil,
            startedAt: nil, expiresAt: nil, lastTerminationReason: lastTermination.rawValue
        )
    }

    public func exportClip(
        outPath: String, seconds: Double, sessionId: String?, overwrite: Bool,
        config: CobbleScreenConfig
    ) async throws -> ScreenRecordingReceipt {
        try ScreenVideoValidation.export(seconds: seconds, out: outPath)
        let session = try activeSession(sessionId)
        let window = session.window
        // An exclusion added while the buffer runs still applies to footage that has not left the host.
        guard ScreenAccessPolicy.isWindowPermitted(bundleId: window.bundleId, config: config) else {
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

    public func stop(sessionId: String?) async throws -> ScreenBufferStopReceipt {
        let hasActive: Bool
        if case .active = slot { hasActive = true } else { hasActive = false }
        guard sessionId != nil || hasActive else {
            return ScreenBufferStopReceipt(stopped: true, wasRunning: false)
        }
        let active = try activeSession(sessionId)
        await end(active.id, reason: nil)
        return ScreenBufferStopReceipt(stopped: true, wasRunning: true)
    }

    package func stopIfMatching(_ id: String) async {
        await end(id, reason: nil)
    }

    public func dispose() async {
        guard case .active(let session) = slot else { return }
        await end(session.id, reason: nil)
    }

    /// Releases the stream once while holding the slot until teardown finishes.
    private func end(_ id: String, reason: ScreenReplayTermination?) async {
        guard case .active(let ending) = slot, ending.id == id else { return }
        slot = .stopping(id: id)
        if let reason { lastTermination = reason }
        for watcher in ending.watchers { watcher.cancel() }
        // Run teardown outside any watcher task that triggered end(_:reason:) and was just canceled above.
        await Task { await ending.handle.stop() }.value
        if case .stopping(let stoppingId) = slot, stoppingId == id {
            slot = .idle
            activeFlag.store(false, ordering: .relaxed)
        }
    }

    private func activeSession(_ sessionId: String?) throws -> Session {
        guard case .active(let session) = slot,
              sessionId.map({ $0.caseInsensitiveCompare(session.id) == .orderedSame }) ?? true else {
            throw SmithError(code: "buffer_not_active", message: "No matching Replay Buffer is active.",
                             exitCode: .notFound, remediation: "Start one with cobble screen buffer start.")
        }
        return session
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
