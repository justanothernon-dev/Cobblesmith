@testable import CobbleScreen
import CoreGraphics
import Foundation
import SmithCore
import Testing

@Suite("Screen Slice 2 replay and audio fallback")
struct ScreenSlice2VideoTests {
    @Test("S-07 owner audio request is unsupported after the live isolation failure")
    func ownerAudioIsUnsupported() async throws {
        let video = FixtureVideo()
        let service = makeService(video)
        let options = makeOptions(audio: true)
        await expectError("screen_capture_unsupported", exit: 5) {
            _ = try await service.start(windowId: 17, options: options, config: .default, scope: owner)
        }
        #expect(await video.startCount == 0)
    }

    @Test("S-07 scoped audio request still fails the owner check")
    func tokenAudioIsDenied() async throws {
        let video = FixtureVideo()
        let service = makeService(video)
        let options = makeOptions(audio: true)
        let token = scope(token: "token-a")
        await expectError("scope_denied", exit: 4) {
            _ = try await service.start(windowId: 17, options: options, config: .default, scope: token)
        }
        #expect(await video.startCount == 0)
    }

    @Test("S-07 records into a temporary file and publishes the completed recording")
    func recordingPublishesCompleteVideo() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo()
        let screen = ScreenService(backend: FixtureCapture())
        let receipt = try await screen.recordWindow(
            windowId: 17, outPath: destination.path, options: recordOptions(),
            overwrite: false, config: .default, scope: owner, videoBackend: video
        )
        let media = try Data(contentsOf: destination)
        #expect(receipt.windowId == 17)
        #expect(receipt.durationSeconds == 3)
        #expect(receipt.bytes == media.count)
        #expect(receipt.audio != true)
        #expect(await video.recordDestination?.lastPathComponent != destination.lastPathComponent)
        #expect(await video.recordedOptions?.audio == false)
    }

    @Test("S-07 record enforces duration and the video-only fallback before capture")
    func recordRejectsUnsupportedOptions() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo()
        let screen = ScreenService(backend: FixtureCapture())
        await expectError("usage_error", exit: 2) {
            _ = try await screen.recordWindow(
                windowId: 17, outPath: destination.path, options: recordOptions(duration: 31),
                overwrite: false, config: .default, scope: owner, videoBackend: video
            )
        }
        await expectError("screen_capture_unsupported", exit: 5) {
            _ = try await screen.recordWindow(
                windowId: 17, outPath: destination.path, options: recordOptions(audio: true),
                overwrite: false, config: .default, scope: owner, videoBackend: video
            )
        }
        await expectError("scope_denied", exit: 4) {
            _ = try await screen.recordWindow(
                windowId: 17, outPath: destination.path, options: recordOptions(audio: true),
                overwrite: false, config: .default, scope: scope(token: "token-a"), videoBackend: video
            )
        }
        #expect(await video.recordDestination == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("S-07 cancelling a recording after it writes leaves no temporary media")
    func cancelledRecordingRemovesPartialFile() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo(suspendRecording: true)
        let screen = ScreenService(backend: FixtureCapture())
        let actualOptions = recordOptions()
        let scope = owner
        let task = Task {
            try await screen.recordWindow(
                windowId: 17, outPath: destination.path, options: actualOptions,
                overwrite: false, config: .default, scope: scope, videoBackend: video
            )
        }
        for _ in 0..<40 {
            if await video.recordDestination != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let staged = await video.recordDestination
        task.cancel()
        _ = await task.result
        let stagedURL = try #require(staged)
        #expect(!FileManager.default.fileExists(atPath: stagedURL.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("S-08 exports twice and reports the actual duration of a younger buffer")
    func replayKeepsRunningAcrossExports() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = FixtureVideo()
        let service = makeService(video)
        let token = scope(token: "token-a")
        let started = try await service.start(windowId: 17, options: makeOptions(), config: .default, scope: token)
        let session = try #require(started.sessionId)
        #expect(started.maxClipSeconds == 15)
        for index in 1...2 {
            let out = directory.appendingPathComponent("clip-\(index).mp4")
            let receipt = try await service.exportClip(
                outPath: out.path, seconds: 3, sessionId: session, overwrite: false, config: .default, scope: token
            )
            #expect(receipt.durationSeconds == 1.25)
            #expect(receipt.sessionId == session)
            #expect(FileManager.default.fileExists(atPath: out.path))
            #expect(await service.hasActiveSession())
        }
        #expect(await video.replay.requestedSeconds == [3, 3])
        #expect(await video.replay.stopCount == 0)
        await service.dispose()
        #expect(await video.replay.stopCount == 1)
    }

    @Test("S-08 a different token cannot see, export or stop the active session")
    func replayBelongsToStartingToken() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = FixtureVideo()
        let service = makeService(video)
        let first = scope(token: "token-a")
        let second = scope(token: "token-b")
        let started = try await service.start(windowId: 17, options: makeOptions(), config: .default, scope: first)
        let session = try #require(started.sessionId)
        #expect(await service.status(scope: second) == nil)
        let out = directory.appendingPathComponent("clip.mp4")
        await expectError("buffer_not_active", exit: 3) {
            _ = try await service.exportClip(
                outPath: out.path, seconds: 3, sessionId: session, overwrite: false, config: .default, scope: second
            )
        }
        do {
            let result = try await service.stop(sessionId: session, scope: second)
            #expect(!result.wasRunning)
        } catch let error as SmithError {
            #expect(error.code == "buffer_not_active")
        }
        #expect(await service.status(scope: first)?.sessionId == session)
        #expect(await video.replay.requestedSeconds.isEmpty)
        #expect(await video.replay.stopCount == 0)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        let stopped = try await service.stop(sessionId: session, scope: owner)
        #expect(stopped.wasRunning)
        #expect(await video.replay.stopCount == 1)
    }

    @Test("S-08 duplicate start keeps the original buffer and opens no second stream")
    func duplicateStartDoesNotReplaceBuffer() async throws {
        let video = FixtureVideo()
        let service = makeService(video)
        let started = try await service.start(windowId: 17, options: makeOptions(), config: .default, scope: owner)
        await expectError("buffer_already_active", exit: 5) {
            _ = try await service.start(windowId: 17, options: makeOptions(), config: .default, scope: owner)
        }
        #expect(await video.startCount == 1)
        #expect(await service.status(scope: owner)?.sessionId == started.sessionId)
        await service.dispose()
    }

    @Test("S-08 the descriptor advertises active replay work and disposes the stream")
    func descriptorKeepsActiveReplayAndDisposes() async throws {
        let video = FixtureVideo()
        let service = makeService(video)
        let hooks = CobbleScreenDomain.descriptor.hostHooks
        let hasActiveWork = try #require(hooks.hasActiveBackgroundWork)
        let dispose = try #require(hooks.onDispose)
        #expect(!hasActiveWork(service))
        _ = try await service.start(windowId: 17, options: makeOptions(), config: .default, scope: owner)
        #expect(hasActiveWork(service))
        try await dispose(service)
        #expect(!hasActiveWork(service))
        #expect(await video.replay.stopCount == 1)
    }

    private let owner = ScreenScopeContext(scopeRule: nil, ownerTokenDigest: nil)

    private func scope(token: String) -> ScreenScopeContext {
        ScreenScopeContext(scopeRule: ScopeDomainRule(level: "r"), ownerTokenDigest: token)
    }

    private func makeService(_ video: FixtureVideo) -> ScreenWarmService {
        ScreenWarmService(videoBackend: video, captureBackend: FixtureCapture())
    }

    private func makeOptions(audio: Bool = false) -> ScreenBufferStartOptions {
        ScreenBufferStartOptions(
            fps: 30, maxDimension: 1920, audio: audio, lifetimeSeconds: 300,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )
    }

    private func recordOptions(duration: Double = 3, audio: Bool = false) -> ScreenRecordOptions {
        ScreenRecordOptions(
            durationSeconds: duration, format: .mp4, fps: 30, maxDimension: 1920, audio: audio,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func expectError(_ code: String, exit: Int32, operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("Expected \(code)")
        } catch let error as SmithError {
            #expect(error.code == code)
            #expect(error.exitCode.rawValue == exit)
        } catch {
            Issue.record("Expected \(code), got \(error)")
        }
    }
}

