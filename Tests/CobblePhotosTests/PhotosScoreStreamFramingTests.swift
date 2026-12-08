import CobblePhotos
import Foundation
import SmithMLContract
import Testing

extension CobblePhotosSuite {
    @Suite("Photos score streaming: one request line and one reply line per preview batch")
    struct PhotosScoreStreamFramingTests {
        @Test("S-05: 70 Media Assets become 3 single-line requests, each batch directory gone before the next")
        func seventyAssetsFrameAsThreeLines() async throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-score-stream")
            defer { try? FileManager.default.removeItem(at: root) }
            let ids = (1...70).map { String(format: "72000000-0000-0000-0000-%012d", $0) }
            let hash = PhotoLabelScoreItem.computeLabelSetHash(labels: ["receipt"])
            let newline = UInt8(ascii: "\n")
            var requestLines: [Data] = []
            var earlierDirectories: [URL] = []
            var earlierStillPresent: [Bool] = []

            let items = try await PhotosScoreBatchRunner(temporaryRoot: root).run(ids: ids) { batch, directory in
                earlierStillPresent += earlierDirectories.map { FileManager.default.fileExists(atPath: $0.path) }
                earlierDirectories.append(directory)
                let request = PhotosScoreRequest(inputs: batch.map {
                    PhotoPreviewScoreInput(
                        mediaAssetId: $0, previewPath: directory.appendingPathComponent("\($0).jpg").path
                    )
                })
                let requestLine = try JSONEncoder().encode(request)
                requestLines.append(requestLine)
                let sent = try JSONDecoder().decode(PhotosScoreRequest.self, from: requestLine)
                let replyLine = try JSONEncoder().encode(PhotosScoreBatchReply(results: sent.inputs.map {
                    PhotoLabelScoreItem(
                        mediaAssetId: $0.mediaAssetId, label: "receipt", score: 0.9, modelRevision: "524a5a7d",
                        labelSetHash: hash
                    )
                }))
                #expect(!replyLine.contains(newline))
                return try JSONDecoder().decode(PhotosScoreBatchReply.self, from: replyLine).results
            }

            #expect(requestLines.count == 3)
            #expect(requestLines.allSatisfy { !$0.contains(newline) })
            #expect(earlierStillPresent == [false, false, false])
            #expect(items.map(\.mediaAssetId) == ids)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }
}
