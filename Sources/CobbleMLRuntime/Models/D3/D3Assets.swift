import Foundation
import SmithCore

/// The shared, lightweight Decision 3.0 mini files every request reads once: `coreml_config.json`,
/// `tokenizer.json`, the `readout.f32` answer head, and the memory-mapped `embeddings.f16` token table. The
/// vision position table `pos_embed.f32` is read only when an image is classified.
final class D3Assets: Sendable {
    let directory: URL
    let tokenizer: D3Tokenizer
    /// One answer code per option, in option order.
    let codes: [String]
    /// `[codes × hidden]` answer head, applied on the host in single precision.
    let readout: [Float]
    /// `[vocabulary × hidden]` half-precision token table, memory-mapped rather than read into memory.
    let embeddings: Data
    let hidden: Int
    let temperature: Double
    let padID: Int
    let imageTokenID: Int
    let rotaryDim: Int
    let ropeTheta: Double
    let mropeSection: [Int]
    let vision: D3VisionGeometry

    private init(directory: URL, tokenizer: D3Tokenizer, config: D3ConfigReader) throws {
        self.directory = directory
        self.tokenizer = tokenizer
        codes = try config.strings("codes")
        hidden = try config.int("hidden_size")
        temperature = config.double("temperature") ?? 1
        padID = try config.int("pad_token_id")
        imageTokenID = try config.int("image_token_id")
        let rope = try config.section("rope")
        rotaryDim = try rope.int("rotary_dim")
        ropeTheta = try rope.double("theta") ?? { throw D3Assets.invalid("coreml_config.json lacks rope.theta") }()
        mropeSection = try rope.ints("mrope_section")
        vision = try D3VisionGeometry(vision: config.section("vision"), image: config.section("image"))
        let vocabulary = try config.int("vocab_size")
        guard mropeSection.count == 3, !codes.isEmpty else {
            throw Self.invalid("coreml_config.json has malformed codes or rope sections")
        }
        readout = try Self.floats(directory.appendingPathComponent("readout.f32"))
        guard readout.count >= codes.count * hidden else { throw Self.invalid("readout.f32 is too short") }
        let tableURL = directory.appendingPathComponent("embeddings.f16")
        guard let table = try? Data(contentsOf: tableURL, options: .alwaysMapped),
              table.count == vocabulary * hidden * MemoryLayout<Float16>.size else {
            throw Self.invalid("embeddings.f16 is missing or the wrong size")
        }
        embeddings = table
    }

    static func load(from directory: URL) throws -> D3Assets {
        let configURL = directory.appendingPathComponent("coreml_config.json")
        guard let data = try? Data(contentsOf: configURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw invalid("coreml_config.json is missing or not a JSON object")
        }
        let tokenizer = try D3Tokenizer(tokenizerJSONURL: directory.appendingPathComponent("tokenizer.json"))
        return try D3Assets(directory: directory, tokenizer: tokenizer, config: D3ConfigReader(object: object))
    }

    /// The vision tower's learned `[side × side, visionHidden]` position table, read for image requests only.
    func positionTable() throws -> [Float] {
        let table = try Self.floats(directory.appendingPathComponent("pos_embed.f32"))
        guard table.count == vision.positionSide * vision.positionSide * vision.hidden else {
            throw Self.invalid("pos_embed.f32 is the wrong size")
        }
        return table
    }

    static func floats(_ url: URL) throws -> [Float] {
        guard let data = try? Data(contentsOf: url), data.count.isMultiple(of: MemoryLayout<Float>.size) else {
            throw invalid("\(url.lastPathComponent) is missing or malformed")
        }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    static func invalid(_ reason: String) -> SmithError {
        SmithError(
            code: "model_asset_invalid",
            message: "Invalid Decision 3.0 mini asset: \(reason).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models d3-mini to restore the model files."
        )
    }
}

/// Typed reads from one object of `coreml_config.json`.
struct D3ConfigReader {
    let object: [String: Any]

    func int(_ key: String) throws -> Int {
        guard let value = (object[key] as? NSNumber)?.intValue else { throw missing(key) }
        return value
    }

    func double(_ key: String) -> Double? {
        (object[key] as? NSNumber)?.doubleValue
    }

    func ints(_ key: String) throws -> [Int] {
        guard let values = object[key] as? [NSNumber] else { throw missing(key) }
        return values.map(\.intValue)
    }

    func floats(_ key: String, fallback: [Float]) -> [Float] {
        (object[key] as? [NSNumber])?.map(\.floatValue) ?? fallback
    }

    func strings(_ key: String) throws -> [String] {
        guard let values = object[key] as? [String] else { throw missing(key) }
        return values
    }

    func section(_ key: String) throws -> D3ConfigReader {
        guard let section = object[key] as? [String: Any] else { throw missing(key) }
        return D3ConfigReader(object: section)
    }

    private func missing(_ key: String) -> SmithError {
        D3Assets.invalid("coreml_config.json lacks \(key)")
    }
}
