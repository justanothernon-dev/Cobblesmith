import Foundation
import SmithIdentity
import Testing

extension HandleKeysAndContactQueryMatcherTests {
    @Test("S-15: MessagesHandle alias is deleted and callers use HandleKeys directly")
    func s15_directHandleKeysWithoutMessagesHandle() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let deletedAlias = root.appendingPathComponent("Sources/CobbleMessages/MessagesHandle.swift")
        #expect(!FileManager.default.fileExists(atPath: deletedAlias.path))

        for dir in ["Sources", "Tests"] {
            let dirURL = root.appendingPathComponent(dir, isDirectory: true)
            let enumerator = FileManager.default.enumerator(at: dirURL, includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift",
                      url.lastPathComponent != "MessagesSlice5IdentityLockedTests.swift",
                      url.lastPathComponent != "MessagesSlice5LockedAcceptanceTests.swift" else { continue }
                let source = try String(contentsOf: url, encoding: .utf8)
                #expect(!source.contains("MessagesHandle"), "Stale MessagesHandle in \(url.lastPathComponent)")
            }
        }

        #expect(Set(HandleKeys.keys("(415) 555-0101")) == Set(["+14155550101", "14155550101", "4155550101"]))
        #expect(HandleKeys.looksLikeHandle("sample@example.com"))
    }
}
