import ArgumentParser
import CobblePhotos
import Foundation
import SmithCore
import SmithMLContract

/// Read-only zero-shot label scoring. The Permission Host finds the Media Assets and exports small previews one
/// batch at a time into a private temporary directory, `cobble-ml` scores them with SigLIP 2 on the GPU, and
/// the directory is removed before the next batch. Nothing in the Photo Library changes.
struct PhotosScore: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "score",
        abstract: "Score Media Assets against custom labels with SigLIP 2, read-only.",
        discussion: """
        Prints one Label Score per Media Asset and label. Pipe the IDs you want into \
        cobble photos album add "<Album>" --dry-run to review them in a user Album.
        """
    )
    @OptionGroup var options: CobbleOptions
    @OptionGroup var contract: PhotosScoreContractOptions
    @Option(help: "Comma-separated Media Asset UUIDs or Photos local identifiers to score.") var ids: String?
    @Option(help: "Score Media Assets captured within this window: 30d, 12h, 2w, or an ISO-8601 date or timestamp.")
    var since: String?
    @Option(help: "Score Media Assets in this user Album UUID, path, or title.") var album: String?
    @Option(help: "Maximum number of Media Assets to score.") var limit: Int?
    @Option(help: "Maximum preview pixel dimension on the longest edge.") var maxSize = 512

    typealias Send = (_ arguments: [String]) async throws -> PermissionHostOneShotResult

    /// The caller drives the batches: the host exports previews and `cobble-ml` scores them.
    var route: CommandRoute {
        var route = CommandRoute.host(rendered)
        route.callerHandoff = { call in
            try await score { arguments in try await call.send(arguments, .concurrent) }
        }
        return route
    }

    func validate() throws {
        if ids != nil, since != nil || album != nil {
            throw ValidationError("Pass either --ids or --since/--album, not both.")
        }
        if ids == nil, since == nil, album == nil {
            throw ValidationError("Choose Media Assets with --ids, --since, or --album.")
        }
        if let ids, Self.idList(ids).isEmpty {
            throw ValidationError("--ids needs at least one Media Asset ID.")
        }
        if let limit, limit <= 0 { throw ValidationError("--limit must be positive.") }
        guard maxSize > 0 else { throw ValidationError("--max-size must be a positive number of pixels.") }
        if let since { _ = try Self.startDate(since: since) }
    }

    /// `--direct`: this process reads the Photo Library and exports the previews itself.
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        guard host == nil else {
            throw SmithError(
                code: "unsupported_command",
                message: "The Permission Host exports previews; cobble-ml scores them for the caller.",
                exitCode: .usageError
            )
        }
        return try await score(send: Self.runInProcess)
    }

    private func score(send: Send) async throws -> PermissionHostOneShotResult {
        let bridge = try await MLBridge.verified()
        do {
            let assetIDs = try await resolveAssetIDs(send: send)
            let items = try await PhotosScoreBatchRunner().run(ids: assetIDs) { batch, directory in
                try await scoreBatch(batch, in: directory, send: send, bridge: bridge)
            }
            return try renderPage(SmithPage(results: items))
        } catch let forwarded as PhotosScoreForwardedReply {
            return forwarded.result
        }
    }

    /// Exports one batch's previews into `directory`, lists them in `inputs.json`, and scores them.
    private func scoreBatch(
        _ batch: [String], in directory: URL, send: Send, bridge: MLBridge
    ) async throws -> [PhotoLabelScoreItem] {
        let exported = try Self.succeeded(await send(
            ["photos", "export", "--out", directory.path, "--variant", "preview",
             "--max-size", String(maxSize), "--"] + batch
        ))
        let request = PhotosScoreRequest(inputs: try Self.previewInputs(fromExportReply: exported.stdout))
        let manifest = directory.appendingPathComponent("inputs.json")
        try JSONEncoder().encode(request).write(to: manifest, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
        let scored = try Self.succeeded(await bridge.forward(
            ["score-photos"] + contract.forwardedArguments + ["--inputs", manifest.path]
        ))
        return try Self.decode(PhotosScoreItemsReply.self, from: scored.stdout, what: "Label Scores").results
    }

    private func resolveAssetIDs(send: Send) async throws -> [String] {
        if let ids {
            let listed = Self.idList(ids)
            return limit.map { Array(listed.prefix($0)) } ?? listed
        }
        var arguments = ["photos", "query", "--view", "summary"]
        if let since { arguments += ["--from", Self.timestamp(try Self.startDate(since: since))] }
        if let album { arguments += ["--album", album] }
        arguments += limit.map { ["--limit", String($0)] } ?? ["--all"]
        let reply = try Self.succeeded(await send(arguments))
        return try Self.decode(PhotosScoreQueryReply.self, from: reply.stdout, what: "Media Assets").results.map(\.id)
    }

    /// Trimmed, non-empty IDs in the caller's order, each once.
    static func idList(_ csv: String) -> [String] {
        var seen: Set<String> = []
        return csv.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.uppercased()).inserted }
    }

    /// `30d`, `12h`, or `2w` before `now`, or an ISO-8601 date or timestamp.
    static func startDate(since value: String, now: Date = Date()) throws -> Date {
        let units: [Character: Double] = ["h": 3_600, "d": 86_400, "w": 604_800]
        if let unit = value.last.flatMap({ units[$0] }), let count = Int(value.dropLast()), count > 0 {
            return now.addingTimeInterval(-Double(count) * unit)
        }
        let formatter = ISO8601DateFormatter()
        let formats: [ISO8601DateFormatter.Options] = [
            [.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]
        ]
        for options in formats {
            formatter.formatOptions = options
            if let date = formatter.date(from: value) { return date }
        }
        throw ValidationError("--since must be a window such as 30d, 12h, or 2w, or an ISO-8601 date or timestamp.")
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func previewInputs(fromExportReply stdout: Data) throws -> [PhotoPreviewScoreInput] {
        try decode(PhotosScoreExportReply.self, from: stdout, what: "preview exports").results.compactMap { receipt in
            guard let preview = receipt.files.first(where: { $0.role == "preview" }) else { return nil }
            return PhotoPreviewScoreInput(
                mediaAssetId: receipt.id, previewPath: preview.path, degraded: receipt.degraded == true
            )
        }
    }

    private static func succeeded(_ reply: PermissionHostOneShotResult) throws -> PermissionHostOneShotResult {
        guard reply.exitCode == SmithExitCode.success.rawValue else {
            throw PhotosScoreForwardedReply(result: reply)
        }
        return reply
    }

    private static func decode<Reply: Decodable>(
        _ type: Reply.Type, from data: Data, what: String
    ) throws -> Reply {
        guard let reply = try? JSONDecoder().decode(type, from: data) else {
            throw SmithError(
                code: "photos_score_failed",
                message: "Could not read the \(what) returned while scoring.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return reply
    }

    /// Runs a `cobble photos` read or export in this process, for `--direct`.
    private static func runInProcess(_ arguments: [String]) async throws -> PermissionHostOneShotResult {
        do {
            guard let command = try Cobble.parseAsRoot(arguments) as? any CobbleCommand else {
                throw SmithError(code: "usage_error", message: "Unknown command.", exitCode: .usageError)
            }
            return try await command.route.body(.direct, LiveSystemEnvironment(), nil)
        } catch {
            return renderedFailure(error, usageHint: "Run cobble photos --help for available subcommands.")
        }
    }
}

/// A reply that is not a success, returned to the caller exactly as it came back.
private struct PhotosScoreForwardedReply: Error {
    let result: PermissionHostOneShotResult
}

private struct PhotosScoreQueryReply: Decodable {
    struct Asset: Decodable { let id: String }
    let results: [Asset]
}

private struct PhotosScoreExportedFile: Decodable {
    let role: String
    let path: String
}

private struct PhotosScoreExportReceipt: Decodable {
    let id: String
    let degraded: Bool?
    let files: [PhotosScoreExportedFile]
}

private struct PhotosScoreExportReply: Decodable {
    let results: [PhotosScoreExportReceipt]
}

private struct PhotosScoreItemsReply: Decodable {
    let results: [PhotoLabelScoreItem]
}
