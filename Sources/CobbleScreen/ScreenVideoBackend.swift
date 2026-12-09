import AVFoundation
import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import SmithCore
import Synchronization

public protocol ScreenReplayHandle: Sendable {
    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics
    func stop() async
    /// Waits until capture ends by itself and says why; returns `nil` after `stop()` or when unobservable.
    func unexpectedTermination() async -> ScreenReplayTermination?
}

public extension ScreenReplayHandle {
    func unexpectedTermination() async -> ScreenReplayTermination? { nil }
}

/// A recording's length, read from the saved file when ScreenCaptureKit reports no usable duration.
enum ScreenVideoDuration {
    static func resolve(
        primarySeconds: Double, loadAssetSeconds: @escaping @Sendable () async throws -> Double
    ) async throws -> Double {
        if isUsable(primarySeconds) { return rounded(primarySeconds) }
        let seconds = try await ScreenNativeWindowLookup.bounded(
            seconds: 15, timeout: ScreenErrorTranslator.captureFailed, loadAssetSeconds
        )
        guard isUsable(seconds) else { throw ScreenErrorTranslator.captureFailed }
        return rounded(seconds)
    }

    static func isUsable(_ seconds: Double) -> Bool { seconds.isFinite && seconds > 0 }

    static func rounded(_ seconds: Double) -> Double { (seconds * 100).rounded() / 100 }
}

/// Records one window with `SCRecordingOutput` and buffers one with `SCClipBufferingOutput`, both video-only.
enum LiveScreenVideoBackend {
    static func recordWindow(
        nativeWindow: SCWindow, options: ScreenRecordOptions, tempURL: URL
    ) async throws -> ScreenRecordingMetrics {
        let capture = LiveWindowStream(window: nativeWindow, shape: .init(
            fps: options.fps, maxDimension: options.maxDimension, showCursor: options.showCursor,
            includeShadows: options.includeShadows, includeChildWindows: options.includeChildWindows
        ))
        let configuration = SCRecordingOutputConfiguration()
        configuration.outputURL = tempURL
        configuration.outputFileType = options.format == .mov ? .mov : .mp4
        let output = SCRecordingOutput(configuration: configuration, delegate: capture.events)
        do {
            try capture.stream.addRecordingOutput(output)
            try await capture.start()
            guard try await capture.events.wait(upTo: .seconds(10), until: { $0.recordingStarted }) else {
                throw ScreenErrorTranslator.captureFailed
            }
            _ = try await capture.events.wait(upTo: .seconds(options.durationSeconds), until: { _ in false })
            // Stopping the stream finalizes the file; writer failures still propagate during finalization.
            capture.events.beginStopping()
            try await ScreenNativeWindowLookup.bounded(seconds: 10, timeout: ScreenErrorTranslator.captureFailed) {
                try await capture.stream.stopCapture()
                guard try await capture.events.wait(upTo: .seconds(10), until: { $0.recordingFinished }) else {
                    throw ScreenErrorTranslator.captureFailed
                }
            }
        } catch {
            await capture.stop()
            throw LiveWindowStream.translated(error)
        }
        let seconds = try await ScreenVideoDuration.resolve(primarySeconds: output.recordedDuration.seconds) {
            try await AVURLAsset(url: tempURL).load(.duration).seconds
        }
        return ScreenRecordingMetrics(durationSeconds: seconds)
    }

    static func startReplaySession(
        nativeWindow: SCWindow, options: ScreenBufferStartOptions
    ) async throws -> any ScreenReplayHandle {
        let capture = LiveWindowStream(window: nativeWindow, shape: .init(
            fps: options.fps, maxDimension: options.maxDimension, showCursor: options.showCursor,
            includeShadows: options.includeShadows, includeChildWindows: options.includeChildWindows
        ))
        let output = SCClipBufferingOutput(delegate: capture.events)
        do {
            // Clip buffering attaches only to a stream that is already capturing.
            try await capture.start()
            try capture.stream.addClipBufferingOutput(output)
            guard try await capture.events.wait(upTo: .seconds(5), until: { $0.bufferingStarted }) else {
                throw ScreenErrorTranslator.captureFailed
            }
        } catch {
            await capture.stop()
            throw LiveWindowStream.translated(error)
        }
        return LiveReplayHandle(capture: capture, output: output, windowId: nativeWindow.windowID)
    }
}

private final class LiveReplayHandle: ScreenReplayHandle, @unchecked Sendable {
    private let capture: LiveWindowStream
    private let output: SCClipBufferingOutput
    private let windowId: UInt32

    init(capture: LiveWindowStream, output: SCClipBufferingOutput, windowId: UInt32) {
        self.capture = capture
        self.output = output
        self.windowId = windowId
    }

    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics {
        try capture.events.checkFailure()
        let output = output
        // Exporting and reading duration share the 15 s cap; remove abandoned output if canceled late.
        let seconds = try await ScreenNativeWindowLookup.bounded(
            seconds: 15, timeout: ScreenErrorTranslator.captureFailed
        ) {
            try await output.exportClip(to: tempURL, duration: durationSeconds)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: tempURL)
                throw CancellationError()
            }
            return try await AVURLAsset(url: tempURL).load(.duration).seconds
        }
        guard ScreenVideoDuration.isUsable(seconds) else { throw ScreenErrorTranslator.captureFailed }
        return ScreenRecordingMetrics(durationSeconds: ScreenVideoDuration.rounded(seconds))
    }

    func stop() async {
        capture.events.beginStopping()
        try? capture.stream.removeClipBufferingOutput(output)
        await capture.stop()
    }

    func unexpectedTermination() async -> ScreenReplayTermination? {
        // Delegate callbacks arrive on ScreenCaptureKit's queue; polling keeps this wait cancellable.
        while !capture.events.isStopping {
            if capture.events.hasFailed {
                do {
                    _ = try await ScreenNativeWindowLookup.window(windowId)
                    return .systemStopped
                } catch let error as SmithError where error.code == "window_not_found" {
                    return .windowClosed
                } catch {
                    return .systemStopped
                }
            }
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return nil }
        }
        return nil
    }
}

