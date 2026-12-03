import Foundation
import Testing

@Suite("CobblePhotos", .serialized)
enum CobblePhotosSuite {
    private static let launchInstant = ContinuousClock.now

    static func awaitCIHeadroom() async throws {
        guard ProcessInfo.processInfo.environment["CI"] != nil else { return }
        let deadline = launchInstant.advanced(by: .seconds(16))
        let now = ContinuousClock.now
        if now < deadline {
            try await Task.sleep(for: now.duration(to: deadline))
        }
    }

    @Suite("Photos Stage 1 Permissions, Schema Bands, and WAL SQLite Acceptance")
    struct PhotosStage1AcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos Stage 1 Discovery, Visibility, Albums, Pagination, and CLI Acceptance")
    struct PhotosStage1CatalogAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos Stage 2 People, Pets, Places, Shared Albums, and Search Labels Acceptance")
    struct PhotosStage2DecodersAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos Stage 2 Export Variants, iCloud Downloads, and Path Safety Acceptance")
    struct PhotosStage2ExportAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos Stage 2 Import Pairing, Deduplication, Metadata Edits, and Albums Acceptance")
    struct PhotosStage2WritesAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos Stage 3 Native Shipped Skill, Docs, Notices, and Installer Packaging Acceptance")
    struct PhotosStage3SkillAndDocsAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photo Library read edge cases")
    struct PhotosSchemaResolverTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos decoder regressions")
    struct PhotosDecodersUnitTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos export path safety and staging")
    struct PhotosExportUnitTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    struct PhotosWritesUnitTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    struct PhotosHardeningUnitTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    struct PhotosLibraryBridgeTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos export resource completeness and adapter errors")
    struct PhotosExportReviewTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photo Library rich read review regressions")
    struct PhotosRichReadReviewTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos query scope, file-size filters, and size sorting acceptance")
    struct PhotosQueryScopeSizeAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos unnamed Face Clusters in people, query, and get acceptance")
    struct PhotosUnnamedClustersAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos duplicates audit, hash verification, and perceptual groups acceptance")
    struct PhotosDuplicatesAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos deduplicated face crop export acceptance")
    struct PhotosFaceCropExportAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }

    @Suite("Photos audit, Face Cluster skill, glossary, and CLI help acceptance")
    struct PhotosAuditDocsAcceptanceTests {
        init() async throws { try await CobblePhotosSuite.awaitCIHeadroom() }
    }
}
