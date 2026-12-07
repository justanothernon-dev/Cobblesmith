import Foundation
import os
import SmithMLContract

/// Namespace for the Core ML models that run only inside `cobble-ml`.
public enum CobbleMLModels {
    /// The Unified Logging subsystem every `cobble-ml` target logs under.
    public static let logSubsystem = "dev.cobblesmith.ml"

    static func logger(_ category: String) -> os.Logger {
        os.Logger(subsystem: logSubsystem, category: category)
    }

    static func signposter(_ category: String) -> OSSignposter {
        OSSignposter(subsystem: logSubsystem, category: category)
    }
}

// The shared CLI contract owns these types; model code and its callers use them under the same names.
public typealias ModelFamily = SmithMLContract.ModelFamily
public typealias ModelWarmReceipt = SmithMLContract.ModelWarmReceipt
public typealias ModelPruneReceipt = SmithMLContract.ModelPruneReceipt
public typealias EmbedRequest = SmithMLContract.EmbedRequest
public typealias EmbeddedTextBatch = SmithMLContract.EmbeddedTextBatch
