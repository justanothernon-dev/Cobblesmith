import Foundation

/// Shared disposable container prefix enforced by live smoke-test reapers across Apple domains.
public enum SmithSmokePrefix {
    public static let requiredPrefix = "cobble-ci-smoke-"
}
