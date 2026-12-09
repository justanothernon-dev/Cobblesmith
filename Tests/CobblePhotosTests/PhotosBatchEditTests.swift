@testable import CobblePhotos
import Foundation
import SmithCore
import SmithTestSupport
import Testing

private let firstID = "72000000-0000-0000-0000-000000000001"
private let secondID = "72000000-0000-0000-0000-000000000002"
private let absentID = "72000000-0000-0000-0000-000000000009"

private func parse(_ text: String) throws -> [PhotosBatchEditItem] {
    try PhotosBatchEditParser.parse(Data(text.utf8))
}

private func refusal(_ text: String) -> SmithError? {
    #expect(throws: SmithError.self) { try parse(text) }
}

@Suite("Photos per-asset JSONL edit parsing")
struct PhotosBatchEditTests {
    @Test("every allowed key is read and omitted keys stay unset")
    func readsAllKeys() throws {
        let items = try parse("""
            {"id":"\(firstID)","caption":"Ticket","rating":4,"favorite":false,"hidden":true,\
            "creationDate":"2026-05-01T08:00:00Z","location":"40.7,-74.0",\
            "addKeywords":["receipt"],"removeKeywords":["draft"]}\r

            {"id":"\(secondID)","clearCaption":true,"clearLocation":true,"clearKeywords":true}
            """)
        #expect(items == [
            PhotosBatchEditItem(
                id: firstID, caption: "Ticket", rating: 4, favorite: false, hidden: true,
                creationDate: "2026-05-01T08:00:00Z", location: "40.7,-74.0",
                addKeywords: ["receipt"], removeKeywords: ["draft"]
            ),
            PhotosBatchEditItem(id: secondID, clearCaption: true, clearLocation: true, clearKeywords: true)
        ])
    }

    @Test("an invalid line is a usage error that names its line", arguments: [
        (#""bogusKey":1"#, "bogusKey"),
        (#""caption":"hi","clearCaption":true"#, "caption"),
        (#""location":"0,0","clearLocation":true"#, "location"),
        (#""clearKeywords":true,"addKeywords":["a"]"#, "clearKeywords"),
        (#""clearKeywords":true,"removeKeywords":["a"]"#, "clearKeywords"),
        (#""rating":7"#, "rating"),
        (#""rating":-1"#, "rating"),
        (#""rating":true"#, "rating"),
        (#""favorite":1"#, "favorite"),
        (#""addKeywords":"receipt""#, "addKeywords"),
        (#""caption":null"#, "caption"),
        (#""caption":"""#, "clearCaption"),
        (#""creationDate":"yesterday""#, "date"),
        (#""location":"north""#, "location"),
        (#""clearCaption":false,"addKeywords":[]"#, "at least one field")
    ])
    func rejectsInvalidFields(fields: String, mentions: String) {
        let error = refusal("\n{\"id\":\"\(firstID)\",\(fields)}")
        #expect(error?.code == "usage_error")
        #expect(error?.exitCode == .usageError)
        #expect(error?.message.contains("line 2") == true, "\(error?.message ?? "")")
        #expect(error?.message.contains(mentions) == true, "\(error?.message ?? "")")
    }

    @Test("a line without a usable id or a JSON object is refused", arguments: [
        #"{"favorite":true}"#, #"{"id":"","favorite":true}"#, #"{"id":"  ","favorite":true}"#,
        #"{"id":7,"favorite":true}"#, #"["a"]"#, "not json"
    ])
    func rejectsInvalidShape(line: String) {
        let error = refusal(line)
        #expect(error?.code == "usage_error")
        #expect(error?.message.contains("line 1") == true, "\(error?.message ?? "")")
    }

    @Test("two spellings of one Media Asset ID are a duplicate")
    func rejectsDuplicateCanonicalID() {
        let uuid = "ABCDEF00-0000-0000-0000-000000000001"
        let error = refusal("""
            {"id":"\(uuid.lowercased())","favorite":true}
            {"id":"\(uuid)/L0/001","rating":5}
            """)
        #expect(error?.code == "usage_error")
        #expect(error?.message.contains("line 2") == true, "\(error?.message ?? "")")
    }

    @Test("empty, oversized, and over-500-line input is refused")
    func enforcesBounds() throws {
        let lines = (1...501).map {
            "{\"id\":\"\(String(format: "72000000-0000-0000-0000-%012d", $0))\",\"favorite\":true}"
        }
        #expect(try parse(lines.prefix(500).joined(separator: "\n") + "\n").count == 500)
        #expect(refusal(lines.joined(separator: "\n"))?.code == "usage_error")
        #expect(refusal("")?.code == "usage_error")
        #expect(refusal("\n  \n")?.code == "usage_error")
        let oversized = lines[0] + String(repeating: " ", count: 4 * 1024 * 1024)
        #expect(refusal(oversized)?.message.contains("4 MiB") == true)
    }
}

extension PhotosBatchEditTests {
    private func withLibrary(
        assets: [PhotoEngineAssetRecord],
        _ body: (PhotosService, FixturePhotosLibraryEngine) async throws -> Void
    ) async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-batch-edit")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(assets: assets)
        try await body(Stage2WritesSupport.makeService(config: config, engine: engine), engine)
    }

    private var twoAssets: [PhotoEngineAssetRecord] {
        [
            PhotoEngineAssetRecord(id: firstID),
            PhotoEngineAssetRecord(id: secondID, snapshot: PhotoEditableSnapshot(
                isFavorite: false, isHidden: false, creationDate: nil, location: nil,
                caption: "Harbor", rating: nil, keywords: ["boats"]
            ))
        ]
    }

    private var twoLines: String {
        """
        {"id":"\(firstID)","caption":"Train ticket","addKeywords":["receipt"]}
        {"id":"\(secondID)/L0/001","favorite":true}
        """
    }

    @Test("a batch commits each asset's own patch together and keeps omitted fields")
    func batchCommitsPerAssetPatchesOnce() async throws {
        try await withLibrary(assets: twoAssets) { service, engine in
            let page = try await service.editAssetsBatch(try parse(twoLines), libraryPath: nil)
            #expect(engine.applyEditCommits == 1)
            #expect(engine.appliedPatchesLog.map(\.localIdentifier) == [firstID, secondID])
            #expect(engine.appliedPatchesLog.map(\.patch) == [
                try PhotoEditPatch(caption: "Train ticket", addKeywords: ["receipt"]),
                try PhotoEditPatch(favorite: true)
            ])
            #expect(page.results.map(\.id) == [firstID, secondID])
            #expect(page.results.map(\.changedFields) == [["caption", "keywords"], ["favorite"]])
            #expect(page.results[0].before.caption == nil)
            #expect(page.results[0].after.caption == "Train ticket")
            #expect(page.results[0].after.keywords == ["receipt"])
            #expect(page.results[1].before.isFavorite == false)
            #expect(page.results[1].after.isFavorite)
            #expect(page.results[1].after.caption == "Harbor")
            #expect(page.results[1].after.keywords == ["boats"])
        }
    }

    @Test("a missing or locked Media Asset applies nothing to its siblings", arguments: [false, true])
    func unusableTargetAppliesNothing(locked: Bool) async throws {
        let assets = [PhotoEngineAssetRecord(id: firstID)]
            + (locked ? [PhotoEngineAssetRecord(id: absentID, canEditProperties: false)] : [])
        try await withLibrary(assets: assets) { service, engine in
            let items = [
                PhotosBatchEditItem(id: firstID, favorite: true), PhotosBatchEditItem(id: absentID, favorite: true)
            ]
            let error = await #expect(throws: SmithError.self) {
                try await service.editAssetsBatch(items, libraryPath: nil)
            }
            #expect(error?.code == (locked ? "asset_not_editable" : "not_found"))
            #expect(error?.message.contains(absentID) == true)
            #expect(engine.appliedPatchesLog.isEmpty)
            let sibling = try engine.fetchAssets(ids: [firstID]).first
            #expect(sibling?.snapshot.isFavorite == false)
        }
    }

    @Test("operations that skipped the parser are validated again before Photos is touched")
    func serviceRevalidates() async throws {
        let engine = FixturePhotosLibraryEngine(authStatus: .denied)
        let service = PhotosService(libraryEngine: engine)
        let batches = [
            [], [PhotosBatchEditItem(id: firstID)],
            [PhotosBatchEditItem(id: firstID, favorite: true), PhotosBatchEditItem(id: firstID, rating: 1)]
        ]
        for batch in batches {
            let error = await #expect(throws: SmithError.self) {
                try await service.editAssetsBatch(batch, libraryPath: nil)
            }
            #expect(error?.code == "usage_error")
        }
        #expect(engine.appliedPatchesLog.isEmpty)
    }
}

extension PhotosBatchEditTests {
    @Test("the caller reads --jsonl and the Permission Host only receives inline operations")
    func callerReadsJSONL() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        // The Permission Host socket path lives under HOME and must stay short.
        let home = URL(fileURLWithPath: "/tmp/cbe-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("edits.jsonl")
        try Data(twoLines.utf8).write(to: file)
        let host = try await TestPermissionHost.start(executable: cobble, home: home)
        defer { host.stop() }

        // A library that is not the System Photo Library stops every run before PhotoKit changes anything.
        let library = ["--library", home.appendingPathComponent("Other.photoslibrary").path]
        for shape in [["--jsonl", file.path], ["--jsonl=\(file.path)"]] {
            let run = try await host.run(["photos", "edit"] + shape + library)
            // Reaching the library guard proves the forwarded operations parsed and decoded.
            #expect(run.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue, "\(run.stdout)")
        }
        // An empty stdin is read, and refused, by the caller.
        let piped = try await host.run(["photos", "edit", "--jsonl", "-"] + library)
        #expect(piped.exitCode == SmithExitCode.usageError.rawValue, "\(piped.stdout)")
        #expect(piped.stdout.contains("No edits"), "\(piped.stdout)")

        let client = PermissionHostClient(paths: .default(environment: ["HOME": home.path]))
        let smuggled = PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite(domain: "photos"), buildCommit: SmithCore.buildCommit,
            callerCwd: home.path,
            callerInteractiveTTY: false, arguments: ["photos", "edit", "--jsonl", file.path] + library,
            scopeToken: nil
        )
        let refused = await #expect(throws: SmithError.self) { try await client.sendOneShot(smuggled) }
        #expect(refused?.code == "usage_error", "\(String(describing: refused))")
    }

    @Test("--jsonl cannot be combined with another ID source or a shared edit flag", arguments: [
        [firstID], ["--stdin"], ["--ids-from", "ids.txt"], ["--favorite"], ["--no-hidden"],
        ["--date", "2026-05-01T08:00:00Z"], ["--location", "0,0"], ["--clear-location"], ["--caption", "c"],
        ["--clear-caption"], ["--rating", "1"], ["--add-keyword", "a"], ["--remove-keyword", "a"],
        ["--clear-keywords"]
    ])
    func jsonlExcludesOtherInput(extra: [String]) async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let run = try await TestProcess.run(
            executable: cobble, arguments: ["photos", "edit", "--jsonl", "-"] + extra,
            standardInput: .nullDevice
        )
        #expect(run.exitCode == SmithExitCode.usageError.rawValue)
        #expect(run.stdout.contains("--jsonl") || run.stderr.contains("--jsonl"), "\(run.stdout)\(run.stderr)")
    }

    @Test("--dry-run is an unknown option on photos edit", arguments: [
        ["--jsonl", "-"], [firstID, "--favorite"]
    ])
    func dryRunIsRejected(shape: [String]) async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let run = try await TestProcess.run(
            executable: cobble, arguments: ["photos", "edit"] + shape + ["--dry-run"], standardInput: .nullDevice
        )
        #expect(run.exitCode == SmithExitCode.usageError.rawValue)
        #expect(run.stdout.contains("--dry-run") || run.stderr.contains("--dry-run"), "\(run.stdout)\(run.stderr)")
    }
}
