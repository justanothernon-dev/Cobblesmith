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
        _ body: @escaping (WarmHostInvocation, CobbleScreenConfig, ScreenScopeContext) async throws
            -> PermissionHostOneShotResult
    ) -> Self {
        let id = CobbleScreenDomain.descriptor.id
        var route = CommandRoute.host { _, _, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: id) }
            let config = host.context.config.domainConfig(CobbleScreenConfig.self, for: id) ?? .default
            let scope = ScreenScopeContext(scopeRule: host.context.scopeRule,
                                           ownerTokenDigest: host.context.scopeTokenDigest)
            return try await body(host, config, scope)
        }
        route.allowsAccountScopedEnumeration = true
        route.delegatesAccountScopeToDomain = true
        return route
    }
}

struct ScreenWindows: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "windows", abstract: "List available Capture Targets.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Option(help: "Match a bundle ID or part of an app name.") var app: String?
    @Flag(help: "Also list windows that are offscreen.") var includeOffscreen = false
    @Option(help: "Maximum results (1...200).") var limit = 50

    func validate() throws {
        do { try ScreenOptionValidation.validateLimit(limit) } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }

    var route: CommandRoute {
        .screenRead { _, config, scope in
            try await renderPage(ScreenService().listWindows(
                appFilter: app, includeOffscreen: includeOffscreen, limit: limit,
                view: viewOptions.view ?? .summary, config: config, scope: scope
            ))
        }
    }
}

struct ScreenCapture: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "capture", abstract: "Save one window as an image.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Window ID from cobble screen windows.") var windowId: UInt32
    @Option(help: "Destination file, relative to the caller or absolute.") var out: String
    @Option(help: "Image format (jpeg or png).") var format = ScreenImageFormat.jpeg
    @Option(help: "Maximum width or height in pixels (256...4096).") var maxDimension = 2048
    @Option(help: "Window-relative rectangle in points (x,y,width,height).") var crop: String?
    @Flag(help: "Show the cursor in the snapshot.") var showCursor = false
    @Flag(help: "Include window shadows.") var includeShadows = false
    @Flag(help: "Include child windows.") var includeChildWindows = false
    @Flag(help: "Extract document text, tables, lists and barcodes.") var extractDocument = false
    @Flag(help: "Fence extracted text as untrusted content.") var wrapUntrusted = false
    @Flag(help: "Replace an existing output file.") var overwrite = false

    private func renderOptions() throws -> ScreenCaptureRenderOptions {
        try ScreenCaptureRenderOptions(maxDimension: maxDimension, crop: crop.map(ScreenOptionValidation.crop),
                                       showCursor: showCursor, includeShadows: includeShadows,
                                       includeChildWindows: includeChildWindows)
    }

    func validate() throws {
        do {
            try ScreenOptionValidation.validateCapture(windowId: windowId, out: out, format: format,
                                                       options: renderOptions(), extract: extractDocument,
                                                       wrap: wrapUntrusted)
        } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }

    var route: CommandRoute {
        .screenRead { host, config, scope in
            try await renderPage(ScreenService().captureWindow(
                windowId: windowId, outPath: WarmHostInvocation.resolvePath(out, host: host), format: format,
                options: renderOptions(), extractDocument: extractDocument, wrapUntrusted: wrapUntrusted,
                overwrite: overwrite, view: viewOptions.view ?? .summary, config: config, scope: scope
            ))
        }
    }
}
