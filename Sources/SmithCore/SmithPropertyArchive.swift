import Foundation

/// Errors thrown while decoding an `NSKeyedArchiver` property-list graph.
public enum SmithPropertyArchiveError: Error, Sendable, Equatable {
    case invalidPropertyList
    case unsupportedArchiver
    case missingRoot
    case cycleDetected(uid: Int)
    case maxDepthExceeded(limit: Int)
}

/// Cycle-safe, depth-bounded `NSKeyedArchiver` property-list inspector that instantiates zero Objective-C classes.
public struct SmithPropertyArchive {
    public static let defaultMaxDepth = 32

    public let rootObject: Any

    public init(data: Data, maxDepth: Int = SmithPropertyArchive.defaultMaxDepth) throws {
        throw SmithPropertyArchiveError.invalidPropertyList
    }

    public static func decodeRootObject(
        from data: Data,
        maxDepth: Int = SmithPropertyArchive.defaultMaxDepth
    ) throws -> Any {
        try Self(data: data, maxDepth: maxDepth).rootObject
    }

    public func string(for key: String) -> String? {
        nil
    }

    public func data(for key: String) -> Data? {
        nil
    }

    public func strings(for key: String) -> [String] {
        []
    }
}
