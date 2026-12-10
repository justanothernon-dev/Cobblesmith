import Darwin
import Foundation
import SmithCore

/// One element of a `cobble classify --jsonl` answer: the line's `id`, then either the `ClassifyResult`
/// fields or an inline `error`.
public struct ClassifyBatchResultItem: Codable, Sendable, Equatable {
    public struct Failure: Codable, Sendable, Equatable {
        public let code: String
        public let message: String

        public init(code: String, message: String) {
            self.code = code
            self.message = message
        }
    }

    public let id: String?
    public let kind: ClassifySchemaKind?
    public let engine: ClassifyEngineKind?
    public let winner: String?
    public let probability: Double?
    public let probabilities: [String: Double]?
    public let bucket: String?
    public let modelRevision: String?
    public let error: Failure?

    public init(id: String?, result: ClassifyResult) {
        self.id = id
        kind = result.kind
        engine = result.engine
        winner = result.winner
        probability = result.probability
        probabilities = result.probabilities
        bucket = result.bucket
        modelRevision = result.modelRevision
        error = nil
    }

    public init(id: String?, error: any Error) {
        self.id = id
        kind = nil
        engine = nil
        winner = nil
        probability = nil
        probabilities = nil
        bucket = nil
        modelRevision = nil
        let typed = error as? SmithError
        self.error = Failure(
            code: typed?.code ?? "classification_failed", message: typed?.message ?? error.localizedDescription
        )
    }
}

/// One JSONL line after the shared CLI defaults are applied.
public struct ClassifyBatchItem: Sendable, Equatable {
    public let options: ClassifyOptionSet
    public let question: String?
    public let text: String
    /// As written on the line; relative paths are relative to the caller's working directory.
    public let imagePath: String?

    public init(options: ClassifyOptionSet, question: String? = nil, text: String = "", imagePath: String? = nil) {
        self.options = options
        self.question = question
        self.text = text
        self.imagePath = imagePath
    }
}

/// One line of the batch: a usable item, or why this line alone cannot run.
public struct ClassifyBatchLine: Sendable {
    public let id: String?
    public let item: Result<ClassifyBatchItem, SmithError>

    public init(id: String?, item: Result<ClassifyBatchItem, SmithError>) {
        self.id = id
        self.item = item
    }
}

/// Reads and checks `--jsonl` input before any model is touched.
public enum ClassifyBatchInput {
    public static let maxBytes = 4 * 1024 * 1024
    public static let maxItems = 500

    /// The bytes of `path`, or of stdin for `-`. Refuses a terminal and anything over `maxBytes`.
    public static func read(path: String) throws -> Data {
        let handle: FileHandle
        if path == "-" {
            handle = .standardInput
        } else {
            guard let file = FileHandle(forReadingAtPath: path) else {
                throw usage("Could not read the --jsonl file at \(path).")
            }
            handle = file
        }
        guard isatty(handle.fileDescriptor) == 0 else {
            throw usage("--jsonl will not read from an interactive terminal. Pipe the lines in or pass a file.")
        }
        var data = Data()
        do {
            while data.count <= maxBytes,
                  let chunk = try handle.read(upToCount: maxBytes + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
        } catch {
            throw usage("Could not read the --jsonl input: \(error.localizedDescription)")
        }
        guard data.count <= maxBytes else { throw usage("--jsonl input is limited to 4 MiB.") }
        return data
    }

    /// Splits `data` into lines, skipping blank ones. Input that is empty, over `maxItems`, or holds a line
    /// that is not a JSON object fails as a whole; a bad field fails only its own line.
    public static func parse<Input>(
        _ data: Data, defaults: ClassifyOptions<Input>
    ) throws -> [ClassifyBatchLine] {
        guard let contents = String(data: data, encoding: .utf8) else { throw usage("--jsonl input is not UTF-8.") }
        // Split on the newline scalar: "\r\n" is one Character, and JSON may hold U+2028 inside a string.
        let lines = contents.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .enumerated().filter { !$0.element.isEmpty }
        guard !lines.isEmpty else { throw usage("--jsonl input holds no items.") }
        guard lines.count <= maxItems else { throw usage("--jsonl input is limited to \(maxItems) items.") }
        return try lines.map { index, line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                throw usage("--jsonl line \(index + 1) is not a JSON object.")
            }
            let id = object["id"] as? String
            do {
                let item = try item(object, defaultSchema: defaults.schema, defaultOptions: defaults.options,
                                    defaultQuestion: defaults.question)
                return ClassifyBatchLine(id: id, item: .success(item))
            } catch let error as SmithError {
                return ClassifyBatchLine(id: id, item: .failure(error))
            }
        }
    }

