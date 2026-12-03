import Foundation
import SmithCore

private struct MailMIMEPart {
    let headers: [String: String]
    let type: String
    let parameters: [String: String]
    let filename: String?
    let attachment: Bool
    let bytes: Data
    let children: [Self]

    var storedSeparately: Bool {
        headers["x-apple-content-length"] != nil && bytes.allSatisfy { [9, 10, 13, 32].contains($0) }
    }

    var decodedBytes: Data? {
        guard !storedSeparately else { return nil }
        return MailMIMEText.transfer(bytes, encoding: headers["content-transfer-encoding"]?.lowercased() ?? "")
    }

    func readableBody(allowHTML: Bool = true) -> String? {
        guard !attachment else { return nil }
        if type == "text/plain" || (allowHTML && type == "text/html") {
            guard let decodedBytes, let text = MailMIMEText.string(decodedBytes, charset: parameters["charset"]) else {
                return nil
            }
            let rendered = type == "text/html" ? MailHTMLText.plainText(fromHTML: text) : text
            let normalized = rendered.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return normalized.isEmpty ? nil : normalized
        }
        switch type {
        case "multipart/alternative":
            return children.lazy.compactMap { $0.readableBody(allowHTML: false) }.first
                ?? (allowHTML ? children.lazy.compactMap { $0.readableBody() }.first : nil)
        case "multipart/related":
            let root = parameters["start"].map { id in children.first { $0.headers["content-id"] == id } }
                ?? children.first
            return root?.readableBody(allowHTML: allowHTML)
        case "multipart/signed": return children.first?.readableBody(allowHTML: allowHTML)
        case "multipart/encrypted": return nil
        default: return children.lazy.compactMap { $0.readableBody(allowHTML: allowHTML) }.first
        }
    }

    func attachments(part: String) -> [MailInlineAttachment] {
        if attachment {
            return [MailInlineAttachment(part: part, name: filename, bytes: decodedBytes)]
        }
        return children.enumerated().flatMap { offset, child in
            child.attachments(part: part.isEmpty ? "\(offset + 1)" : "\(part).\(offset + 1)")
        }
    }
}

struct MailInlineAttachment {
    let part: String
    let name: String?
    let bytes: Data?
}

struct MailMessageContent {
    static let maximumBytes = 32 * 1_024 * 1_024
    private let root: MailMIMEPart

    var subject: String? { root.headers["subject"].map(MailMIMEText.header) }
    var body: String? { root.readableBody() }
    var attachments: [MailInlineAttachment] { root.attachments(part: root.children.isEmpty ? "1" : "") }

    init(emlx: Data, expectedMessageID: String?) throws {
        guard emlx.count <= Self.maximumBytes else { throw MailLocalError.tooLarge }
        guard let newline = emlx.prefix(24).firstIndex(of: 10),
              let line = String(data: emlx[..<newline], encoding: .ascii) else { throw MailLocalError.invalidMessage }
        let prefix = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard prefix.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(prefix), length > 0,
              length <= emlx.endIndex - newline - 1 else { throw MailLocalError.invalidMessage }
        var parser = MailMIMEParser()
        root = try parser.parse(emlx[(newline + 1)..<(newline + 1 + length)])
        if let expectedMessageID,
           root.headers["message-id"].map(Self.normalizedMessageID) != Self.normalizedMessageID(expectedMessageID) {
            throw SmithError(code: "message_id_mismatch", message: "The local Email does not match the Envelope Index.")
        }
    }

    static func normalizedMessageID(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">") { return String(trimmed.dropFirst().dropLast()) }
        return trimmed
    }
}

private struct MailMIMEParser {
    private var remainingParts = 1_024
    private static let parameter = try? NSRegularExpression(
        pattern: #";\s*([^=;\s]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))"#
    )

