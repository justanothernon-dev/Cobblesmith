/// Standard CLI exit codes shared across all granny subcommands.
public enum GrannyExitCode: Int32, Sendable, Equatable, Codable {
    case success = 0
    case genericFailure = 1
    case usageError = 2
    case notFound = 3
    case permissionOrGuardBlocked = 4
    case runtimeOrUncertainFailure = 5
    case ambiguousTarget = 10
}
