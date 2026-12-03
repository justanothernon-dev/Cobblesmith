import CoreFoundation
import Foundation

enum MailMIMEText {
    private static let encodedWord = try? NSRegularExpression(
        pattern: #"=\?([^?\s]{1,75})\?([bBqQ])\?([^?\s]{1,75})\?="#
    )

    static func header(_ value: String) -> String {
        guard value.contains("=?"), let encodedWord else { return value }
        var output = ""
        var cursor = value.startIndex
        var followsWord = false
        for match in encodedWord.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let word = Range(match.range, in: value), let charset = Range(match.range(at: 1), in: value),
                  let encoding = Range(match.range(at: 2), in: value),
                  let payload = Range(match.range(at: 3), in: value) else { continue }
            let base64 = value[encoding].lowercased() == "b"
            let source = base64 ? String(value[payload]) : value[payload].replacingOccurrences(of: "_", with: " ")
            guard let bytes = transfer(Data(source.utf8), encoding: base64 ? "base64" : "quoted-printable"),
                  let decoded = string(bytes, charset: String(value[charset].prefix { $0 != "*" })) else { continue }
            let gap = value[cursor..<word.lowerBound]
            if !followsWord || !gap.allSatisfy(\.isWhitespace) { output += gap }
            output += decoded
            cursor = word.upperBound
            followsWord = true
        }
        return output + value[cursor...]
    }

    static func string(_ data: Data, charset: String?) -> String? {
        guard let charset, !charset.isEmpty else { return String(data: data, encoding: .utf8) }
        let identifier = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        if identifier != kCFStringEncodingInvalidId {
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(identifier))
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return String(data: data, encoding: .utf8)
    }

    static func transfer(_ bytes: Data, encoding: String) -> Data? {
        switch encoding {
        case "base64": return Data(base64Encoded: bytes, options: .ignoreUnknownCharacters)
        case "quoted-printable": return quotedPrintable(bytes)
        case "", "7bit", "8bit", "binary": return bytes
        default: return nil
        }
    }

    private static func quotedPrintable(_ bytes: Data) -> Data {
        var decoded = Data()
        decoded.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == 61, index + 1 < bytes.endIndex {
                if bytes[index + 1] == 10 {
                    index += 2
                    continue
                }
                if index + 2 < bytes.endIndex {
                    let first = bytes[index + 1]
                    let second = bytes[index + 2]
                    if first == 13, second == 10 {
                        index += 3
                        continue
                    }
                    if let high = hex(first), let low = hex(second) {
                        decoded.append(high * 16 + low)
                        index += 3
                        continue
                    }
                }
            }
            decoded.append(byte)
            index += 1
        }
        return decoded
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }
}
