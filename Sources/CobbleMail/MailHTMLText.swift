import Foundation

/// Converts HTML locally using only its text and structure.
enum MailHTMLText {
    private static let paragraphs: Set<String> = ["p", "table", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "hr"]
    private static let lineBreaks: Set<String> = ["br", "div", "tr", "li", "ul", "ol", "dd", "dt", "pre", "section"]
    private static let hidden: Set<String> = ["script", "style", "head", "title", "template", "noscript"]

    static func plainText(fromHTML html: String) -> String {
        var scanner = Scanner(bytes: Array(html.utf8))
        return scanner.text()
    }

    private struct Scanner {
        let bytes: [UInt8]
        var offset = 0
        var output: [UInt8] = []
        var pendingSpace = false

        mutating func text() -> String {
            while offset < bytes.count {
                switch bytes[offset] {
                case 60 where tag(): continue
                case 38 where entity(): continue
                case 9...13, 32:
                    pendingSpace = true
                default:
                    emit([bytes[offset]])
                }
                offset += 1
            }
            return String(bytes: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        mutating func emit(_ literal: some Sequence<UInt8>) {
            if pendingSpace, let last = output.last, last != 10 { output.append(32) }
            pendingSpace = false
            output.append(contentsOf: literal)
        }

        mutating func tag() -> Bool {
            let start = offset + 1
            if bytes[start...].starts(with: "!--".utf8) {
                offset = afterComment(from: start + 3)
                return true
            }
            let closing = start < bytes.count && bytes[start] == 47
            let nameStart = closing ? start + 1 : start
            let end = bytes[nameStart...].prefix(while: Self.isName).endIndex
            let declaration = start < bytes.count && bytes[start] == 33
            guard end > nameStart || declaration else { return false }
            let name = String(bytes: bytes[nameStart..<end], encoding: .ascii)?.lowercased() ?? ""
            offset = afterTag(from: end)
            if !closing, MailHTMLText.hidden.contains(name) {
                offset = afterHidden(name: name, from: offset)
            } else if MailHTMLText.paragraphs.contains(name) {
                lineBreak(2)
            } else if MailHTMLText.lineBreaks.contains(name) {
                lineBreak(1)
            } else if name == "td" || name == "th" {
                pendingSpace = true
            }
            return true
        }

        private static func isName(_ byte: UInt8) -> Bool {
            switch byte {
            case 48...57, 65...90, 97...122, 45, 58: true
            default: false
            }
        }

        private mutating func lineBreak(_ count: Int) {
            pendingSpace = false
            guard !output.isEmpty else { return }
            let existing = output.reversed().prefix { $0 == 10 }.count
            output.append(contentsOf: repeatElement(10, count: max(0, count - existing)))
        }

        private func afterTag(from start: Int) -> Int {
            var quote: UInt8?
            for index in start..<bytes.count {
                let byte = bytes[index]
                if let active = quote {
                    if byte == active { quote = nil }
                } else if byte == 34 || byte == 39 {
                    quote = byte
                } else if byte == 62 {
                    return index + 1
                }
            }
            return bytes.count
        }

        private func afterComment(from start: Int) -> Int {
            for index in start..<bytes.count where bytes[index] == 45 {
                if bytes[index...].starts(with: "-->".utf8) { return index + 3 }
            }
            return bytes.count
        }

        private func afterHidden(name: String, from start: Int) -> Int {
            let marker = Array(("</" + name).utf8)
            for index in start..<bytes.count where bytes[index] == 60 {
                let end = index + marker.count
                guard end < bytes.count, !Self.isName(bytes[end]) else { continue }
                let candidate = bytes[index..<end].map { (65...90).contains($0) ? $0 + 32 : $0 }
                if candidate == marker { return afterTag(from: end) }
            }
            return bytes.count
        }

        private mutating func entity() -> Bool {
            let start = offset + 1
            guard let end = bytes[start...].prefix(12).firstIndex(of: 59),
                  let name = String(bytes: bytes[start..<end], encoding: .ascii),
                  let scalar = MailHTMLText.entityValue(name).flatMap(Unicode.Scalar.init) else { return false }
            if scalar.properties.isWhitespace { pendingSpace = true } else { emit(String(scalar).utf8) }
            offset = end + 1
            return true
        }
    }

    private static func entityValue(_ name: String) -> UInt32? {
        if name.hasPrefix("#x") || name.hasPrefix("#X") { return UInt32(name.dropFirst(2), radix: 16) }
        if name.hasPrefix("#") { return UInt32(name.dropFirst()) }
        return namedEntities[name]
    }

    private static let namedEntities: [String: UInt32] = [
        "amp": 0x26, "lt": 0x3C, "gt": 0x3E, "quot": 0x22, "apos": 0x27, "nbsp": 0xA0, "ensp": 0x20, "emsp": 0x20,
        "thinsp": 0x20, "zwnj": 0x200C, "zwj": 0x200D, "shy": 0xAD, "ndash": 0x2013, "mdash": 0x2014,
        "hellip": 0x2026, "lsquo": 0x2018, "rsquo": 0x2019, "ldquo": 0x201C, "rdquo": 0x201D, "laquo": 0xAB,
        "raquo": 0xBB, "bull": 0x2022, "middot": 0xB7, "copy": 0xA9, "reg": 0xAE, "trade": 0x2122, "euro": 0x20AC,
        "pound": 0xA3, "yen": 0xA5, "cent": 0xA2, "deg": 0xB0, "times": 0xD7, "divide": 0xF7, "eacute": 0xE9,
        "egrave": 0xE8, "ecirc": 0xEA, "euml": 0xEB, "agrave": 0xE0, "aacute": 0xE1, "acirc": 0xE2, "auml": 0xE4,
        "ccedil": 0xE7, "ocirc": 0xF4, "oacute": 0xF3, "ouml": 0xF6, "ucirc": 0xFB, "ugrave": 0xF9, "uacute": 0xFA,
        "uuml": 0xFC, "icirc": 0xEE, "iacute": 0xED, "iuml": 0xEF, "ntilde": 0xF1, "szlig": 0xDF, "Eacute": 0xC9,
        "Egrave": 0xC8, "Agrave": 0xC0, "Ccedil": 0xC7, "rarr": 0x2192, "larr": 0x2190, "check": 0x2713
    ]

}