/// One single-window `SCStream` with video-only settings and the deadlines every call on it shares.
private final class LiveWindowStream: @unchecked Sendable {
    struct Shape: Sendable {
        let fps: Int
        let maxDimension: Int
        let showCursor: Bool
        let includeShadows: Bool
        let includeChildWindows: Bool
    }

    let stream: SCStream
    let events = LiveStreamEvents()

    init(window: SCWindow, shape: Shape) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let size = ScreenCaptureGeometry.outputSize(
            sourceSize: window.frame.size, pixelScale: Double(filter.pointPixelScale),
            maxDimension: shape.maxDimension, evenAlign: true
        )
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(shape.fps))
        configuration.showsCursor = shape.showCursor
        configuration.ignoreShadowsSingleWindow = !shape.includeShadows
        configuration.includeChildWindows = shape.includeChildWindows
        // A single-window filter still records other apps' audio, and the microphone is never requested.
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        stream = SCStream(filter: filter, configuration: configuration, delegate: events)
    }

    func start() async throws {
        let stream = stream
        try await ScreenNativeWindowLookup.bounded(seconds: 10, timeout: ScreenErrorTranslator.captureTimedOut) {
            try await stream.startCapture()
            // A start that lands after its deadline must not leave a stream capturing unobserved.
            if Task.isCancelled {
                try? await stream.stopCapture()
                throw CancellationError()
            }
        }
    }

    /// Runs detached from the caller so a disconnected or timed-out request still releases its stream.
    func stop() async {
        events.beginStopping()
        let stream = stream
        await Task {
            _ = try? await ScreenNativeWindowLookup.bounded(seconds: 5, timeout: ScreenErrorTranslator.captureFailed) {
                try await stream.stopCapture()
            }
        }.value
    }

    static func translated(_ error: any Error) -> any Error {
        error is CancellationError ? error : ScreenErrorTranslator.translate(error)
    }
}

/// Collects delegate callbacks from ScreenCaptureKit's queue for the async code that waits on them.
private final class LiveStreamEvents: NSObject, SCStreamDelegate, SCRecordingOutputDelegate,
    SCClipBufferingOutputDelegate, Sendable {
    struct State {
        var recordingStarted = false
        var recordingFinished = false
        var bufferingStarted = false
        var isStopping = false
        var failure: SmithError?
    }

    private let state = Mutex(State())

    var isStopping: Bool { state.withLock { $0.isStopping } }
    var hasFailed: Bool { state.withLock { $0.failure != nil } }

    func beginStopping() { state.withLock { $0.isStopping = true } }

    func checkFailure() throws {
        if let failure = state.withLock({ $0.failure }) { throw failure }
    }

    /// Returns whether the condition held before the deadline; throws on capture failure or cancellation.
    func wait(upTo duration: Duration, until done: (State) -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + duration
        while true {
            let snapshot = state.withLock { $0 }
            if let failure = snapshot.failure { throw failure }
            if done(snapshot) { return true }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { return false }
            try await Task.sleep(for: min(remaining, .milliseconds(50)))
        }
    }

    private static let interruptedError = SmithError(
        code: "capture_interrupted", message: "Window capture was interrupted.",
        exitCode: .runtimeOrUncertainFailure, retrySafe: true
    )

    private func fail(_ error: any Error, interrupted: Bool, ignoreWhileStopping: Bool) {
        var failure = ScreenErrorTranslator.translate(error)
        // A running capture that ends early is an interruption, whatever generic code the system reports.
        if interrupted, ["capture_failed", "window_not_found"].contains(failure.code) {
            failure = Self.interruptedError
        }
        state.withLock {
            if ignoreWhileStopping, $0.isStopping { return }
            if $0.failure == nil { $0.failure = failure }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        fail(error, interrupted: true, ignoreWhileStopping: true)
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        state.withLock { $0.recordingStarted = true }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        fail(error, interrupted: false, ignoreWhileStopping: false)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        state.withLock { $0.recordingFinished = true }
    }

    func clipBufferingOutputDidStartBuffering(_ clipBufferingOutput: SCClipBufferingOutput) {
        state.withLock { $0.bufferingStarted = true }
    }

    func clipBufferingOutputDidStopBuffering(_ clipBufferingOutput: SCClipBufferingOutput) {
        state.withLock {
            if !$0.isStopping, $0.failure == nil { $0.failure = Self.interruptedError }
        }
    }

    func clipBufferingOutput(_ clipBufferingOutput: SCClipBufferingOutput, didFailWithError error: any Error) {
        fail(error, interrupted: false, ignoreWhileStopping: false)
    }
}
