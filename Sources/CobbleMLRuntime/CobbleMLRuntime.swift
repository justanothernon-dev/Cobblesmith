import os

/// Unified Logging and signposts for `cobble-ml`.
package enum CobbleMLRuntime {
    package static let logSubsystem = "dev.cobblesmith.ml"

    package static func logger(_ category: String) -> os.Logger {
        os.Logger(subsystem: logSubsystem, category: category)
    }

    package static func signposter(_ category: String) -> OSSignposter {
        OSSignposter(subsystem: logSubsystem, category: category)
    }
}
