import CobblePhotos
import Foundation
import SmithCore
import SmithMLContract
import Testing

extension CobblePhotosSuite {
    @Suite("Photos score batches, temporary preview cleanup, and review Album piping")
    struct PhotosScoreBatchTests {
        @Test("S-13: each batch of at most 32 Media Assets gets its own 0700 directory, removed before the next")
        func batchesUseOwnerOnlyDirectoriesRemovedBeforeTheNextBatch() async throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-score-batches")
            defer { try? FileManager.default.removeItem(at: root) }
            let ids = (1...70).map { String(format: "72000000-0000-0000-0000-%012d", $0) }
            let recorder = BatchRecorder()

            let items = try await PhotosScoreBatchRunner(temporaryRoot: root).run(ids: ids) { batch, directory in
                try recorder.record(batch, directory)
                return batch
            }

            #expect(items == ids)
            #expect(recorder.sizes == [32, 32, 6])
            #expect(recorder.permissions.allSatisfy { $0 == 0o700 })
            #expect(recorder.names.allSatisfy { $0.hasPrefix(PhotosScoreBatchRunner.directoryPrefix) })
            #expect(recorder.previousStillPresent == [false, false, false])
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }

        @Test("S-13: a scoring failure removes that batch's previews and stops before the next batch")
        func scoringFailureStillRemovesTheBatchDirectory() async throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-score-failure")
            defer { try? FileManager.default.removeItem(at: root) }
            let ids = (1...40).map { "ASSET-\($0)" }
            let recorder = BatchRecorder()

            await #expect(throws: SmithError.self) {
                _ = try await PhotosScoreBatchRunner(temporaryRoot: root).run(ids: ids) { batch, directory in
                    try recorder.record(batch, directory)
                    try Data("jpeg".utf8).write(to: directory.appendingPathComponent("preview.jpg"))
                    throw SmithError(code: "photo_scoring_failed", message: "Scoring failed.")
                } as [String]
            }

            #expect(recorder.sizes == [32])
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }

        @Test("S-13: Label Score JSON selects IDs that a committed album add places in the review Album")
        func labelScoresPipeIntoAlbumAdd() async throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-score-pipe")
            defer { try? FileManager.default.removeItem(at: root) }
            let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
            let engine = FixturePhotosLibraryEngine(
                assets: [PhotoEngineAssetRecord(id: "RECEIPT-1"), PhotoEngineAssetRecord(id: "RECEIPT-2"),
                         PhotoEngineAssetRecord(id: "BOARD-1")],
                albums: [PhotoEngineAlbumRecord(id: "REVIEW", title: "Receipts Review")]
            )
            let service = Stage2WritesSupport.makeService(config: config, engine: engine)
            let hash = PhotoLabelScoreItem.computeLabelSetHash(labels: ["receipt", "whiteboard"])
            let scores = [
                ("RECEIPT-1", "receipt", 0.93), ("RECEIPT-1", "whiteboard", 0.04),
                ("RECEIPT-2", "receipt", 0.81), ("BOARD-1", "receipt", 0.12), ("BOARD-1", "whiteboard", 0.88)
            ].map {
                PhotoLabelScoreItem(
                    mediaAssetId: $0.0, label: $0.1, score: $0.2, modelRevision: "524a5a7d", labelSetHash: hash
                )
            }
            let stdout = try SmithRenderer.renderList(SmithPage(results: scores)).stdout

            // jq '[.results[] | select(.label == "receipt" and .score >= 0.8) | .mediaAssetId] | unique'
            let page = try JSONDecoder().decode(ScorePage.self, from: stdout)
            let picked = Array(Set(
                page.results.filter { $0.label == "receipt" && $0.score >= 0.8 }.map(\.mediaAssetId)
            )).sorted()
            #expect(picked == ["RECEIPT-1", "RECEIPT-2"])
            #expect(String(bytes: stdout, encoding: .utf8)?.contains("degraded") == false)

            let receipt = try await service.addAlbumMembers(album: "Receipts Review", assetIDs: picked)
            #expect(receipt.results.first?.addedIds == picked)
            #expect(try engine.fetchAlbumMembers(albumID: "REVIEW") == picked)
            #expect(engine.appliedPatchesLog.isEmpty)
        }

        @Test("S-13: the preview export reply decodes as canonical Export Receipts")
        func previewExportReplyDecodesAsCanonicalReceipts() throws {
            let receipts = [
                PhotoExportReceipt(id: "ASSET-1", variant: .preview, files: [
                    PhotoExportedFile(role: "preview", path: "/tmp/score/ASSET-1.jpg", byteCount: 4, sha256: "aa")
                ]),
                PhotoExportReceipt(id: "ASSET-2", variant: .preview, degraded: true, files: [
                    PhotoExportedFile(role: "preview", path: "/tmp/score/ASSET-2.jpg", byteCount: 4, sha256: "bb")
                ])
            ]
            let stdout = try SmithRenderer.renderList(SmithPage(results: receipts)).stdout
            let envelope = try #require(try JSONSerialization.jsonObject(with: stdout) as? [String: Any])
            let items = try #require(envelope["results"] as? [[String: Any]])
            #expect(items.map { Set($0.keys) } == [["id", "variant", "files"], ["id", "variant", "degraded", "files"]])
            #expect(try JSONDecoder().decode(ExportPage.self, from: stdout).results == receipts)
        }

        @Test("S-13: a failed preview export stops scoring before the next batch")
        func exportFailureAbortsScoring() async throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-score-export-failure")
            defer { try? FileManager.default.removeItem(at: root) }
            let recorder = BatchRecorder()
            let ids = (1...70).map { "ASSET-\($0)" }
            let error = await #expect(throws: SmithError.self) {
                _ = try await PhotosScoreBatchRunner(temporaryRoot: root).run(ids: ids) { batch, directory in
                    try recorder.record(batch, directory)
                    throw SmithError(code: "photos_permission_required", message: "Photos access is required.",
                                     exitCode: .permissionOrGuardBlocked)
                } as [String]
            }
            #expect(error?.code == "photos_permission_required")
            #expect(recorder.sizes == [32])
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }
}

private struct ScorePage: Decodable {
    let results: [PhotoLabelScoreItem]
}

private struct ExportPage: Decodable {
    let results: [PhotoExportReceipt]
}

/// Records what each batch saw while it ran.
private final class BatchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSizes: [Int] = []
    private var storedPermissions: [Int] = []
    private var storedNames: [String] = []
    private var storedPreviousStillPresent: [Bool] = []
    private var previous: URL?

    var sizes: [Int] { lock.withLock { storedSizes } }
    var permissions: [Int] { lock.withLock { storedPermissions } }
    var names: [String] { lock.withLock { storedNames } }
    var previousStillPresent: [Bool] { lock.withLock { storedPreviousStillPresent } }

    func record(_ batch: [String], _ directory: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        lock.withLock {
            storedSizes.append(batch.count)
            storedPermissions.append(mode & 0o777)
            storedNames.append(directory.lastPathComponent)
            storedPreviousStillPresent.append(previous.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
            previous = directory
        }
    }
}
