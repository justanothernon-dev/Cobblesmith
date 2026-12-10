import ArgumentParser
import CobblePhotos
import Foundation
import SmithCore
import SmithMLContract

struct ClassifyPhotoInput: ClassifyInputOptions {
    @Option(name: .customLong("photo-id"),
            help: "Media Asset UUID or Photos local identifier to classify (repeatable or comma-separated).")
    var photoIds: [String] = []
    @Option(help: "Maximum preview pixel dimension on the longest edge (max 1024).")
    var maxSize = 512

    var selectedInputOption: String? { photoIds.isEmpty ? nil : "--photo-id" }

    mutating func validate() throws {
        guard (1...1024).contains(maxSize) else { throw ValidationError("--max-size must be between 1 and 1024.") }
        guard !photoIds.isEmpty else { return }
        let entries = photoIds.flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // Use the same Media Asset identity rules and limit as downstream Album commands.
        do { photoIds = try PhotosBatchIDParser.canonical(entries) } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }
}

/// The caller drives classification. The Permission Host can supply previews but never runs models.
struct Classify: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "classify",
        abstract: "Classify text, an image, or Photos Media Assets on-device.",
        discussion: #"Example: cobble classify --schema choice --options '["receipt","invoice","note"]' --text "...""#
    )

    @OptionGroup var contract: ClassifyOptions<ClassifyPhotoInput>
    @Option(help: "d3 (Decision 3.0 mini, with probabilities) or apple (the built-in Apple model, winner only).")
    var engine: ClassifyEngineKind = .d3
    @OptionGroup var options: CobbleOptions

    var route: CommandRoute {
        guard !contract.input.photoIds.isEmpty else {
            return .local { _, _ in
                switch engine {
                case .d3: try await MLBridge.classify(contract)
                case .apple: try await Self.classifyWithApple(contract, engine: AppleFoundationClassifyEngine())
                }
            }
        }
        let maxSize = contract.input.maxSize
        var route = CommandRoute.host(domain: CobblePhotosDomain.descriptor) { _, _, host in
            guard host == nil else {
                throw SmithError(code: "unsupported_command", message: "Photo classification runs in the caller.",
                                 exitCode: .usageError)
            }
            return try await classifyPhotos { ids, directory in
                try await PhotosService().export(PhotosExportRequest(
                    ids: ids, outputPath: directory.path, variant: .preview, maxDimension: maxSize
                )).results
            }
        }
        route.callerHandoff = { call in
            try await classifyPhotos { ids, directory in
                let reply = try await call.send(["photos", "export", "--out", directory.path, "--variant", "preview",
                                                 "--max-size", String(maxSize), "--"] + ids, .concurrent)
                if let error = SmithError.reported(stdout: reply.stdout, exitCode: reply.exitCode) { throw error }
                struct Exports: Decodable { let results: [PhotoExportReceipt] }
                guard reply.exitCode == 0 else {
                    throw SmithError(code: "host_export_failed", message: "The Permission Host export failed.")
                }
                return try JSONDecoder().decode(Exports.self, from: reply.stdout).results
            }
        }
        return route
    }

    private func classifyPhotos(export: PhotoClassification.Export) async throws -> PermissionHostOneShotResult {
        try await PhotoClassification.run(ids: contract.input.photoIds, export: export) { previews in
            let input = Data(try previews.map { try JSONEncoder().encode($0) }.joined(separator: Data([0x0A])))
            switch engine {
            case .d3:
                return try MLBridge.batchClassifications(
                    from: try await MLBridge.classify(contract, batchInput: input)
                )
            case .apple:
                return try await AppleFoundationClassifyEngine().classify(
                    try ClassifyBatchInput.parse(input, defaults: contract),
                    relativeTo: FileManager.default.currentDirectoryPath
                )
            }
        }
    }

    /// `--engine apple` for one item or a `--jsonl` batch, answered in this process.
    static func classifyWithApple<Input>(
        _ contract: ClassifyOptions<Input>, engine: AppleFoundationClassifyEngine
    ) async throws -> PermissionHostOneShotResult {
        let cwd = FileManager.default.currentDirectoryPath
        func resolve(_ path: String) -> String { SmithPaths.resolvePath(path, relativeTo: cwd) }
        if let jsonl = contract.jsonl {
            let input = try ClassifyBatchInput.read(path: jsonl == "-" ? "-" : resolve(jsonl))
            let items = try await engine.classify(
                try ClassifyBatchInput.parse(input, defaults: contract), relativeTo: cwd
            )
            return try SmithRenderer.renderList(
                SmithPage(results: items, hasBatchPartialFailure: items.contains { $0.error != nil })
            )
        }
        let text = try contract.text ?? contract.textFile.map { try readUTF8TextFile(atPath: resolve($0)) } ?? ""
        let result = try await engine.classify(
            options: try contract.optionSet(), question: contract.question, text: text,
            imageURL: contract.image.map { URL(fileURLWithPath: resolve($0)) }
        )
        return try SmithRenderer.renderList(SmithPage(results: [result]))
    }
}

