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

    private let backend: any ScreenBackend
    private let homeDirectoryURL: URL
    private let temporaryDirectoryURL: URL
    private let now: @Sendable () -> Date
    private let activeFlag = Atomic<Bool>(false)
    private var slot: Slot = .idle
    private var lastTermination: ScreenReplayTermination?

    public init(
        backend: any ScreenBackend = LiveScreenBackend(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.backend = backend
        self.homeDirectoryURL = homeDirectoryURL
        self.temporaryDirectoryURL = temporaryDirectoryURL
        self.now = now
    }

    /// Readable without awaiting the actor, so the host's idle check never waits on capture work.
    public nonisolated var hasActiveBackgroundWork: Bool { activeFlag.load(ordering: .relaxed) }

    public func start(
        target query: ScreenTargetQuery, options: ScreenBufferStartOptions, config: CobbleScreenConfig
    ) async throws -> ScreenBufferStatus {
        try options.validate(target: query)
        guard case .idle = slot else { throw Self.alreadyActive }
        // Hold the single slot across awaits so no second stream starts while this one opens.
        slot = .starting
        var installed = false
        defer { if !installed, case .starting = slot { slot = .idle } }
        let target = try await ScreenAccessPolicy.permittedSingleTarget(query: query, backend: backend, config: config)
        let handle = try await target.startReplay(options)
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
            sessionId: nil, windowId: nil, appName: nil, bundleId: nil, maxClipSeconds: nil,
            startedAt: nil, expiresAt: nil, lastTerminationReason: lastTermination.rawValue
        )
    }

    public func exportClip(
        outPath: String?, seconds: Double, sessionId: String?, stopAfterExport: Bool = false, overwrite: Bool,
        config: CobbleScreenConfig
    ) async throws -> ScreenRecordingReceipt {
        try ScreenVideoValidation.export(seconds: seconds, out: outPath)
        let session = try activeSession(sessionId)
        let window = session.window
        // An exclusion added while the buffer runs still applies to footage that has not left the host.
        guard ScreenAccessPolicy.isWindowPermitted(bundleId: window.bundleId, config: config) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        let resolvedOutPath: String
        if let outPath {
            resolvedOutPath = outPath
        } else {
            let directory = try ScreenOutputPaths.defaultDirectory(
                temporaryDirectoryURL: temporaryDirectoryURL, homeDirectoryURL: homeDirectoryURL
            )
            let filename = ScreenOutputPaths.replayFilename(now: now())
            resolvedOutPath = directory.appendingPathComponent(filename).path
        }
        let handle = session.handle
        let published = try await ScreenVideoPublisher.publish(
            outPath: resolvedOutPath, format: .mp4, overwrite: overwrite, homeDirectoryURL: homeDirectoryURL
        ) { temp in
            try await handle.exportClip(to: temp, durationSeconds: seconds)
        }
        if stopAfterExport {
            await end(session.id, reason: nil)
        }
        return ScreenRecordingReceipt(
            path: published.url.path, format: .mp4,
            durationSeconds: ScreenVideoDuration.rounded(published.durationSeconds),
            bytes: published.bytes, windowId: window.windowId, appName: window.appName,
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
            bundleId: session.window.bundleId, maxClipSeconds: ScreenVideoValidation.maxClipSeconds,
            startedAt: session.startedAt, expiresAt: session.expiresAt, lastTerminationReason: nil
        )
    }

    private static let alreadyActive = SmithError(
        code: "buffer_already_active", message: "A Replay Buffer is already active.",
        exitCode: .runtimeOrUncertainFailure,
        remediation: "Run cobble screen buffer stop before starting another."
    )
}