    mutating func parse(_ data: Data, depth: Int = 0) throws -> MailMIMEPart {
        guard depth <= 32, remainingParts > 0 else { throw MailLocalError.invalidMessage }
        remainingParts -= 1
        let (fields, bytes) = try Self.headerBlock(data)
        let (type, parameters) = Self.structure(fields["content-type"] ?? "text/plain")
        let (disposition, attributes) = Self.structure(fields["content-disposition"] ?? "")
        let filename = (attributes["filename"] ?? parameters["name"]).map(MailMIMEText.header)
        let attachment = disposition == "attachment" || filename != nil || type == "message/rfc822"
        var children: [MailMIMEPart] = []
        if !attachment, type.hasPrefix("multipart/"), let boundary = parameters["boundary"], !boundary.isEmpty {
            for child in try Self.split(bytes, boundary: boundary) {
                children.append(try parse(child, depth: depth + 1))
            }
        }
        return MailMIMEPart(headers: fields, type: type, parameters: parameters, filename: filename,
                            attachment: attachment, bytes: bytes, children: children)
    }

    private static func headerBlock(_ data: Data) throws -> ([String: String], Data) {
        let prefix = data.prefix(256 * 1_024)
        let crlf = prefix.range(of: Data("\r\n\r\n".utf8))
        let lineFeeds = prefix.range(of: Data("\n\n".utf8))
        if data.first == 10 { return ([:], data.dropFirst()) }
        if data.starts(with: [13, 10]) { return ([:], data.dropFirst(2)) }
        guard let separator = [crlf, lineFeeds].compactMap({ $0 }).min(by: { $0.lowerBound < $1.lowerBound }) else {
            throw MailLocalError.invalidMessage
        }
        let block = (String(data: data[..<separator.lowerBound], encoding: .utf8) ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
        var fields: [String: String] = [:]
        var current: String?
        for line in block.split(separator: "\n") {
            if line.first == " " || line.first == "\t" {
                guard let current else { throw MailLocalError.invalidMessage }
                fields[current, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { throw MailLocalError.invalidMessage }
            let name = line[..<colon].lowercased()
            if fields[name] != nil, name == "message-id" || name.hasPrefix("content-") {
                throw MailLocalError.invalidMessage
            }
            current = name
            fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (fields, data[separator.upperBound...])
    }

    private static func structure(_ value: String) -> (String, [String: String]) {
        let type = value.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        guard let parameter else { return (type, [:]) }
        var parameters: [String: String] = [:]
        for match in parameter.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let key = Range(match.range(at: 1), in: value) else { continue }
            if let quoted = Range(match.range(at: 2), in: value) {
                parameters[value[key].lowercased()] = value[quoted].replacingOccurrences(
                    of: #"\\(.)"#, with: "$1", options: .regularExpression
                )
            } else if let literal = Range(match.range(at: 3), in: value) {
                parameters[value[key].lowercased()] = value[literal].trimmingCharacters(in: .whitespaces)
            }
        }
        return (type, parameters)
    }

    private static func split(_ data: Data, boundary: String) throws -> [Data] {
        let marker = Data(("--" + boundary).utf8)
        var parts: [Data] = []
        var start: Int?
        var position = data.startIndex
        while position < data.endIndex {
            let end = data[position...].firstIndex(of: 10) ?? data.endIndex
            var line = data[position..<end]
            while let last = line.last, last == 13 || last == 32 || last == 9 { line = line.dropLast() }
            let closing = line.count == marker.count + 2 && line.starts(with: marker)
                && line.suffix(2).elementsEqual([45, 45])
            if closing || line == marker {
                if let start {
                    guard parts.count < 1_024 else { throw MailLocalError.invalidMessage }
                    var contentEnd = position
                    if contentEnd > start, data[contentEnd - 1] == 10 { contentEnd -= 1 }
                    if contentEnd > start, data[contentEnd - 1] == 13 { contentEnd -= 1 }
                    // Preserve the header separator in an empty attachment.
                    let child = data[start..<contentEnd]
                    let lastLine = data[start..<position]
                    let separator = child.range(of: Data("\n\n".utf8))
                        ?? child.range(of: Data("\r\n\r\n".utf8))
                    parts.append(separator == nil ? lastLine : child)
                }
                if closing { return parts }
                start = end + 1
            }
            position = end + 1
        }
        throw MailLocalError.invalidMessage
    }
}
