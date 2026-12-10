import ArgumentParser
import Foundation
import SmithCore

/// The three Decision 3.0 question shapes: pick one named option, answer yes or no, or rate on ordered levels.
public enum ClassifySchemaKind: String, Codable, Sendable, CaseIterable, ExpressibleByArgument {
    case choice
    case noul
    case score
}

/// Which model answers: Decision 3.0 mini through `cobble-ml`, or the built-in Apple model inside `cobble`.
public enum ClassifyEngineKind: String, Codable, Sendable, CaseIterable, ExpressibleByArgument {
    case d3, apple // swiftlint:disable:this identifier_name
}

/// One classification answer. Decision 3.0 mini reports the probability of every option and the bucket that
/// ran it; the Apple model names only the winner.
public struct ClassifyResult: Codable, Sendable, Equatable {
    public let kind: ClassifySchemaKind
    public let engine: ClassifyEngineKind?
    public let winner: String?
    public let probability: Double?
    public let probabilities: [String: Double]?
    public let bucket: String?
    public let modelRevision: String?

    public init(
        kind: ClassifySchemaKind,
        engine: ClassifyEngineKind? = nil,
        winner: String? = nil,
        probability: Double? = nil,
        probabilities: [String: Double]? = nil,
        bucket: String? = nil,
        modelRevision: String? = nil
    ) {
        self.kind = kind
        self.engine = engine
        self.winner = winner
        self.probability = probability
        self.probabilities = probabilities
        self.bucket = bucket
        self.modelRevision = modelRevision
    }
}

/// One answer option: the key callers see in `probabilities`, and an optional description the model reads.
public struct ClassifyOption: Codable, Sendable, Equatable {
    public let key: String
    public let description: String?

    public init(key: String, description: String? = nil) {
        self.key = key
        self.description = description
    }
}

/// The parsed `--options` of one question, in the order the model reads them.
public struct ClassifyOptionSet: Sendable, Equatable {
    /// Decision 3.0 has one answer code per option and publishes 255 codes.
    public static let maxChoiceOptions = 255
    public static let scoreLevelRange = 2...10
    /// A yes-or-no question always answers with these two keys, `no` first.
    public static let noulKeys = ["no", "yes"]

    public let kind: ClassifySchemaKind
    public let options: [ClassifyOption]

    public var optionKeys: [String] { options.map(\.key) }

    public init(kind: ClassifySchemaKind, options: [ClassifyOption]) {
        self.kind = kind
        self.options = options
    }

    /// Parses `--options` for one schema:
    /// - `choice`: a JSON array of keys (`["receipt","note"]`) or an object of key to description
    ///   (`{"receipt":"Payment receipt"}`, read in sorted key order). 1 to 255 unique, nonempty keys.
    /// - `noul`: optional; an object holding `no` and/or `yes` descriptions. Keys are always `no` and `yes`.
    /// - `score`: a JSON array of 2 to 10 distinct, nonempty levels, lowest first.
    public static func parse(_ json: String?, kind: ClassifySchemaKind) throws -> ClassifyOptionSet {
        let value = try json.map(decode)
        switch kind {
        case .choice:
            return ClassifyOptionSet(kind: kind, options: try choiceOptions(value))
        case .noul:
            return ClassifyOptionSet(kind: kind, options: try noulOptions(value))
        case .score:
            return ClassifyOptionSet(kind: kind, options: try scoreLevels(value).map { ClassifyOption(key: $0) })
        }
    }

    private static func decode(_ json: String) throws -> Any {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else {
            throw invalid("--options is not valid JSON.")
        }
        return parsed
    }

    private static func choiceOptions(_ value: Any?) throws -> [ClassifyOption] {
        let options: [ClassifyOption]
        if let keys = value as? [Any] {
            options = try keys.map { item in
                guard let key = item as? String else { throw invalid("Choice options must be strings.") }
                return ClassifyOption(key: key)
            }
        } else if let object = value as? [String: Any] {
            options = try object.keys.sorted().map { key in
                guard let description = object[key] as? String else {
                    throw invalid("Choice option \"\(key)\" needs a string description.")
                }
                return ClassifyOption(key: key, description: description.isEmpty ? nil : description)
            }
        } else {
            throw invalid("--schema choice needs --options as a JSON array of keys or an object of descriptions.")
        }
        guard (1...maxChoiceOptions).contains(options.count) else {
            throw invalid("A choice needs 1 to \(maxChoiceOptions) options.")
        }
        guard options.allSatisfy({ !$0.key.isEmpty }), Set(options.map(\.key)).count == options.count else {
            throw invalid("Choice option keys must be unique and nonempty.")
        }
        return options
    }

