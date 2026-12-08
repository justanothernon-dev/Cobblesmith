@testable import cobble
import CobblePhotos
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Direct photo classification")
struct ClassifyPhotoIDTests {
    let question = ["classify", "--schema", "noul", "--question", "Receipt?"]

    @Test func photoScopeIsReadOnly() throws {
        let registry = DomainRegistry()
        CobblePhotosDomain.register(in: registry)
        for flag in [["--photo-id", "ABC"], ["--photo-id=ABC", "--direct"]] {
            let arguments = question + flag
            #expect(CommandScope.descriptor(arguments, registry: registry)?.id == "photos")
            let request = try #require(CommandScope.accessRequest(arguments, registry: registry))
            #expect(request.domainId == "photos")
            #expect(request.requiredLevel == "r")
        }
        #expect(CommandScope.descriptor(["classify", "--text", "hi"], registry: registry) == nil)
        #expect(CommandScope.descriptor(question + ["--", "--photo-id"], registry: registry) == nil)
        #expect(CommandScope.accessRequest(question + ["--text", "--photo-id"], registry: registry) == nil)
    }

    @Test func onlySuccessfulClassificationsBecomeAlbumIDs() throws {
        let page = Data(#"{"results":[{"id":"A","error":null},{"id":"B","error":{"code":"missing"}},{"id":"C"}]}"#.utf8)
        #expect(try PhotosBatchIDParser.parse(page).ids == ["A", "C"])
    }

    @Test func skipsFailedClassificationLines() throws {
        let lines = """
        {"id":"A","error":{"code":"not_found"}}
        {"id":"B","error":null}
        """
        #expect(try PhotosBatchIDParser.parse(Data(lines.utf8)).ids == ["B"])
    }

    @Test func tokenWithoutPhotosIsDeniedInBothModes() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let token = ScopeToken.generate()
        let url = ScopeStore.defaultURL(environment: ["HOME": home.path])
        try ScopeStore(url: url).mutate { document in
            document.scopes["contacts-only"] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(token), createdAt: "2026-01-01T00:00:00Z",
                domains: ["contacts": ScopeDomainRule(level: "r")]
            )
        }
        let binary = try TestCLI.executable()
        for mode in [[], ["--direct"]] {
            let result = try await TestCLI.runIsolated(
                binary, question + ["--photo-id", "A"] + mode, home: home.path,
                environment: ["COBBLE_SCOPE_TOKEN": token]
            )
            #expect(result.exitCode == 4)
            #expect(result.stdout.contains(#""code":"scope_denied""#))
        }
    }

    @Test func parsesCanonicalIDsInFirstSeenOrder() throws {
        let command = try #require(Cobble.parseAsRoot(question + [
            "--photo-id", " c0ffee/L0/001, ,cafe ", "--photo-id", "C0FFEE", "--max-size", "1024"
        ]) as? Classify)
        #expect(command.contract.input.photoIds == ["C0FFEE", "CAFE"])
        #expect(command.contract.input.maxSize == 1024)
        let limit = (1...500).map(String.init).joined(separator: ",")
        let full = try #require(Cobble.parseAsRoot(question + ["--photo-id", limit]) as? Classify)
        #expect(full.contract.input.photoIds.count == 500)
        #expect(full.contract.input.maxSize == 512)
    }

    @Test func rejectsInvalidPhotoInputs() {
        let tooMany = (1...501).map(String.init).joined(separator: ",")
        for arguments in [
            ["--photo-id", " , "], ["--photo-id", tooMany], ["--photo-id", "A", "--max-size", "0"],
            ["--photo-id", "A", "--max-size", "1025"], ["--photo-id", "A", "--text", "hi"],
            ["--photo-id", "A", "--image", "x"], ["--photo-id", "A", "--text-file", "x"],
            ["--photo-id", "A", "--jsonl", "-"]
        ] {
            #expect(throws: (any Error).self) { try Cobble.parseAsRoot(question + arguments) }
        }
        for arguments in [["--photo-id", "A"], ["--schema", "choice", "--photo-id", "A"]] {
            #expect(throws: (any Error).self) { try Cobble.parseAsRoot(["classify"] + arguments) }
        }
    }

    @Test func isolatesFailedExportsAndPipesOnlySuccesses() async throws {
        let ids = (1...33).map(String.init)
        var directories: [URL] = []
        var batches: [[String]] = []
        let result = try await PhotoClassification.run(ids: ids) { requested, directory in
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            #expect(attributes[.posixPermissions] as? Int == 0o700)
            if requested.count == 32 || requested == ["33"] {
                if let previous = directories.last { #expect(!FileManager.default.fileExists(atPath: previous.path)) }
                directories.append(directory)
            }
            if requested.contains("2") { throw SmithError(code: "not_found", message: "Missing", exitCode: .notFound) }
            return requested.map { id in
                PhotoExportReceipt(id: id, variant: .preview, files: [
                    PhotoExportedFile(role: "preview", path: directory.appendingPathComponent(id).path,
                                      byteCount: 1, sha256: "digest")
                ])
            }
        } classify: { previews in
            batches.append(previews.map(\.id))
            return previews.map { preview in
                ClassifyBatchResultItem(id: preview.id, result: ClassifyResult(
                    kind: .noul, winner: "yes", probabilities: ["yes": 1, "no": 0],
                    bucket: "E256", modelRevision: "test"
                ))
            }
        }
        struct Page: Decodable { let results: [ClassifyBatchResultItem] }
        let items = try JSONDecoder().decode(Page.self, from: result.stdout).results
        #expect(result.exitCode == 5)
        #expect(items.map(\.id) == ids)
        #expect(items[1].error?.code == "not_found")
        #expect(batches.map(\.count) == [31, 1])
        #expect(try PhotosBatchIDParser.parse(result.stdout).ids == ids.filter { $0 != "2" })
        #expect(directories.count == 2)
        #expect(directories.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func individualExportIOFailureKeepsOtherIDs() async throws {
        let result = try await PhotoClassification.run(ids: ["A", "B"]) { ids, _ in
            if ids.contains("B") { throw CocoaError(.fileWriteUnknown) }
            return [PhotoExportReceipt(id: "A", variant: .preview, files: [
                PhotoExportedFile(role: "preview", path: "A.jpg", byteCount: 1, sha256: "test")
            ])]
        } classify: { previews in
            previews.map { preview in
                ClassifyBatchResultItem(id: preview.id, result: ClassifyResult(
                    kind: .noul, probabilities: [:], bucket: "E256", modelRevision: "test"
                ))
            }
        }
        #expect(result.exitCode == 5)
        #expect(try PhotosBatchIDParser.parse(result.stdout).ids == ["A"])
    }

    @Test func removesStagingWhenExportIsDenied() async throws {
        var staging: URL?
        do {
            _ = try await PhotoClassification.run(ids: ["A"]) { _, directory in
                staging = directory
                try Data([1]).write(to: directory.appendingPathComponent("preview.jpg"))
                throw SmithError.scopeDenied("Photos access denied")
            } classify: { _ in
                Issue.record("A denied export must never reach the classifier")
                return []
            }
            Issue.record("Expected scope denial")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
        let directory = try #require(staging)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
