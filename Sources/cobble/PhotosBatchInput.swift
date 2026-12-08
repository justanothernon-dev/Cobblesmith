import ArgumentParser
import CobblePhotos
import Foundation
import SmithCore

/// `--stdin` and `--ids-from` on Photos writes. Only the caller's process opens either source.
struct PhotosBatchInput: ParsableArguments {
    @Flag(name: .customLong("stdin"), help: "Read Media Asset IDs from piped stdin.")
    var readsStdin = false
    @Option(help: "Read Media Asset IDs from a file.")
    var idsFrom: String?
    /// The caller adds this when the page it read had more pages.
    @Flag(help: .hidden)
    var partialPage = false

    private var isRequested: Bool { readsStdin || idsFrom != nil }

    func validate(positional ids: [String]) throws {
        guard [!ids.isEmpty, readsStdin, idsFrom != nil].filter({ $0 }).count == 1 else {
            throw ValidationError("Supply Media Asset IDs one way: positional IDs, --stdin, or --ids-from <path>.")
        }
    }

    /// The IDs a command body works on; reads the input only outside the Permission Host.
    func resolve(positional ids: [String], host: WarmHostInvocation?) throws -> PhotosBatchIDs {
        guard isRequested else { return PhotosBatchIDs(ids: ids, hasMorePages: partialPage) }
        guard host == nil else { throw Self.usage("The caller must read --stdin and --ids-from input.") }
        return try PhotosBatchIDParser.parse(read())
    }

    /// Reads the input in the caller and forwards positional IDs, so the Permission Host opens nothing.
    func handingOff(_ route: CommandRoute) -> CommandRoute {
        guard isRequested else { return route }
        var handedOff = route
        handedOff.callerHandoff = { call in
            let batch = try resolve(positional: [], host: nil)
            return try await call.send(forwarded(call.arguments, batch), route.lane(call.config))
        }
        return handedOff
    }

    private func forwarded(_ arguments: [String], _ batch: PhotosBatchIDs) -> [String] {
        var (kept, tail) = Self.removing(options: ["--ids-from"], flags: ["--stdin"], from: arguments)
        if batch.hasMorePages { kept.append("--partial-page") }
        return kept + ["--"] + tail.dropFirst() + batch.ids
    }

    static func removing(
        options: Set<String>, flags: Set<String>, from arguments: [String]
    ) -> (kept: [String], tail: ArraySlice<String>) {
        let terminator = arguments.firstIndex(of: "--") ?? arguments.endIndex
        var kept: [String] = []
        var isValue = false
        for argument in arguments[..<terminator] {
            if isValue {
                isValue = false
            } else if options.contains(argument) {
                isValue = true
            } else if !flags.contains(argument), !options.contains(where: { argument.hasPrefix($0 + "=") }) {
                kept.append(argument)
            }
        }
        return (kept, arguments[terminator...])
    }

    private func read() throws -> Data {
        try Self.readCallerInput(path: idsFrom, option: "--ids-from", maxBytes: PhotosBatchIDParser.maxBytes)
    }

    /// Reads a file, or piped stdin when `path` is `nil`. Call only in the caller's own process.
    static func readCallerInput(path: String?, option: String, maxBytes: Int) throws -> Data {
        let handle: FileHandle
        if let path {
            guard let file = FileHandle(forReadingAtPath: path) else {
                throw usage("Could not read the \(option) file at \(path).")
            }
            handle = file
        } else {
            handle = .standardInput
        }
        guard isatty(handle.fileDescriptor) == 0 else {
            throw usage("Input is not read from an interactive terminal. Pipe it in or pass a file.")
        }
        // One byte past the cap is enough for the parser to refuse oversized input.
        let limit = maxBytes + 1
        var data = Data()
        do {
            while data.count < limit, let chunk = try handle.read(upToCount: limit - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
        } catch {
            throw usage("Could not read the \(option) input: \(error.localizedDescription)")
        }
        return data
    }

    static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }
}
