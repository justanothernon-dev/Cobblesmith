import ArgumentParser
import CobblePhotos
import Foundation
import SmithCore

/// `--jsonl` on `photos edit`. Only the caller's process opens it; the Permission Host gets the operations inline.
struct PhotosBatchEditInput: ParsableArguments {
    @Option(help: ArgumentHelp(
        "Per-asset edits from a file, or - for piped stdin: one JSON object per line.",
        discussion: "Keys: id, caption, clearCaption, rating, favorite, hidden, creationDate, location, "
            + "clearLocation, addKeywords, removeKeywords, clearKeywords. An omitted key leaves its field unchanged.",
        valueName: "path|-"
    ))
    var jsonl: String?
    /// The caller replaces `--jsonl` with this when it hands off to the Permission Host.
    @Option(help: .hidden)
    var batchJson: String?

    var isRequested: Bool { jsonl != nil || batchJson != nil }

    /// The operations a command body works on; reads `--jsonl` only outside the Permission Host.
    func resolve(host: WarmHostInvocation?) throws -> [PhotosBatchEditItem] {
        if let jsonl {
            guard host == nil else { throw PhotosBatchInput.usage("The caller must read --jsonl input.") }
            return try PhotosBatchEditParser.parse(PhotosBatchInput.readCallerInput(
                path: jsonl == "-" ? nil : jsonl, option: "--jsonl", maxBytes: PhotosBatchEditParser.maxBytes
            ))
        }
        guard let items = try? JSONDecoder().decode([PhotosBatchEditItem].self, from: Data((batchJson ?? "").utf8))
        else { throw PhotosBatchInput.usage("The forwarded edit operations could not be read.") }
        return items
    }

    /// Reads and validates in the caller, so the Permission Host never receives a file path.
    func handingOff(_ route: CommandRoute) -> CommandRoute {
        var handedOff = route
        handedOff.callerHandoff = { call in
            guard let operations = String(bytes: try JSONEncoder().encode(resolve(host: nil)), encoding: .utf8) else {
                throw PhotosBatchInput.usage("The edit operations could not be encoded.")
            }
            return try await call.send(forwarded(call.arguments, operations), route.lane(call.config))
        }
        return handedOff
    }

    private func forwarded(_ arguments: [String], _ operations: String) -> [String] {
        let (kept, tail) = PhotosBatchInput.removing(options: ["--jsonl"], flags: [], from: arguments)
        return kept + ["--batch-json=\(operations)"] + tail
    }
}
