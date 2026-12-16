@testable import CobbleScreen
import CoreGraphics
import Foundation
import SmithCore
import Testing

@Suite("Screen Slice 2 recording and replay")
struct ScreenSlice2VideoTests {
    @Test("S-07 records into a temporary file and publishes the completed recording")
    func recordingPublishesCompleteVideo() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo()
        let screen = ScreenService(backend: FixtureBackend(video: video))
        let receipt = try await screen.recordWindow(
            target: .windowId(17), outPath: destination.path, options: recordOptions(),
            overwrite: false, config: .default
        )
        let media = try Data(contentsOf: destination)
        #expect(receipt.windowId == 17)
        #expect(receipt.durationSeconds == 3)
        #expect(receipt.bytes == media.count)
        #expect(await video.recordDestination?.lastPathComponent != destination.lastPathComponent)
        #expect(await video.recordedOptions == recordOptions())
    }

    @Test("S-07 record enforces duration before capture")
    func recordRejectsUnsupportedOptions() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo()
        let screen = ScreenService(backend: FixtureBackend(video: video))
        await expectError("usage_error", exit: 2) {
            _ = try await screen.recordWindow(
                target: .windowId(17), outPath: destination.path, options: recordOptions(duration: 31),
                overwrite: false, config: .default
            )
        }
        #expect(await video.recordDestination == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("MCSM-16 an empty recording is never published")
    func emptyRecordingIsRejected() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let screen = ScreenService(backend: FixtureBackend(video: FixtureVideo(media: Data())))
        await expectError("capture_failed", exit: 5) {
            _ = try await screen.recordWindow(
                target: .windowId(17), outPath: destination.path, options: recordOptions(),
                overwrite: false, config: .default
            )
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("MCSM-14 record and buffer start refuse an excluded app before opening a stream")
    func excludedAppOpensNoStream() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo()
        let config = CobbleScreenConfig(excludeApps: ["org.example.demo"])
        await expectError("window_not_found", exit: 3) {
            _ = try await ScreenService(backend: FixtureBackend(video: video)).recordWindow(
                target: .windowId(17), outPath: destination.path, options: recordOptions(),
                overwrite: false, config: config
            )
        }
        await expectError("window_not_found", exit: 3) {
            _ = try await makeService(video).start(target: .windowId(17), options: makeOptions(), config: config)
        }
        #expect(await video.recordDestination == nil)
        #expect(await video.startCount == 0)
    }

    @Test("MCSM-14 record and buffer start accept an offscreen window")
    func offscreenWindowRecordsAndBuffers() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = FixtureVideo()
        let backend = FixtureBackend(video: video, onScreen: false)
        let receipt = try await ScreenService(backend: backend).recordWindow(
            target: .windowId(17), outPath: directory.appendingPathComponent("fixture.mp4").path,
            options: recordOptions(), overwrite: false, config: .default
        )
        #expect(receipt.windowId == 17)
        let service = ScreenWarmService(backend: backend)
        #expect(try await service.start(target: .windowId(17), options: makeOptions(), config: .default).windowId == 17)
        await service.dispose()
    }

    @Test("MCSM-14 an exclusion added while buffering blocks export")
    func exclusionBlocksExport() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = FixtureVideo()
        let service = makeService(video)
        _ = try await service.start(target: .windowId(17), options: makeOptions(), config: .default)
        await expectError("window_not_found", exit: 3) {
            _ = try await service.exportClip(
                outPath: directory.appendingPathComponent("clip.mp4").path, seconds: 3, sessionId: nil,
                overwrite: false, config: CobbleScreenConfig(excludeApps: ["org.example.demo"])
            )
        }
        #expect(await video.replay.requestedSeconds.isEmpty)
        await service.dispose()
    }

    @Test("MCSM-17 a usable recorded duration skips the asset fallback and rounds to 1 decimal")
    func usableDurationSkipsFallback() async throws {
        let seconds = try await ScreenVideoDuration.resolve(primarySeconds: 2.346) {
            Issue.record("The fallback must not run")
            return 9
        }
        #expect(seconds == 2.3)
    }

    @Test("MCSM-17 an unusable recorded duration is read from the file and rounded to 1 decimal",
          arguments: [0, -1, Double.nan, Double.infinity])
    func unusableDurationUsesFallback(_ primary: Double) async throws {
        let seconds = try await ScreenVideoDuration.resolve(primarySeconds: primary) { 1.234 }
        #expect(seconds == 1.2)
    }

    @Test("MCSM-17 an unusable fallback duration fails the capture",
          arguments: [0, -1, Double.nan, Double.infinity])
    func unusableFallbackFails(_ fallback: Double) async {
        await expectError("capture_failed", exit: 5) {
            _ = try await ScreenVideoDuration.resolve(primarySeconds: 0) { fallback }
        }
    }

    @Test("MCSM-17 a fallback that never answers times out as a capture failure")
    func stalledFallbackTimesOut() async {
        await expectError("capture_failed", exit: 5) {
            _ = try await ScreenVideoDuration.resolve(primarySeconds: 0) {
                try await Task.sleep(for: .seconds(60))
                return 1
            }
        }
    }

    @Test("S-07 cancelling a recording after it writes leaves no temporary media")
    func cancelledRecordingRemovesPartialFile() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("fixture.mp4")
        let video = FixtureVideo(suspendRecording: true)
        let screen = ScreenService(backend: FixtureBackend(video: video))
        let actualOptions = recordOptions()
        let task = Task {
            try await screen.recordWindow(
                target: .windowId(17), outPath: destination.path, options: actualOptions,
                overwrite: false, config: .default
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

    @Test("S-08 exports twice and reports the 1-decimal duration of a younger buffer")
    func replayKeepsRunningAcrossExports() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = FixtureVideo()
        let service = makeService(video)
        let started = try await service.start(target: .windowId(17), options: makeOptions(), config: .default)
        let session = try #require(started.sessionId)
        #expect(started.maxClipSeconds == 15)
        for index in 1...2 {
            let out = directory.appendingPathComponent("clip-\(index).mp4")
            let receipt = try await service.exportClip(
                outPath: out.path, seconds: 3, sessionId: session, overwrite: false, config: .default
            )
            #expect(receipt.durationSeconds == 1.3)
            #expect(receipt.sessionId == session)
            #expect(FileManager.default.fileExists(atPath: out.path))
            #expect(service.hasActiveBackgroundWork)
        }
        #expect(await video.replay.requestedSeconds == [3, 3])
        #expect(await video.replay.stopCount == 0)
        await service.dispose()
        #expect(await video.replay.stopCount == 1)
    }

    @Test("S-08 duplicate start keeps the original buffer and opens no second stream")
    func duplicateStartDoesNotReplaceBuffer() async throws {
        let video = FixtureVideo()
        let service = makeService(video)
        let started = try await service.start(target: .windowId(17), options: makeOptions(), config: .default)
        await expectError("buffer_already_active", exit: 5) {
            _ = try await service.start(target: .windowId(17), options: makeOptions(), config: .default)
        }
        #expect(await video.startCount == 1)
        #expect(await service.status()?.sessionId == started.sessionId)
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
        _ = try await service.start(target: .windowId(17), options: makeOptions(), config: .default)
        #expect(hasActiveWork(service))
        try await dispose(service)
        #expect(!hasActiveWork(service))
        #expect(await video.replay.stopCount == 1)
    }

    private func makeService(_ video: FixtureVideo) -> ScreenWarmService {
        ScreenWarmService(backend: FixtureBackend(video: video))
    }

    private func makeOptions() -> ScreenBufferStartOptions {
        ScreenBufferStartOptions(
            fps: 30, maxDimension: 1920, lifetimeSeconds: 300,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )
    }

    private func recordOptions(duration: Double = 3) -> ScreenRecordOptions {
        ScreenRecordOptions(
            durationSeconds: duration, format: .mp4, fps: 30, maxDimension: 1920,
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

private struct FixtureBackend: ScreenBackend {
    let video: FixtureVideo
    var onScreen = true
    var extraWindow = false

    func preflightAccess() -> Bool { true }

    func listWindows(onScreenOnly: Bool) async throws -> [ScreenWindowInfo] {
        let all = extraWindow ? [window, secondWindow] : [window]
        return onScreenOnly ? all.filter(\.onScreen) : all
    }

    func target(windowId: UInt32) async throws -> ScreenTarget {
        let all = extraWindow ? [window, secondWindow] : [window]
        guard let matched = all.first(where: { $0.windowId == windowId }) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return ScreenTarget(
            info: matched,
            capture: { _ in throw CocoaError(.featureUnsupported) },
            record: { try await video.recordWindow(options: $0, tempURL: $1) },
            startReplay: { _ in await video.startReplaySession() }
        )
    }

    private var window: ScreenWindowInfo {
        ScreenWindowInfo(
            windowId: 17, appName: "Demo", bundleId: "org.example.demo", pid: 900, title: "Example",
            frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: onScreen
        )
    }

    private var secondWindow: ScreenWindowInfo {
        ScreenWindowInfo(
            windowId: 18, appName: "Demo", bundleId: "org.example.demo", pid: 900, title: "Secondary",
            frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: onScreen
        )
    }
}

private actor FixtureVideo {
    nonisolated let replay = FixtureReplay()
    private(set) var startCount = 0
    private(set) var recordDestination: URL?
    private(set) var recordedOptions: ScreenRecordOptions?
    private let suspendRecording: Bool

    private let media: Data

    init(suspendRecording: Bool = false, media: Data = Data("synthetic recording bytes".utf8)) {
        self.suspendRecording = suspendRecording
        self.media = media
    }

    func recordWindow(options: ScreenRecordOptions, tempURL: URL) async throws -> ScreenRecordingMetrics {
        try media.write(to: tempURL)
        recordDestination = tempURL
        recordedOptions = options
        if suspendRecording {
            try await Task.sleep(for: .seconds(30))
        }
        return ScreenRecordingMetrics(durationSeconds: 3)
    }

    func startReplaySession() -> any ScreenReplayHandle {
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
        return ScreenRecordingMetrics(durationSeconds: 1.25)
    }

    func stop() async { stopCount += 1 }
}
