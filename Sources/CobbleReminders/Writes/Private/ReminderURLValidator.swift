import Darwin
import Foundation

/// Rich-link URL validator blocking local, script and private-network targets while allowing public web and safe
/// app links.
public enum ReminderURLValidator {
    private static let blocked: Set<String> = [
        "about", "afp", "blob", "data", "file", "ftp", "ftps", "javascript", "nfs", "sftp", "smb",
        "ssh", "telnet", "vbscript", "vnc", "ws", "wss"
    ]

    private static let safeAppSchemes: Set<String> = [
        "applenotes", "bear", "calshow", "craftdocs", "cursor", "devonthink", "drafts", "facetime",
        "facetime-audio", "fantastical", "figma", "goodnotes", "linear", "mailto", "maps", "message",
        "messages", "notes", "notion", "obsidian", "omnifocus", "raycast", "shortcuts", "slack", "sms",
        "tel", "things", "vscode", "x-apple-reminderkit", "x-devonthink-item", "zoommtg"
    ]

    public static func validate(_ value: String) throws -> String {
        let error = RemindersChecks.usage("invalid_url", "Use a public web URL or an app link.")
        guard value.rangeOfCharacter(from: .controlCharacters) == nil,
            !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
            let url = URL(string: value), let scheme = url.scheme?.lowercased(),
            !blocked.contains(scheme), value.count > scheme.count + 1
        else { throw error }
        guard ["http", "https"].contains(scheme) else {
            guard safeAppSchemes.contains(scheme) else { throw error }
            return value
        }
        guard let parts = URLComponents(string: value), url.user == nil, url.password == nil,
            parts.port.map({ (1...65535).contains($0) }) ?? true,
            var host = parts.host?.lowercased()
        else { throw error }
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host != "localhost", !host.hasSuffix(".localhost"), !host.hasSuffix(".local"),
            isPublicHost(host)
        else { throw error }
        return value
    }

    private static func isPublicHost(_ host: String) -> Bool {
        var address = in_addr()
        if inet_aton(host, &address) == 1 {
            let bits = UInt32(bigEndian: address.s_addr)
            let first = bits >> 24
            let second = bits >> 16 & 255
            return ![0, 10, 127].contains(first) && first < 224
                && !(first == 100 && (64...127).contains(second))
                && !(first == 169 && second == 254) && !(first == 172 && (16...31).contains(second))
                && !(first == 192 && second == 168)
                && !(first == 198 && [18, 19].contains(second))
                && ![0xC00000, 0xC00002, 0xC63364, 0xCB0071, 0xC05863].contains(bits >> 8)
        }
        if host.contains(":") {
            let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            var address = in6_addr()
            guard inet_pton(AF_INET6, literal, &address) == 1 else { return false }
            return withUnsafeBytes(of: address) { bytes in
                let protocolAssignment = bytes.starts(with: [0x20, 0x01]) && bytes[2] < 2
                let documentation = bytes.starts(with: [0x20, 0x01, 0x0D, 0xB8])
                    || (bytes.starts(with: [0x3F, 0xFF]) && bytes[2] < 16)
                return bytes[0] & 0xE0 == 0x20 && !protocolAssignment && !documentation
                    && !bytes.starts(with: [0x20, 0x02])
            }
        }
        guard
            host.contains(".")
                && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                    !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-")
                        && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
                })
        else { return false }
        return resolvesPublicly(host)
    }

    private static func resolvesPublicly(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0, let first else { return false }
        defer { freeaddrinfo(first) }
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            let info = current.pointee
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    info.ai_addr, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0,
                    NI_NUMERICHOST) == 0
            else { return false }
            let bytes = buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:))
            guard let address = String(bytes: bytes, encoding: .utf8), isPublicHost(address) else { return false }
            entry = info.ai_next
        }
        return true
    }
}
