import ArgumentParser
import CobbleScreen
import SmithCore

struct ScreenCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "screen", abstract: "Discover windows, capture a Screen Snapshot, and record or replay a window.",
        subcommands: [ScreenWindows.self, ScreenCapture.self, ScreenRecord.self, ScreenBuffer.self]
    )
}

extension ScreenImageFormat: ExpressibleByArgument {}

extension CommandRoute {
    static func screenRead(
        _ body: @escaping (WarmHostInvocation, CobbleScreenConfig) async throws
            -> PermissionHostOneShotResult
    ) -> Self {
        let id = CobbleScreenDomain.descriptor.id
        return CommandRoute.host(domain: CobbleScreenDomain.descriptor) { _, _, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: id) }
            let config = host.context.config.domainConfig(CobbleScreenConfig.self, for: id) ?? .default
            return try await body(host, config)
        }
    }
}

struct ScreenWindows: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "windows", abstract: "List available Capture Targets.")
    @OptionGroup var options: CobbleOptions
    @Option(help: "Match a bundle ID or part of an app name.") var app: String?
    @Flag(name: .customLong("on-screen"), help: "List only on-screen windows.") var onScreen = false
    @Option(help: "Maximum results (1...200).") var limit = 50

    func validate() throws {
        do { try ScreenOptionValidation.validateLimit(limit) } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }

    var route: CommandRoute {
        .screenRead { _, config in
            try await renderPage(ScreenService().listWindows(
                appFilter: app, onScreenOnly: onScreen, limit: limit, config: config
            ))
        }
    }
}

struct ScreenCapture: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "capture", abstract: "Save one or more windows as Screen Snapshots."
    )
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Window ID from cobble screen windows.") var windowId: UInt32?
    @Option(help: "Match a bundle ID or part of an app name.") var app: String?
    @Option(help: "Match part of a window title (case-insensitive; requires --app).") var title: String?
    @Option(help: "Destination file or existing directory. Defaults to $TMPDIR/cobble-screen/.") var out: String?
    @Option(help: "Image format (jpeg or png).") var format = ScreenImageFormat.jpeg
    @Option(help: "Maximum width or height in pixels (256...4096).") var maxDimension = 2048
    @Option(help: "Window-relative rectangle in points (x,y,width,height).") var crop: String?
    @Flag(name: .customLong("no-ocr"), help: "Skip Vision text, table, list, and barcode extraction.") var noOCR = false
    @Flag(help: "Fence extracted text as untrusted content.") var wrapUntrusted = false
    @Flag(help: "Show the cursor in the snapshot.") var showCursor = false
    @Flag(help: "Include window shadows.") var includeShadows = false
    @Flag(help: "Include child windows.") var includeChildWindows = false
    @Flag(help: "Replace an existing output file.") var overwrite = false

    private func renderOptions() throws -> ScreenCaptureRenderOptions {
        try ScreenCaptureRenderOptions(maxDimension: maxDimension, crop: crop.map(ScreenOptionValidation.crop),
                                       showCursor: showCursor, includeShadows: includeShadows,
                                       includeChildWindows: includeChildWindows)
    }

    private func targetQuery() throws -> ScreenTargetQuery {
        try ScreenOptionValidation.targetQuery(windowId: windowId, app: app, title: title)
    }

    func validate() throws {
        do {
            try ScreenOptionValidation.validateCapture(
                target: targetQuery(), out: out, format: format, options: renderOptions(),
                extract: !noOCR, wrap: wrapUntrusted
            )
        } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }

    var route: CommandRoute {
        .screenRead { host, config in
            try await renderPage(ScreenService().captureWindows(
                target: targetQuery(),
                outPath: out.map { WarmHostInvocation.resolvePath($0, host: host) },
                format: format, options: renderOptions(), extractDocument: !noOCR, wrapUntrusted: wrapUntrusted,
                overwrite: overwrite, config: config
            ))
        }
    }
}
