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
        let archive = try Self.propertyList(data)
        guard archive["$archiver"] as? String == "NSKeyedArchiver" else {
            throw SmithPropertyArchiveError.unsupportedArchiver
        }
        guard let objects = archive["$objects"] as? [Any],
              let top = archive["$top"] as? [String: Any], let root = top["root"] else {
            throw SmithPropertyArchiveError.missingRoot
        }
        var walker = ArchiveWalker(objects: objects, maxDepth: maxDepth)
        rootObject = try walker.resolve(root, depth: 0, ancestors: [])
    }

    private static func propertyList(_ data: Data) throws -> [String: Any] {
        // Round-trip through XML to expose keyed-archive UIDs as ordinary property-list dictionaries.
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              let source = String(bytes: xml, encoding: .utf8)
        else { throw SmithPropertyArchiveError.invalidPropertyList }
        let text = source.replacingOccurrences(of: "<key>CF$UID</key>", with: "<key>CobbleArchiveUID</key>")
        guard let archive = try? PropertyListSerialization.propertyList(
            from: Data(text.utf8), format: nil
        ) as? [String: Any] else { throw SmithPropertyArchiveError.invalidPropertyList }
        return archive
    }

    public static func decodeRootObject(
        from data: Data,
        maxDepth: Int = SmithPropertyArchive.defaultMaxDepth
    ) throws -> Any {
        try Self(data: data, maxDepth: maxDepth).rootObject
    }

    public func string(for key: String) -> String? {
        (rootObject as? [String: Any])?[key] as? String
    }

    public func data(for key: String) -> Data? {
        (rootObject as? [String: Any])?[key] as? Data
    }

    public func strings(for key: String) -> [String] {
        ((rootObject as? [String: Any])?[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }
}

private struct ArchiveWalker {
    let objects: [Any]
    let maxDepth: Int

    // Reuse resolved subtrees shared by multiple parents without bypassing the depth limit on a longer path.
    private var resolvedByDepth: [Int: [Int: Any]] = [:]

    init(objects: [Any], maxDepth: Int) {
        self.objects = objects
        self.maxDepth = maxDepth
    }

    mutating func resolve(_ value: Any, depth: Int, ancestors: Set<Int>) throws -> Any {
        guard depth <= maxDepth else { throw SmithPropertyArchiveError.maxDepthExceeded(limit: maxDepth) }
        guard let uid = Self.uid(value) else { return try unpack(value, depth: depth, ancestors: ancestors) }
        guard objects.indices.contains(uid) else { throw SmithPropertyArchiveError.invalidPropertyList }
        if uid == 0, objects[0] as? String == "$null" { return NSNull() }
        guard !ancestors.contains(uid) else { throw SmithPropertyArchiveError.cycleDetected(uid: uid) }
        if let cached = resolvedByDepth[depth]?[uid] { return cached }

        let object = objects[uid]
        let path = ancestors.union([uid])
        let resolved: Any
        if Self.uid(object) != nil {
            resolved = try resolve(object, depth: depth + 1, ancestors: path)
        } else {
            resolved = try unpack(object, depth: depth, ancestors: path)
        }
        resolvedByDepth[depth, default: [:]][uid] = resolved
        return resolved
    }

    private static func uid(_ value: Any) -> Int? {
        (value as? [String: Any])?["CobbleArchiveUID"] as? Int
    }

    private mutating func unpack(_ value: Any, depth: Int, ancestors: Set<Int>) throws -> Any {
        if let array = value as? [Any] {
            return try array.map { try resolve($0, depth: depth + 1, ancestors: ancestors) }
        }
        guard let fields = value as? [String: Any] else { return value }
        var decoded = try fields.mapValues { try resolve($0, depth: depth + 1, ancestors: ancestors) }
        decoded.removeValue(forKey: "$class")
        if let string = decoded["NS.string"] as? String { return string }
        if let data = decoded["NS.data"] as? Data { return data }
        if let rawKeys = decoded["NS.keys"] {
            guard let keys = rawKeys as? [Any], let values = decoded["NS.objects"] as? [Any],
                  keys.count == values.count else { throw SmithPropertyArchiveError.invalidPropertyList }
            var dictionary: [String: Any] = [:]
            for (rawKey, element) in zip(keys, values) {
                guard let key = rawKey as? String, !(element is NSNull) else { continue }
                dictionary[key] = element
            }
            return dictionary
        }
        if let array = decoded["NS.objects"] as? [Any] { return array }
        return decoded.filter { !($0.value is NSNull) }
    }
}
