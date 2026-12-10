import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("SigLIP 2 zero-shot prompt formatting and safe audio write destinations")
struct SigLIP2ZeroShotPromptUnitTests {
    @Test("Bare labels wrap in SigLIP 2's canonical photo prompt while caption phrases stay unchanged")
    func zeroShotPromptFormatting() {
        #expect(SigLIP2CoreMLTowerLoader.zeroShotPrompt(for: "receipt") == "This is a photo of receipt.")
        #expect(SigLIP2CoreMLTowerLoader.zeroShotPrompt(for: "drinks menu") == "This is a photo of drinks menu.")
        #expect(
            SigLIP2CoreMLTowerLoader.zeroShotPrompt(for: "a photo of a drinks menu")
                == "a photo of a drinks menu"
        )
        #expect(
            SigLIP2CoreMLTowerLoader.zeroShotPrompt(for: "a screenshot of a document")
                == "a screenshot of a document"
        )
        #expect(
            SigLIP2CoreMLTowerLoader.zeroShotPrompt(for: "This is a whiteboard.")
                == "This is a whiteboard."
        )
    }

    @Test("ensureSafeWriteDestination refuses ~/Library/Mail and ~/Library/Messages")
    func refusesAppleMailAndMessagesLibraryPaths() throws {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-safe-dest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }
        let mailDir = fakeHome.appendingPathComponent("Library/Mail", isDirectory: true)
        let messagesDir = fakeHome.appendingPathComponent("Library/Messages", isDirectory: true)
        let safeDir = fakeHome.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: mailDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: messagesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: safeDir, withIntermediateDirectories: true)

        let env = ["HOME": fakeHome.path]
        let mailErr = #expect(throws: SmithError.self) {
            try TranscriptExporter.ensureSafeWriteDestination(
                mailDir.appendingPathComponent("forbidden.wav"),
                environment: env
            )
        }
        #expect(mailErr?.code == "overwrite_refused")

        let msgErr = #expect(throws: SmithError.self) {
            try TranscriptExporter.ensureSafeWriteDestination(
                messagesDir.appendingPathComponent("forbidden.wav"),
                environment: env
            )
        }
        #expect(msgErr?.code == "overwrite_refused")

        try TranscriptExporter.ensureSafeWriteDestination(
            safeDir.appendingPathComponent("allowed.wav"),
            environment: env
        )
    }
}