private struct FixtureCapture: ScreenCaptureBackend {
    func preflightAccess() -> Bool { true }

    func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot {
        ScreenShareableSnapshot(windows: [
            ScreenWindowInfo(
                windowId: 17, appName: "Demo", bundleId: "org.example.demo", pid: 900, title: "Example",
                frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: true, displayId: 1,
                windowLayer: 0, active: true
            )
        ], displays: [])
    }

    func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage {
        throw CocoaError(.featureUnsupported)
    }
}

private actor FixtureVideo: ScreenVideoBackend {
    nonisolated let replay = FixtureReplay()
    private(set) var startCount = 0
    private(set) var recordDestination: URL?
    private(set) var recordedOptions: ScreenRecordOptions?
    private let suspendRecording: Bool

    init(suspendRecording: Bool = false) {
        self.suspendRecording = suspendRecording
    }

    func recordWindow(windowId: UInt32, options: ScreenRecordOptions, tempURL: URL) async throws
        -> ScreenRecordingMetrics {
        let bytes = Data("synthetic recording bytes".utf8)
        try bytes.write(to: tempURL)
        recordDestination = tempURL
        recordedOptions = options
        if suspendRecording {
            try await Task.sleep(for: .seconds(30))
        }
        return ScreenRecordingMetrics(durationSeconds: 3, bytes: bytes.count)
    }

    func startReplaySession(
        windowId: UInt32, options: ScreenBufferStartOptions
    ) async throws -> any ScreenReplayHandle {
        startCount += 1
        return replay
    }
}

private actor FixtureReplay: ScreenReplayHandle {
    private(set) var requestedSeconds: [Double] = []
    private(set) var stopCount = 0

    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics {
        requestedSeconds.append(durationSeconds)
        let bytes = Data("synthetic video fixture".utf8)
        try bytes.write(to: tempURL)
        return ScreenRecordingMetrics(durationSeconds: 1.25, bytes: bytes.count)
    }

    func stop() async { stopCount += 1 }
}