    package static func item(
        _ object: [String: Any], defaultSchema: ClassifySchemaKind?, defaultOptions: String?,
        defaultQuestion: String?, hasImageBytes: Bool = false
    ) throws -> ClassifyBatchItem {
        func string(_ key: String) throws -> String? {
            guard let value = object[key], !(value is NSNull) else { return nil }
            guard let string = value as? String else { throw invalidItem("\"\(key)\" must be a string.") }
            return string
        }
        _ = try string("id")
        let lineKind = try string("schema").map { raw in
            guard let kind = ClassifySchemaKind(rawValue: raw) else {
                throw invalidItem("\"schema\" must be choice, noul, or score.")
            }
            return kind
        }
        guard let kind = lineKind ?? defaultSchema else {
            throw invalidItem("No schema: pass --schema or a \"schema\" on the line.")
        }
        // The shared --options belong to the shared --schema, so a line that changes shape does not inherit them.
        var options = defaultSchema == nil || defaultSchema == kind ? defaultOptions : nil
        if let value = object["options"], !(value is NSNull) {
            guard value is [Any] || value is [String: Any],
                  let json = try? JSONSerialization.data(withJSONObject: value) else {
                throw invalidItem("\"options\" must be a JSON array or object.")
            }
            options = String(bytes: json, encoding: .utf8)
        }
        let text = try string("text")
        let imagePath = try string("imagePath")
        guard text != nil || imagePath != nil || hasImageBytes else {
            throw invalidItem("Each item needs text or an image.")
        }
        return ClassifyBatchItem(
            options: try ClassifyOptionSet.parse(options, kind: kind),
            question: try string("question") ?? defaultQuestion,
            text: text ?? "",
            imagePath: imagePath
        )
    }

    private static func invalidItem(_ message: String) -> SmithError {
        SmithError(code: "invalid_classify_item", message: message, exitCode: .usageError)
    }

    private static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }
}

package extension ListenerClassifyItemRequest {
    func options() throws -> ClassifyOptionSet {
        let encoded: Data?
        if let optionDescriptions {
            guard Set(optionDescriptions.keys).isSubset(of: Set(optionKeys)), kind != .score else {
                throw ModelListenerXPC.invalidMessage
            }
            encoded = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: Set(optionKeys).map {
                ($0, optionDescriptions[$0] ?? "")
            }))
        } else {
            encoded = kind == .noul ? nil : try JSONEncoder().encode(optionKeys)
        }
        let result = try ClassifyOptionSet.parse(encoded.flatMap { String(data: $0, encoding: .utf8) }, kind: kind)
        guard result.optionKeys == optionKeys else { throw ModelListenerXPC.invalidMessage }
        return result
    }
}

extension ModelListenerXPCClient {
    /// Carries already-completed chunk results when a later chunk falls back pre-admission, so callers only
    /// execute remaining items one-shot instead of repeating completed chunks.
    package struct PartialClassifyFallback: Error {
        package let completed: [Int: ClassifyBatchResultItem]
    }

    package func classify(
        _ lines: [ClassifyBatchLine], relativeTo cwd: String, offline: Bool, singleItem: Bool = false
    ) async throws -> [ClassifyBatchResultItem] {
        var results = [ClassifyBatchResultItem?](repeating: nil, count: lines.count)
        var chunk = ClassifyChunk(offline: offline)
        func flush(_ chunk: ClassifyChunk) async throws {
            guard !chunk.items.isEmpty else { return }
            let input = ListenerClassifyRequest(
                items: chunk.items, offline: offline, singleItem: singleItem ? true : nil
            )
            do {
                let (answers, _) = try await request(.classify, input,
                                                     images: chunk.images, as: [ClassifyBatchResultItem].self)
                guard answers.count == chunk.indices.count else { throw ModelListenerXPC.invalidMessage }
                for (index, answer) in zip(chunk.indices, answers) { results[index] = answer }
            } catch is Fallback {
                let completed = Dictionary(uniqueKeysWithValues: results.enumerated().compactMap { idx, item in
                    item.map { (idx, $0) }
                })
                if completed.isEmpty { throw Fallback() }
                throw PartialClassifyFallback(completed: completed)
            }
        }
        for (index, line) in lines.enumerated() {
            let item: ClassifyBatchItem
            let image: Data?
            do {
                item = try line.item.get()
                image = try item.imagePath.map {
                    try Self.readImage(at: URL(fileURLWithPath: SmithPaths.resolvePath($0, relativeTo: cwd)))
                }
            } catch let error as SmithError where error.code == "protected_input_path" {
                if singleItem { throw error }
                results[index] = .init(id: line.id, error: error)
                continue
            } catch {
                if singleItem { throw error }
                results[index] = .init(id: line.id, error: error)
                continue
            }
            if try !chunk.append(item, id: line.id, index: index, image: image) {
                try await flush(chunk)
                chunk = ClassifyChunk(offline: offline)
                if try !chunk.append(item, id: line.id, index: index, image: image) {
                    if singleItem { throw Self.tooLarge }
                    results[index] = .init(id: line.id, error: Self.tooLarge)
                }
            }
        }
        try await flush(chunk)
        return results.compactMap { $0 }
    }

