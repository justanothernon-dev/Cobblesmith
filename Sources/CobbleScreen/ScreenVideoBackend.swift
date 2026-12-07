import AVFoundation
import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import SmithCore
import Synchronization

public protocol ScreenVideoBackend: Sendable {
    func recordWindow(windowId: UInt32, options: ScreenRecordOptions,
                      tempURL: URL) async throws -> ScreenRecordingMetrics
    func startReplaySession(windowId: UInt32,
                            options: ScreenBufferStartOptions) async throws -> any ScreenReplayHandle
}

public protocol ScreenReplayHandle: Sendable {
    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics
    func stop() async
    /// Waits until capture ends by itself and says why; returns `nil` after `stop()` or when unobservable.
    func unexpectedTermination() async -> ScreenReplayTermination?
}

public extension ScreenReplayHandle {
    func unexpectedTermination() async -> ScreenReplayTermination? { nil }
}

/// Records one window with `SCRecordingOutput` and buffers one with `SCClipBufferingOutput`, both video-only.
public struct LiveScreenVideoBackend: ScreenVideoBackend {
    public init() {}

    public func recordWindow(
        windowId: UInt32, options: ScreenRecordOptions, tempURL: URL
    ) async throws -> ScreenRecordingMetrics {
        guard !options.audio else { throw LiveWindowStream.audioUnsupported }
        let capture = try await LiveWindowStream(windowId: windowId, shape: .init(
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
            // Stopping the stream finalizes the file; a stalled writer may not hold the caller past the deadline.
            capture.events.beginStopping()
            try await LiveWindowStream.bounded(seconds: 10, timeout: ScreenErrorTranslator.captureFailed) {
                try await capture.stream.stopCapture()
                guard try await capture.events.wait(upTo: .seconds(10), until: { $0.recordingFinished }) else {
                    throw ScreenErrorTranslator.captureFailed
                }
            }
        } catch {
            await capture.stop()
            throw LiveWindowStream.translated(error)
        }
        let seconds = output.recordedDuration.seconds
        return ScreenRecordingMetrics(
            durationSeconds: LiveWindowStream.rounded(seconds.isFinite ? seconds : options.durationSeconds),
            bytes: output.recordedFileSize
        )
    }

    public func startReplaySession(
        windowId: UInt32, options: ScreenBufferStartOptions
    ) async throws -> any ScreenReplayHandle {
        guard !options.audio else { throw LiveWindowStream.audioUnsupported }
        let capture = try await LiveWindowStream(windowId: windowId, shape: .init(
            fps: options.fps, maxDimension: options.maxDimension, showCursor: options.showCursor,
            includeShadows: options.includeShadows, includeChildWindows: options.includeChildWindows
        ))
        let output = SCClipBufferingOutput(delegate: capture.events)
        do {
            // Clip buffering attaches only to a stream that is already capturing.
            try await capture.start()
            try capture.stream.addClipBufferingOutput(output)
        } catch {
            await capture.stop()
            throw LiveWindowStream.translated(error)
        }
        return LiveReplayHandle(capture: capture, output: output, windowId: windowId)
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
        // Exporting copies the most recent footage; the stream keeps buffering throughout.
        try await LiveWindowStream.bounded(seconds: 15, timeout: ScreenErrorTranslator.captureFailed) {
            try await output.exportClip(to: tempURL, duration: durationSeconds)
        }
        let seconds = (try? await AVURLAsset(url: tempURL).load(.duration).seconds) ?? .nan
        let bytes = try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int
        guard seconds.isFinite, seconds > 0, let bytes, bytes > 0 else { throw ScreenErrorTranslator.captureFailed }
        return ScreenRecordingMetrics(durationSeconds: LiveWindowStream.rounded(seconds), bytes: bytes)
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
                let isOpen = (try? await LiveWindowStream.window(windowId)) != nil
                return isOpen ? .systemStopped : .windowClosed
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

    static let audioUnsupported = SmithError(
        code: "screen_capture_unsupported", message: "Audio capture is unavailable for a single window.",
        exitCode: .runtimeOrUncertainFailure
    )

    let stream: SCStream
    let events = LiveStreamEvents()

    init(windowId: UInt32, shape: Shape) async throws {
        let window = try await Self.window(windowId)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let longest = max(window.frame.width, window.frame.height, 1)
        let scale = min(max(Double(filter.pointPixelScale), 1), Double(shape.maxDimension) / longest)
        // Video encoders require even pixel dimensions.
        configuration.width = max(2, Int((window.frame.width * scale / 2).rounded()) * 2)
        configuration.height = max(2, Int((window.frame.height * scale / 2).rounded()) * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(shape.fps))
        configuration.showsCursor = shape.showCursor
        configuration.ignoreShadowsSingleWindow = !shape.includeShadows
        configuration.includeChildWindows = shape.includeChildWindows
        // A single-window filter still records other apps' audio, and the microphone is never requested.
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        stream = SCStream(filter: filter, configuration: configuration, delegate: events)
    }

    static func window(_ windowId: UInt32) async throws -> SCWindow {
        guard CGPreflightScreenCaptureAccess() else { throw ScreenErrorTranslator.consentRequired }
        return try await bounded(seconds: 5, timeout: ScreenErrorTranslator.consentRequired) {
            // The host has no UI loop that initializes WindowServer for ScreenCaptureKit.
            await MainActor.run { _ = NSApplication.shared }
            try Task.checkCancellation()
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { $0.windowID == windowId && $0.isOnScreen }) else {
                throw ScreenErrorTranslator.windowNotFound
            }
            return window
        }
    }

    func start() async throws {
        let stream = stream
        try await Self.bounded(seconds: 10, timeout: ScreenErrorTranslator.consentRequired) {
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
            _ = try? await Self.bounded(seconds: 5, timeout: ScreenErrorTranslator.captureFailed) {
                try await stream.stopCapture()
            }
        }.value
    }

    static func bounded<Value: Sendable>(
        seconds: Int, timeout: SmithError, _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            return try await AsyncTimeout.withTimeout(after: .seconds(seconds), timeoutError: timeout,
                                                      onCancel: {}, operation: operation)
        } catch {
            throw translated(error)
        }
    }

    static func translated(_ error: any Error) -> any Error {
        error is CancellationError ? error : ScreenErrorTranslator.translate(error)
    }

    static func rounded(_ seconds: Double) -> Double { (seconds * 100).rounded() / 100 }
}

/// Collects delegate callbacks from ScreenCaptureKit's queue for the async code that waits on them.
private final class LiveStreamEvents: NSObject, SCStreamDelegate, SCRecordingOutputDelegate,
    SCClipBufferingOutputDelegate, Sendable {
    struct State {
        var recordingStarted = false
        var recordingFinished = false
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

    private func fail(_ error: any Error, interrupted: Bool) {
        var failure = ScreenErrorTranslator.translate(error)
        // A running capture that ends early is an interruption, whatever generic code the system reports.
        if interrupted, ["capture_failed", "window_not_found"].contains(failure.code) {
            failure = SmithError(code: "capture_interrupted", message: "Window capture was interrupted.",
                                 exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        }
        state.withLock { if !$0.isStopping, $0.failure == nil { $0.failure = failure } }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { fail(error, interrupted: true) }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        state.withLock { $0.recordingStarted = true }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        fail(error, interrupted: false)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        state.withLock { $0.recordingFinished = true }
    }

    func clipBufferingOutput(_ clipBufferingOutput: SCClipBufferingOutput, didFailWithError error: any Error) {
        fail(error, interrupted: false)
    }
}