enum PhotoClassification {
    typealias Export = ([String], URL) async throws -> [PhotoExportReceipt]

    struct Preview: Encodable {
        let id: String
        let imagePath: String
    }

    static func run(
        ids: [String], export: Export, classify: ([Preview]) async throws -> [ClassifyBatchResultItem]
    ) async throws -> PermissionHostOneShotResult {
        let items = try await PhotosScoreBatchRunner().run(ids: ids) { batch, directory in
            let exporting = DispatchGroup()
            exporting.enter()
            let token = SmithSignalCleanup.register {
                // Wait briefly so an active export can finish its own cleanup, without blocking SIGINT/SIGTERM forever.
                _ = exporting.wait(timeout: .now() + .seconds(5))
                try? FileManager.default.removeItem(at: directory)
            }
            defer {
                try? FileManager.default.removeItem(at: directory)
                SmithSignalCleanup.unregister(token)
            }
            var errors: [String: ClassifyBatchResultItem] = [:]
            let receipts: [PhotoExportReceipt]
            do {
                defer { exporting.leave() }
                try checkCancellation()
                receipts = try await exportBatch(batch, in: directory, export: export, errors: &errors)
            }
            try checkCancellation()
            let previews = receipts.compactMap { receipt in
                receipt.files.first { $0.role == "preview" }.map { Preview(id: receipt.id, imagePath: $0.path) }
            }
            let answers = previews.isEmpty ? [] : try await classify(previews)
            guard answers.map(\.id) == previews.map(\.id) else {
                throw SmithError(code: "ml_runtime_failed", message: "Classification reply did not match preview IDs.")
            }
            var results = errors
            for answer in answers {
                if let id = answer.id { results[id] = answer }
            }
            return batch.map { id in
                results[id] ?? ClassifyBatchResultItem(id: id, error: SmithError(
                    code: "preview_missing", message: "No preview returned for this Media Asset."
                ))
            }
        }
        return try SmithRenderer.renderList(SmithPage(results: items, hasBatchPartialFailure: items.contains {
            $0.error != nil
        }))
    }

    /// Export is atomic. Isolate individual retries so two assets with the same filename can both succeed.
    private static func exportBatch(
        _ ids: [String], in directory: URL, export: Export, errors: inout [String: ClassifyBatchResultItem]
    ) async throws -> [PhotoExportReceipt] {
        do {
            return try await export(ids, directory)
        } catch {
            guard let failure = assetExportError(error) else { throw error }
            if ids.count == 1 {
                errors[ids[0]] = ClassifyBatchResultItem(id: ids[0], error: failure)
                return []
            }
        }
        var receipts: [PhotoExportReceipt] = []
        for (index, id) in ids.enumerated() {
            try checkCancellation()
            let target = directory.appendingPathComponent(String(index), isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
            do {
                receipts += try await export([id], target)
            } catch {
                guard let failure = assetExportError(error) else { throw error }
                errors[id] = ClassifyBatchResultItem(id: id, error: failure)
            }
        }
        return receipts
    }

    private static func checkCancellation() throws {
        try Task.checkCancellation()
        if SmithSignalCleanup.isTerminating { throw CancellationError() }
    }

    /// File I/O while exporting can arrive directly from Foundation or in the host's error envelope.
    private static func assetExportError(_ error: any Error) -> SmithError? {
        guard let reported = error as? SmithError else {
            guard error is CocoaError else { return nil }
            return SmithError(code: "export_failed", message: error.localizedDescription,
                              exitCode: .runtimeOrUncertainFailure)
        }
        switch (reported.exitCode, reported.code) {
        case (.notFound, _), (.runtimeOrUncertainFailure, _), (_, "icloud_download_required"),
             (_, "invalid_resource"), (.genericFailure, "unexpected_error"):
            return reported
        default: return nil
        }
    }
}