    static var tooLarge: SmithError {
        SmithError(code: "classify_item_too_large", message: "One encoded classification item exceeds 12 MiB.",
                   exitCode: .usageError)
    }

    package static let inputPathPolicy = SmithPathSafetyErrorPolicy(
        invalidPath: { SmithError(code: "invalid_input_path", message: $0, exitCode: .usageError) },
        protectedPath: {
            SmithError(
                code: "protected_input_path", message: $0, exitCode: .permissionOrGuardBlocked,
                remediation: "Stage media outside protected Apple containers before passing it to the Model Listener."
            )
        }
    )

    package static func validateOpenDescriptor(_ descriptor: Int32, fallbackURL: URL) throws {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let resolvedURL: URL = fcntl(descriptor, F_GETPATH, &buffer) == 0
            ? URL(fileURLWithPath: String(cString: buffer))
            : fallbackURL
        try SmithPathSafety.validateDestinationURL(resolvedURL, context: .init(policy: inputPathPolicy))
    }

    private static func readImage(at url: URL) throws -> Data {
        try SmithPathSafety.validateDestinationURL(url, context: .init(policy: inputPathPolicy))
        let limit = ModelListenerXPC.maxClassifyBatchBytes
        let unreadable = SmithError(code: "image_unreadable", message: "Could not read an image at \(url.path).",
                                    exitCode: .usageError)
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        try validateOpenDescriptor(descriptor, fallbackURL: url)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw unreadable }
        guard info.st_size <= limit else { throw tooLarge }
        let bytes: Data
        do { bytes = try file.read(upToCount: limit + 1) ?? Data() } catch { throw unreadable }
        guard bytes.count <= limit else { throw tooLarge }
        return bytes
    }
}

private struct ClassifyChunk {
    let offline: Bool
    var items = [ListenerClassifyItemRequest]()
    var images = [Data]()
    var indices = [Int]()
    var imageBytes = 0
    var jsonBytes: Int

    init(offline: Bool) {
        self.offline = offline
        jsonBytes = offline ? #"{"items":[],"offline":true}"#.utf8.count : #"{"items":[],"offline":false}"#.utf8.count
    }

    mutating func append(_ item: ClassifyBatchItem, id: String?, index: Int, image: Data?) throws -> Bool {
        let descriptions = item.options.options.compactMap { option in option.description.map { (option.key, $0) } }
        let wire = ListenerClassifyItemRequest(
            id: id, kind: item.options.kind, optionKeys: item.options.optionKeys,
            optionDescriptions: descriptions.isEmpty ? nil : Dictionary(uniqueKeysWithValues: descriptions),
            question: item.question, text: item.text, imageIndex: image.map { _ in images.count }
        )
        let bytes = try JSONEncoder().encode(wire).count + (items.isEmpty ? 0 : 1)
        guard items.count < ClassifyBatchInput.maxItems, jsonBytes + bytes <= ModelListenerXPC.maxJSONBytes,
              image == nil || images.count < ModelListenerXPC.maxClassifyBatchImages,
              imageBytes + (image?.count ?? 0) <= ModelListenerXPC.maxClassifyBatchBytes else { return false }
        if let image {
            imageBytes += image.count
            images.append(image)
        }
        items.append(wire)
        indices.append(index)
        jsonBytes += bytes
        return true
    }
}
