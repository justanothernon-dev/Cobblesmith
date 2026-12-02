import AppKit
import Foundation
import GrannyCore
@testable import GrannyPhotos
import Photos
import Synchronization
import Testing

extension GrannyPhotosSuite.PhotosExportReviewTests {
    private func resource(_ role: String) -> PhotoEngineResourceDescriptor {
        PhotoEngineResourceDescriptor(resourceId: role, role: role, filename: role, uti: "public.data")
    }

    @Test func uneditedCurrentKeepsOriginalPair() throws {
        for (companion, isLive) in [("raw_alternate", false), ("paired_video", true)] {
            let record = PhotoEngineAssetRecord(id: "PAIR", isLivePhoto: isLive, isRawPair: !isLive,
                                                resources: [resource("photo"), resource(companion)])
            let files = try PhotosExportCoordinator.selectFiles(record, variant: .current)
            #expect(files.map(\.role) == ["photo", companion])
            #expect(try files == PhotosExportCoordinator.selectFiles(record, variant: .original))
        }
    }

    @Test func editedLivePhotoRequiresAdjustedMotion() {
        for companions in [[], [resource("paired_video")]] {
            let record = PhotoEngineAssetRecord(id: "LIVE", isEdited: true, isLivePhoto: true,
                                                resources: [resource("full_size_photo")] + companions)
            #expect(throws: GrannyError.self) { try PhotosExportCoordinator.selectFiles(record, variant: .current) }
        }
    }

    @Test func exportPermissionFailureIsActionable() {
        let denial = NSError(domain: PHPhotosErrorDomain, code: 3311)
        let error = PhotoKitExportDriver.classify(denial, resource: "Resource photo for Media Asset PAIR")
        #expect(error.code == "photos_permission_required")
        #expect(error.missingPermission == "photos")
        #expect(error.exitCode == .permissionOrGuardBlocked)
    }
}

extension GrannyPhotosSuite.PhotosExportReviewTests {
    @Test func finalResourceFinishingLateCannotPublish() async throws {
        let dir = try Stage2WritesSupport.makeTempDir(prefix: "expired")
        defer { try? FileManager.default.removeItem(at: dir) }
        let record = PhotoEngineAssetRecord(id: "SINGLE", resources: [resource("photo")])
        let clock = Mutex(ContinuousClock.now)
        let export = PhotosExportCoordinator(
            engine: FixturePhotosLibraryEngine(assets: [record]),
            request: PhotosExportRequest(ids: [record.id], outputPath: dir.path, timeoutSeconds: 3),
            directory: PhotosPathSafety.resolvingExistingPrefix(dir),
            now: { clock.withLock { instant in
                defer { instant += .seconds(2) }
                return instant
            } }
        )
        await #expect(throws: PhotoKitExportDriver.timedOut()) { try await export.run(assets: [record]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func companionGetsRemainingTimeout() async throws {
        let dir = try Stage2WritesSupport.makeTempDir(prefix: "export-deadline")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pair = PhotoEngineAssetRecord(id: "PAIR", isRawPair: true, resources: [
            resource("photo"), resource("raw_alternate")
        ])
        let engine = FixturePhotosLibraryEngine(assets: [pair])
        engine.simulatedStreamDelaySeconds = 2
        let clock = Mutex(ContinuousClock.now)
        let export = PhotosExportCoordinator(
            engine: engine, request: PhotosExportRequest(ids: ["PAIR"], outputPath: dir.path, timeoutSeconds: 5),
            directory: PhotosPathSafety.resolvingExistingPrefix(dir),
            now: { clock.withLock { instant in
                defer { instant += .seconds(2) }
                return instant
            } }
        )
        do {
            _ = try await export.run(assets: [pair])
            Issue.record("Expected the companion to exhaust the asset timeout")
        } catch let error as GrannyError {
            #expect(error.code == "icloud_download_timed_out")
        }
        #expect(engine.cancelledResourceRequests == ["PAIR:raw_alternate"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func cloudErrorIdentifiesMissingResource() {
        let resource = "Resource paired_video for Media Asset LIVE"
        let error = PhotoKitExportDriver.classify(NSError(domain: PHPhotosErrorDomain, code: 3164), resource: resource)
        #expect(error.code == "icloud_download_required")
        #expect(error.message.contains(resource))
        #expect(error.remediation?.contains("--download") == true)
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func previewQualityComesFromPhotoKit(degraded: Bool?) throws {
        #expect(try previewResult(degraded: degraded).degraded == (degraded ?? false))
    }

    @Test(arguments: [false, nil] as [Bool?])
    func offlineThumbnailFallbackIsAlwaysDegraded(reported: Bool?) async throws {
        let modes = Mutex<[PHImageRequestOptionsDeliveryMode]>([])
        let result = try await PhotoKitPreviewExporter.render(allowNetwork: false) { mode in
            modes.withLock { $0.append(mode) }
            if mode == .highQualityFormat {
                throw PhotosErrorTranslator.downloadRequired(subject: "preview", remediation: "Pass --download.")
            }
            return try previewResult(degraded: reported)
        }
        #expect(result.degraded)
        #expect(modes.withLock { $0 } == [.highQualityFormat, .fastFormat])
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func directHighQualityPreviewKeepsPhotoKitQuality(reported: Bool?) async throws {
        for allowNetwork in [true, false] {
            let result = try await PhotoKitPreviewExporter.render(allowNetwork: allowNetwork) { mode in
                #expect(mode == .highQualityFormat)
                return try previewResult(degraded: reported)
            }
            #expect(result.degraded == (reported ?? false))
        }
    }

    private func previewResult(degraded: Bool?) throws -> PhotoPreviewRenderResult {
        let bitmap = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = NSImage(cgImage: try #require(bitmap.makeImage()), size: .zero)
        return try PhotoKitPreviewExporter.result(
            image: image, info: degraded.map { [PHImageResultIsDegradedKey: $0] }, resource: "preview",
            allowNetwork: false, downloaded: false
        ).get()
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func missingPreviewOnlyRequiresDownloadWhenInCloud(inCloud: Bool?) {
        let resource = "Resource preview for Media Asset LIVE"
        let info = inCloud.map { [PHImageResultIsInCloudKey: $0] }
        let result = PhotoKitPreviewExporter.result(image: nil, info: info, resource: resource,
                                                    allowNetwork: false, downloaded: false)
        guard case let .failure(error as GrannyError) = result else {
            Issue.record("Expected a classified preview failure")
            return
        }
        #expect(error.code == (inCloud == true ? "icloud_download_required" : "export_failed"))
        if inCloud == true { #expect(error.message.contains(resource)) }
    }
}
