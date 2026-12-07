@testable import CobbleScreen
import CoreGraphics
import Foundation
import SmithCore
import Testing

@Suite("Screen Replay Buffer hardening")
struct ScreenVideoHardeningTests {
    @Test("S-08 replay slot and background flag stay busy until teardown finishes")
    func replaySlotHoldsThroughTeardown() async throws {
        let stopEntered = AsyncStream<Void>.makeStream()
        let releaseStop = AsyncStream<Void>.makeStream()
        let handle = SuspendingReplayHandle(onStopEntered: { stopEntered.continuation.finish() },
                                            releaseStop: releaseStop.stream)
        let service = ScreenWarmService(videoBackend: HardeningVideo(handle: handle),
                                        captureBackend: HardeningCapture())
        let options = makeOptions()
        let started = try await service.start(windowId: 21, options: options, config: .default, scope: owner)
        let session = try #require(started.sessionId)
        let stopTask = Task { try await service.stop(sessionId: session, scope: owner) }
        for await _ in stopEntered.stream {}

        #expect(service.hasActiveBackgroundWork)
        let busyError = await #expect(throws: SmithError.self) {
            _ = try await service.start(windowId: 21, options: options, config: .default, scope: owner)
        }
        #expect(busyError?.code == "buffer_already_active")

        releaseStop.continuation.finish()
        let receipt = try await stopTask.value
        #expect(receipt.wasRunning)
        #expect(!service.hasActiveBackgroundWork)

        let restarted = try await service.start(windowId: 21, options: options, config: .default, scope: owner)
        #expect(restarted.sessionId != nil)
        await service.dispose()
    }

    @Test("S-08 unexpected stream stop records lastTerminationReason for the starting caller only")
    func unexpectedTerminationVisibleOnlyToOwner() async throws {
        let terminate = AsyncStream<ScreenReplayTermination>.makeStream()
        let handle = TerminatingReplayHandle(terminations: terminate.stream)
        let service = ScreenWarmService(videoBackend: HardeningVideo(handle: handle),
                                        captureBackend: HardeningCapture())
        let first = ScreenScopeContext(scopeRule: ScopeDomainRule(level: "r"), ownerTokenDigest: "token-1")
        let second = ScreenScopeContext(scopeRule: ScopeDomainRule(level: "r"), ownerTokenDigest: "token-2")
        _ = try await service.start(windowId: 21, options: makeOptions(), config: .default, scope: first)

        terminate.continuation.yield(.windowClosed)
        terminate.continuation.finish()
        for _ in 0..<40 where service.hasActiveBackgroundWork {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(!service.hasActiveBackgroundWork)
        let firstStatus = await service.status(scope: first)
        #expect(firstStatus?.sessionId == nil)
        #expect(firstStatus?.lastTerminationReason == "window_closed")
        #expect(await service.status(scope: second) == nil)
        #expect(await service.status(scope: owner)?.lastTerminationReason == "window_closed")
    }

    @Test("S-08 stopIfMatching releases only the matching session ID")
    func stopIfMatchingTargetsExactSession() async throws {
        let handle = TerminatingReplayHandle(terminations: AsyncStream { $0.finish() })
        let service = ScreenWarmService(videoBackend: HardeningVideo(handle: handle),
                                        captureBackend: HardeningCapture())
        let started = try await service.start(windowId: 21, options: makeOptions(), config: .default, scope: owner)
        let session = try #require(started.sessionId)
        await service.stopIfMatching("non-matching-session")
        #expect(await service.hasActiveSession())
        await service.stopIfMatching(session)
        #expect(!(await service.hasActiveSession()))
        #expect(!service.hasActiveBackgroundWork)
    }

    private let owner = ScreenScopeContext(scopeRule: nil, ownerTokenDigest: nil)

    private func makeOptions() -> ScreenBufferStartOptions {
        ScreenBufferStartOptions(
            fps: 30, maxDimension: 1920, audio: false, lifetimeSeconds: 300,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )
    }
}

private struct HardeningCapture: ScreenCaptureBackend {
    func preflightAccess() -> Bool { true }
    func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot {
        ScreenShareableSnapshot(windows: [
            ScreenWindowInfo(windowId: 21, appName: "Demo", bundleId: "org.example.demo", pid: 901, title: "Demo",
                             frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: true, displayId: 1,
                             windowLayer: 0, active: true)
        ], displays: [])
    }
    func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage {
        throw CocoaError(.featureUnsupported)
    }
}

private actor HardeningVideo: ScreenVideoBackend {
    private let handle: any ScreenReplayHandle
    init(handle: any ScreenReplayHandle) { self.handle = handle }
    func recordWindow(windowId: UInt32, options: ScreenRecordOptions, tempURL: URL) async throws
        -> ScreenRecordingMetrics {
        ScreenRecordingMetrics(durationSeconds: 1, bytes: 1)
    }
    func startReplaySession(windowId: UInt32, options: ScreenBufferStartOptions) async throws
        -> any ScreenReplayHandle {
        handle
    }
}

private actor SuspendingReplayHandle: ScreenReplayHandle {
    private let onStopEntered: @Sendable () -> Void
    private let releaseStop: AsyncStream<Void>
    init(onStopEntered: @escaping @Sendable () -> Void, releaseStop: AsyncStream<Void>) {
        self.onStopEntered = onStopEntered
        self.releaseStop = releaseStop
    }
    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics {
        ScreenRecordingMetrics(durationSeconds: 1, bytes: 1)
    }
    func stop() async {
        onStopEntered()
        for await _ in releaseStop {}
    }
}

private actor TerminatingReplayHandle: ScreenReplayHandle {
    private let terminations: AsyncStream<ScreenReplayTermination>
    init(terminations: AsyncStream<ScreenReplayTermination>) { self.terminations = terminations }
    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics {
        ScreenRecordingMetrics(durationSeconds: 1, bytes: 1)
    }
    func stop() async {}
    func unexpectedTermination() async -> ScreenReplayTermination? {
        for await reason in terminations { return reason }
        return nil
    }
}
