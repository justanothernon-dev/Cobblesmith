import CobbleSchemas
import Foundation
import SmithCore

/// Checks a decoded JSON value against the JSON Schema subset `cobble schema` emits:
/// `type`, `properties`, `required`, `items`, `additionalProperties`, `enum` and `const`.
package enum JSONSchemaChecker {
    package static func schemaObject(
        for command: [String],
        view: OutputView? = nil
    ) throws -> [String: Any] {
        let normalized = SchemaCatalog.normalizedTarget(for: command)
        guard let schemaValue = SchemaCatalog.schema(for: normalized, view: view) else {
            throw SmithError(
                code: "not_found",
                message: "Unknown schema target '\(normalized)'.",
                exitCode: .notFound
            )
        }
        let rendered = try SmithRenderer.renderSingleton(schemaValue)
        let document = try JSONSerialization.jsonObject(with: rendered.stdout)
        guard let schema = document as? [String: Any] else {
            throw SmithError(code: "invalid_schema", message: "Expected a JSON Schema object.")
        }
        return schema
    }

    package static func violations(
        response: String,
        command: [String],
        view: OutputView? = nil
    ) async throws -> [String] {
        let normalized = SchemaCatalog.normalizedTarget(for: command)
        guard let schemaValue = SchemaCatalog.schema(for: normalized, view: view) else {
            return ["Unknown schema target '\(normalized)'."]
        }
        let value = try JSONSerialization.jsonObject(with: Data(response.utf8))
        let rendered = try SmithRenderer.renderSingleton(schemaValue)
        let document = try JSONSerialization.jsonObject(with: rendered.stdout)
        guard let schema = document as? [String: Any] else { return ["Expected a JSON Schema object."] }
        return violations(of: value, against: schema)
    }

    /// Returns one readable violation per mismatch, each prefixed with its JSON path.
    package static func violations(of value: Any, against schema: [String: Any], path: String = "$") -> [String] {
        var found: [String] = []
        if let type = schema["type"], !matches(value, type: type) {
            return ["\(path): expected \(type), found \(describe(value))"]
        }
        if let allowed = schema["enum"] as? [Any], !allowed.contains(where: { equal($0, value) }) {
            found.append("\(path): \(value) is not one of \(allowed)")
        }
        if let constant = schema["const"], !equal(constant, value) {
            found.append("\(path): expected constant \(constant), found \(value)")
        }
        if let object = value as? [String: Any] {
            found += objectViolations(object, schema: schema, path: path)
        }
        if let array = value as? [Any], let items = schema["items"] as? [String: Any] {
            for (index, element) in array.enumerated() {
                found += violations(of: element, against: items, path: "\(path)[\(index)]")
            }
        }
        return found
    }

    private static func objectViolations(_ object: [String: Any], schema: [String: Any], path: String) -> [String] {
        var found: [String] = []
        let properties = schema["properties"] as? [String: Any] ?? [:]
        for key in schema["required"] as? [String] ?? [] where object[key] == nil {
            found.append("\(path): missing required \(key)")
        }
        for (key, child) in object.sorted(by: { $0.key < $1.key }) {
            if let propertySchema = properties[key] as? [String: Any] {
                found += violations(of: child, against: propertySchema, path: "\(path).\(key)")
            } else if let additional = schema["additionalProperties"] as? [String: Any] {
                found += violations(of: child, against: additional, path: "\(path).\(key)")
            } else if let additional = schema["additionalProperties"] as? Bool, !additional {
                found.append("\(path): undeclared property \(key)")
            }
        }
        return found
    }

    private static func matches(_ value: Any, type: Any) -> Bool {
        if let types = type as? [String] { return types.contains { matches(value, type: $0) } }
        guard let type = type as? String else { return true }
        let number = value as? NSNumber
        let isBool = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        switch type {
        case "object": return value is [String: Any]
        case "array": return value is [Any]
        case "string": return value is String
        case "boolean": return isBool
        case "number": return number != nil && !isBool
        case "integer": return number.map { !isBool && $0.doubleValue.rounded() == $0.doubleValue } ?? false
        case "null": return value is NSNull
        default: return true
        }
    }

    private static func equal(_ lhs: Any, _ rhs: Any) -> Bool {
        (lhs as? NSObject)?.isEqual(rhs) ?? false
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case is [String: Any]: "object"
        case is [Any]: "array"
        case is String: "string"
        case is NSNull: "null"
        default: "\(value)"
        }
    }
}
