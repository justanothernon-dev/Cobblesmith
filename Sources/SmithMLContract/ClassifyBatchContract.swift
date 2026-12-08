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
    public let winner: String?
    public let probability: Double?
    public let probabilities: [String: Double]?
    public let bucket: String?
    public let modelRevision: String?
    public let error: Failure?

    public init(id: String?, result: ClassifyResult) {
        self.id = id
        kind = result.kind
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

/// One item encoded for the loopback listener. File paths are resolved only in the calling process.
enum ListenerClassifyInput {
    static let maxRequestBytes = 12 * 1_024 * 1_024
    static let maxImages = 16

    static func encode(
        _ item: ClassifyBatchItem, id: String?, relativeTo cwd: String, offline: Bool = false
    ) throws -> Data {
        var fields: [String: JSONValue] = ["text": .string(item.text), "schema": .string(item.options.kind.rawValue)]
        fields["id"] = id.map(JSONValue.string)
        fields["question"] = item.question.map(JSONValue.string)
        if offline { fields["offline"] = .bool(true) }
        let options = item.options.options
        if options.contains(where: { $0.description != nil }) {
            fields["options"] = .object(Dictionary(uniqueKeysWithValues: options.map {
                ($0.key, .string($0.description ?? ""))
            }))
        } else if item.options.kind != .noul {
            fields["options"] = .array(options.map { .string($0.key) })
        }
        if let path = item.imagePath {
            let url = URL(fileURLWithPath: SmithPaths.resolvePath(path, relativeTo: cwd))
            fields["imageBase64"] = .string(try readImage(at: url).base64EncodedString())
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(fields)
    }

    static var tooLarge: SmithError {
        SmithError(code: "classify_item_too_large", message: "One encoded classification item exceeds 12 MiB.",
                   exitCode: .usageError)
    }

    private static func readImage(at url: URL) throws -> Data {
        let limit = maxRequestBytes / 4 * 3
        let unreadable = SmithError(code: "image_unreadable", message: "Could not read an image at \(url.path).",
                                    exitCode: .usageError)
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw unreadable }
        guard info.st_size <= limit else { throw tooLarge }
        let bytes: Data
        do { bytes = try file.read(upToCount: limit + 1) ?? Data() } catch { throw unreadable }
        guard bytes.count <= limit else { throw tooLarge }
        return bytes
    }
}

/// Accumulates already-encoded items so the limit counts JSON and base64 exactly, without re-encoding images.
struct ListenerClassifyChunk {
    private var body: Data
    private(set) var indices: [Int] = []
    private var images = 0

    init(offline: Bool) {
        body = Data((offline ? #"{"offline":true,"items":["# : #"{"items":["#).utf8)
    }

    func fits(bytes: Int, image: Bool) -> Bool {
        let separator = indices.isEmpty ? 0 : 1
        return body.count + separator + bytes + 2 <= ListenerClassifyInput.maxRequestBytes
            && (!image || images < ListenerClassifyInput.maxImages)
    }

    mutating func append(_ encoded: Data, at index: Int, image: Bool) {
        if !indices.isEmpty { body.append(0x2C) }
        body.append(encoded)
        indices.append(index)
        if image { images += 1 }
    }

    var payload: Data { body + Data("]}".utf8) }
}
