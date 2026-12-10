@testable import CobbleScreen
import CoreGraphics
import Foundation
import SmithCore
import Testing

@Suite("Screen capture and Replay Buffer hardening")
struct ScreenVideoHardeningTests {
    @Test("S-08 replay slot and background flag stay busy until teardown finishes")
    func replaySlotHoldsThroughTeardown() async throws {
        let stopEntered = AsyncStream<Void>.makeStream()
        let releaseStop = AsyncStream<Void>.makeStream()
        let handle = SuspendingReplayHandle(onStopEntered: { stopEntered.continuation.finish() },
                                            releaseStop: releaseStop.stream)
        let service = ScreenWarmService(backend: HardeningBackend(handle: handle))
        let options = makeOptions()
        let started = try await service.start(windowId: 21, options: options, config: .default)
        let session = try #require(started.sessionId)
        let stopTask = Task { try await service.stop(sessionId: session) }
        for await _ in stopEntered.stream {}

        #expect(service.hasActiveBackgroundWork)
        let busyError = await #expect(throws: SmithError.self) {
            _ = try await service.start(windowId: 21, options: options, config: .default)
        }
        #expect(busyError?.code == "buffer_already_active")

        releaseStop.continuation.finish()
        let receipt = try await stopTask.value
        #expect(receipt.wasRunning)
        #expect(!service.hasActiveBackgroundWork)

        let restarted = try await service.start(windowId: 21, options: options, config: .default)
        #expect(restarted.sessionId != nil)
        await service.dispose()
    }

    @Test("S-08 unexpected stream stop records lastTerminationReason")
    func unexpectedTerminationRecordsReason() async throws {
        let terminate = AsyncStream<ScreenReplayTermination>.makeStream()
        let handle = TerminatingReplayHandle(terminations: terminate.stream)
        let service = ScreenWarmService(backend: HardeningBackend(handle: handle))
        _ = try await service.start(windowId: 21, options: makeOptions(), config: .default)

        terminate.continuation.yield(.windowClosed)
        terminate.continuation.finish()
        for _ in 0..<40 where service.hasActiveBackgroundWork {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(!service.hasActiveBackgroundWork)
        let status = await service.status()
        #expect(status?.sessionId == nil)
        #expect(status?.lastTerminationReason == "window_closed")
    }

    @Test("S-08 stopIfMatching releases only the matching session ID")
    func stopIfMatchingTargetsExactSession() async throws {
        let handle = TerminatingReplayHandle(terminations: AsyncStream { $0.finish() })
        let service = ScreenWarmService(backend: HardeningBackend(handle: handle))
        let started = try await service.start(windowId: 21, options: makeOptions(), config: .default)
        let session = try #require(started.sessionId)
        await service.stopIfMatching("non-matching-session")
        #expect(await service.status()?.sessionId == session)
        await service.stopIfMatching(session)
        #expect(await service.status() == nil)
        #expect(!service.hasActiveBackgroundWork)
    }

    @Test("MCSM-15 output size follows pixel density, the cap and even video dimensions", arguments: geometryCases)
    func outputSize(_ test: GeometryCase) {
        let size = ScreenCaptureGeometry.outputSize(
            sourceSize: CGSize(width: test.width, height: test.height), pixelScale: test.scale,
            maxDimension: test.cap, evenAlign: test.even
        )
        #expect(size.width == test.expectedWidth)
        #expect(size.height == test.expectedHeight)
    }

    struct GeometryCase: Sendable {
        let width: Double, height: Double, scale: Double
        let cap: Int
        let even: Bool
        let expectedWidth: Int, expectedHeight: Int
    }

    static let geometryCases = [
        // Retina window under the cap keeps native pixels.
        GeometryCase(width: 640, height: 360, scale: 2, cap: 2048, even: false,
                     expectedWidth: 1280, expectedHeight: 720),
        // A tall crop is capped on its longest side.
        GeometryCase(width: 300, height: 900, scale: 2, cap: 600, even: false,
                     expectedWidth: 200, expectedHeight: 600),
        // A pixel scale below one never shrinks the source.
        GeometryCase(width: 101, height: 51, scale: 0, cap: 2048, even: false,
                     expectedWidth: 101, expectedHeight: 51),
        // Video rounds odd sides down to even.
        GeometryCase(width: 101, height: 51, scale: 1, cap: 1920, even: true,
                     expectedWidth: 100, expectedHeight: 50),
        // An odd cap never rounds upward past itself.
        GeometryCase(width: 1000, height: 500, scale: 2, cap: 257, even: true,
                     expectedWidth: 256, expectedHeight: 128),
        GeometryCase(width: 4000, height: 1, scale: 1, cap: 256, even: false,
                     expectedWidth: 256, expectedHeight: 1)
    ]

    @Test("MCSM-17 a post-preflight timeout is a retry-safe capture failure, not a permission error")
    func timeoutIsNotConsent() async {
        let error = await #expect(throws: SmithError.self) {
            try await ScreenNativeWindowLookup.bounded(seconds: 0, timeout: ScreenErrorTranslator.captureTimedOut) {
                try await Task.sleep(for: .seconds(5))
            }
        }
        #expect(error?.code == "capture_failed")
        #expect(error?.message == "ScreenCaptureKit did not respond in time.")
        #expect(error?.exitCode == .runtimeOrUncertainFailure)
        #expect(error?.payload.retrySafe == true)
        #expect(error?.payload.missingPermission == nil)
    }

    private func makeOptions() -> ScreenBufferStartOptions {
        ScreenBufferStartOptions(
            fps: 30, maxDimension: 1920, lifetimeSeconds: 300,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )
    }
}

private struct HardeningBackend: ScreenBackend {
    let handle: any ScreenReplayHandle

    func preflightAccess() -> Bool { true }

    func listWindows(onScreenOnly: Bool) async throws -> [ScreenWindowInfo] { [window] }

    func target(windowId: UInt32) async throws -> ScreenTarget {
        ScreenTarget(
            info: window,
            capture: { _ in throw CocoaError(.featureUnsupported) },
            record: { _, _ in ScreenRecordingMetrics(durationSeconds: 1) },
            startReplay: { _ in handle }
        )
    }

    private var window: ScreenWindowInfo {
        ScreenWindowInfo(windowId: 21, appName: "Demo", bundleId: "org.example.demo", pid: 901, title: "Demo",
                         frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: true,
                         windowLayer: 0, active: true)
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
        ScreenRecordingMetrics(durationSeconds: 1)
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
        ScreenRecordingMetrics(durationSeconds: 1)
    }
    func stop() async {}
    func unexpectedTermination() async -> ScreenReplayTermination? {
        for await reason in terminations { return reason }
        return nil
    }
}