    private static func noulOptions(_ value: Any?) throws -> [ClassifyOption] {
        guard let value else { return noulKeys.map { ClassifyOption(key: $0) } }
        guard let object = value as? [String: Any], Set(object.keys).isSubset(of: noulKeys) else {
            throw invalid(#"--schema noul takes --options as an object such as {"no":"...","yes":"..."}."#)
        }
        return try noulKeys.map { key in
            guard let raw = object[key] else { return ClassifyOption(key: key) }
            guard let description = raw as? String else { throw invalid("The \(key) description must be a string.") }
            return ClassifyOption(key: key, description: description.isEmpty ? nil : description)
        }
    }

    private static func scoreLevels(_ value: Any?) throws -> [String] {
        guard let items = value as? [Any] else {
            throw invalid("--schema score needs --options as a JSON array of levels, lowest first.")
        }
        let levels = try items.map { item in
            guard let level = item as? String, !level.isEmpty else {
                throw invalid("Score levels must be nonempty strings.")
            }
            return level
        }
        guard scoreLevelRange.contains(levels.count), Set(levels).count == levels.count else {
            throw invalid("A score needs 2 to 10 distinct levels.")
        }
        return levels
    }

    private static func invalid(_ message: String) -> SmithError {
        SmithError(
            code: "invalid_classify_options",
            message: message,
            exitCode: .usageError,
            hint: #"Example: --schema choice --options '["receipt","invoice","note"]'"#
        )
    }
}

/// Additional input supplied by the calling executable, if any.
public protocol ClassifyInputOptions: ParsableArguments {
    var selectedInputOption: String? { get }
}

public struct LocalClassifyInput: ClassifyInputOptions {
    public init() {}
    public var selectedInputOption: String? { nil }
}

public typealias ClassifyContractOptions = ClassifyOptions<LocalClassifyInput>

/// Shared classification flags. Only the caller can supply a Photos input.
public struct ClassifyOptions<Input: ClassifyInputOptions>: ParsableArguments {
    @OptionGroup public var input: Input

    @Option(help: "Question shape: choice, noul (yes or no), or score (ordered levels).")
    public var schema: ClassifySchemaKind?

    @Option(
        parsing: .unconditional,
        help: ArgumentHelp(
            "Answer options as JSON: an array of keys or an object of key to description (choice), "
                + #"{"no":"...","yes":"..."} (noul, optional), or an array of levels lowest first (score)."#
        )
    )
    public var options: String?

    @Option(parsing: .unconditional, help: "Optional instructions, such as the question to answer.")
    public var question: String?

    @Option(parsing: .unconditional, help: "Text to classify.")
    public var text: String?

    @Option(help: "UTF-8 text file to classify.")
    public var textFile: String?

    @Option(help: "Image to classify, alone or with the text.")
    public var image: String?

    @Option(
        help: ArgumentHelp(
            "Classify many items in one run: a JSON Lines file, or - for stdin. Each line may set id, text, "
                + "imagePath, schema, question, and options."
        )
    )
    public var jsonl: String?

    @Flag(help: "Use only a model already on disk and disable downloads.")
    public var offline = false

    public init() {}

    public func validate() throws {
        if let option = input.selectedInputOption, text != nil || textFile != nil || image != nil || jsonl != nil {
            throw ValidationError("Pass \(option) without --text, --text-file, --image, or --jsonl.")
        }
        if jsonl != nil {
            if text != nil || textFile != nil || image != nil {
                throw ValidationError("Pass --jsonl without --text, --text-file, or --image.")
            }
            // Lines may supply what the shared flags leave out, so only a complete pair is checked here.
            if schema != nil, options != nil { try validateOptions() }
            return
        }
        if schema == nil {
            throw ValidationError("Missing expected argument '--schema <schema>'.")
        }
        if text != nil, textFile != nil {
            throw ValidationError("Pass either --text or --text-file, not both.")
        }
        if input.selectedInputOption == nil, text == nil, textFile == nil, image == nil {
            throw ValidationError("Pass --text, --text-file, or --image.")
        }
        try validateOptions()
    }

    private func validateOptions() throws {
        do {
            _ = try optionSet()
        } catch let error as SmithError {
            throw ValidationError(error.message)
        }
    }

    /// The parsed `--options` for `--schema`, which a single-item run requires.
    public func optionSet() throws -> ClassifyOptionSet {
        guard let schema else {
            throw SmithError(code: "usage_error", message: "Pass --schema.", exitCode: .usageError)
        }
        return try ClassifyOptionSet.parse(options, kind: schema)
    }

    /// These flags as `cobble-ml classify` arguments, with file paths made absolute by `resolvePath`.
    public func forwardedArguments(resolvePath: (String) -> String) -> [String] {
        var arguments: [String] = []
        if let schema { arguments += ["--schema", schema.rawValue] }
        if let options { arguments += ["--options", options] }
        if let question { arguments += ["--question", question] }
        if let text { arguments += ["--text", text] }
        if let textFile { arguments += ["--text-file", resolvePath(textFile)] }
        if let image { arguments += ["--image", resolvePath(image)] }
        // The caller has already read the input, so it travels on stdin whatever its source was.
        if jsonl != nil { arguments += ["--jsonl", "-"] }
        if offline { arguments.append("--offline") }
        return arguments
    }
}
