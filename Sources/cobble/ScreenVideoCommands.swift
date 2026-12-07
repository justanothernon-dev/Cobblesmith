import ArgumentParser
import CobbleScreen
import SmithCore

extension ScreenVideoFormat: ExpressibleByArgument {}

/// The stream flags a Window Recording and a Replay Buffer share.
struct ScreenStreamOptions: ParsableArguments {
    @Option(help: "Frames per second (1...60).") var fps = 30
    @Option(help: "Maximum width or height in pixels (256...3840).") var maxDimension = 1920
    @Flag(help: "Unavailable: macOS mixes other apps' audio into a window capture.") var audio = false
    @Flag(help: "Show the cursor.") var showCursor = false
    @Flag(help: "Include window shadows.") var includeShadows = false
    @Flag(help: "Include child windows.") var includeChildWindows = false
}

private func usage(_ validation: () throws -> Void) throws {
    do { try validation() } catch let error as SmithError { throw ValidationError(error.message) }
}

private extension WarmHostInvocation {
    func replayBuffer() throws -> ScreenWarmService {
        guard let service = service(ScreenWarmService.self, of: CobbleScreenDomain.descriptor) else {
            throw SmithError(code: "capture_failed", message: "The Permission Host has no Replay Buffer service.",
                             exitCode: .runtimeOrUncertainFailure, remediation: "Run cobble stop-host and retry.")
        }
        return service
    }
}

struct ScreenRecord: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "record", abstract: "Save a Window Recording of up to 30 seconds."
    )
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Window ID from cobble screen windows.") var windowId: UInt32
    @Option(help: "Destination file, relative to the caller or absolute.") var out: String
    @Option(help: "Recording length in seconds (1...30).") var duration: Double
    @Option(help: "Video format (mp4 or mov).") var format = ScreenVideoFormat.mp4
    @OptionGroup var stream: ScreenStreamOptions
    @Flag(help: "Replace an existing output file.") var overwrite = false

    private var recordOptions: ScreenRecordOptions {
        ScreenRecordOptions(
            durationSeconds: duration, format: format, fps: stream.fps, maxDimension: stream.maxDimension,
            audio: stream.audio, showCursor: stream.showCursor, includeShadows: stream.includeShadows,
            includeChildWindows: stream.includeChildWindows
        )
    }

    func validate() throws {
        try usage { try recordOptions.validate(windowId: windowId, out: out) }
    }

    var route: CommandRoute {
        .screenRead { host, config, scope in
            try await renderPage(SmithPage(extras: EmptyOutcomeExtras(), results: [ScreenService().recordWindow(
                windowId: windowId, outPath: WarmHostInvocation.resolvePath(out, host: host),
                options: recordOptions, overwrite: overwrite, config: config, scope: scope,
                videoBackend: LiveScreenVideoBackend()
            )]))
        }
    }
}

struct ScreenBuffer: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "buffer", abstract: "Keep a Replay Buffer of a window's last 15 seconds.",
        subcommands: [ScreenBufferStart.self, ScreenBufferStatusCommand.self, ScreenBufferExport.self,
                      ScreenBufferStop.self]
    )
}

struct ScreenBufferStart: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "start", abstract: "Start the Replay Buffer for one window."
    )
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Window ID from cobble screen windows.") var windowId: UInt32
    @OptionGroup var stream: ScreenStreamOptions
    @Option(help: "Seconds until the buffer stops by itself (15...1800).") var lifetimeSeconds = 300

    private var startOptions: ScreenBufferStartOptions {
        ScreenBufferStartOptions(
            fps: stream.fps, maxDimension: stream.maxDimension, audio: stream.audio,
            lifetimeSeconds: lifetimeSeconds, showCursor: stream.showCursor,
            includeShadows: stream.includeShadows, includeChildWindows: stream.includeChildWindows
        )
    }

    func validate() throws {
        try usage { try startOptions.validate(windowId: windowId) }
    }

    var route: CommandRoute {
        .screenRead { host, config, scope in
            let service = try host.replayBuffer()
            let status = try await service.start(windowId: windowId, options: startOptions,
                                                 config: config, scope: scope)
            var result = try renderPage(SmithPage(extras: EmptyOutcomeExtras(), results: [status]))
            if let sessionId = status.sessionId {
                result.onDeliveryFailure = { Task { await service.stopIfMatching(sessionId) } }
            }
            return result
        }
    }
}

struct ScreenBufferStatusCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "status", abstract: "Show the caller's Replay Buffer, or why its last one ended."
    )
    @OptionGroup var options: CobbleOptions

    var route: CommandRoute {
        .screenRead { host, _, scope in
            let status = try await host.replayBuffer().status(scope: scope)
            return try renderPage(SmithPage(extras: EmptyOutcomeExtras(), results: status.map { [$0] } ?? []))
        }
    }
}

struct ScreenBufferExport: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "export", abstract: "Save the buffer's most recent seconds without stopping it."
    )
    @OptionGroup var options: CobbleOptions
    @Option(help: "Destination .mp4 file, relative to the caller or absolute.") var out: String
    @Option(help: "Seconds to export (1...15); a younger buffer exports what it holds.") var seconds = 15.0
    @Option(help: "Require this session ID from buffer start.") var session: String?
    @Flag(help: "Replace an existing output file.") var overwrite = false

    func validate() throws {
        try usage { try ScreenVideoValidation.export(seconds: seconds, out: out) }
    }

    var route: CommandRoute {
        .screenRead { host, config, scope in
            let receipt = try await host.replayBuffer().exportClip(
                outPath: WarmHostInvocation.resolvePath(out, host: host), seconds: seconds, sessionId: session,
                overwrite: overwrite, config: config, scope: scope
            )
            return try renderPage(SmithPage(extras: EmptyOutcomeExtras(), results: [receipt]))
        }
    }
}

struct ScreenBufferStop: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop", abstract: "Stop the caller's Replay Buffer and release its stream."
    )
    @OptionGroup var options: CobbleOptions
    @Option(help: "Require this session ID from buffer start.") var session: String?

    var route: CommandRoute {
        .screenRead { host, _, scope in
            let receipt = try await host.replayBuffer().stop(sessionId: session, scope: scope)
            return try renderPage(SmithPage(extras: EmptyOutcomeExtras(), results: [receipt]))
        }
    }
}
