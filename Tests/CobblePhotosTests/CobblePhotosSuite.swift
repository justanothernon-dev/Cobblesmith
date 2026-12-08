import Testing

/// Serialized so Photos' 128 tests do not starve 3-vCPU CI runners' cooperative thread pool;
/// the obsolete 16s startup sleep was removed since SwiftPM 6.4 runs each test target sequentially.
@Suite("CobblePhotos", .serialized)
enum CobblePhotosSuite {
    @Suite("Photos Stage 1 Permissions, Schema Bands, and WAL SQLite Acceptance")
    struct PhotosStage1AcceptanceTests {}

    @Suite("Photos Stage 1 Discovery, Visibility, Albums, Pagination, and CLI Acceptance")
    struct PhotosStage1CatalogAcceptanceTests {}

    @Suite("Photos Stage 2 People, Pets, Places, Shared Albums, and Search Labels Acceptance")
    struct PhotosStage2DecodersAcceptanceTests {}

    @Suite("Photos Stage 2 Export Variants, iCloud Downloads, and Path Safety Acceptance")
    struct PhotosStage2ExportAcceptanceTests {}

    @Suite("Photos Stage 2 Import Pairing, Deduplication, Metadata Edits, and Albums Acceptance")
    struct PhotosStage2WritesAcceptanceTests {}

    @Suite("Photos Stage 3 Native Shipped Skill, Docs, Notices, and Installer Packaging Acceptance")
    struct PhotosStage3SkillAndDocsAcceptanceTests {}

    @Suite("Photo Library read edge cases")
    struct PhotosSchemaResolverTests {}

    @Suite("Photos decoder regressions")
    struct PhotosDecodersUnitTests {}

    @Suite("Photos export path safety and staging")
    struct PhotosExportUnitTests {}

    struct PhotosWritesUnitTests {}

    struct PhotosHardeningUnitTests {}

    struct PhotosLibraryBridgeTests {}

    @Suite("Photos export resource completeness and adapter errors")
    struct PhotosExportReviewTests {}

    @Suite("Photo Library rich read review regressions")
    struct PhotosRichReadReviewTests {}

    @Suite("Photos query scope, file-size filters, and size sorting acceptance")
    struct PhotosQueryScopeSizeAcceptanceTests {}

    @Suite("Photos unnamed Face Clusters in people, query, and get acceptance")
    struct PhotosUnnamedClustersAcceptanceTests {}

    @Suite("Photos duplicates audit, hash verification, and perceptual groups acceptance")
    struct PhotosDuplicatesAcceptanceTests {}

    @Suite("Photos deduplicated face crop export acceptance")
    struct PhotosFaceCropExportAcceptanceTests {}

    @Suite("Photos audit, Face Cluster skill, glossary, and CLI help acceptance")
    struct PhotosAuditDocsAcceptanceTests {}
}
