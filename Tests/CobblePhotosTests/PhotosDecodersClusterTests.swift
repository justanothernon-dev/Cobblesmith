import Foundation
import SmithCore
import CobblePhotos
import SQLite3
import Testing

extension CobblePhotosSuite.PhotosDecodersUnitTests {
    @Test("Cluster UUIDs match visible faces while names and legacy IDs match named Persons")
    func clusterQuery() throws {
        try withClusterFixture { service, library, _ in
            let byUUID = try service.query(PhotosQueryRequest(libraryPath: library, person: clusterID.lowercased()))
            #expect(Set(byUUID.results.map(\.id)) == Set((1...5).map(assetID)))
            let named = try service.query(PhotosQueryRequest(libraryPath: library, person: "named subject"))
            #expect(named.results.map(\.id) == [assetID(1)])
            let legacy = try service.query(PhotosQueryRequest(libraryPath: library, person: "legacy-person"))
            #expect(legacy.results.map(\.id) == [assetID(1)])
            for placeholder in ["", "_UNKNOWN_"] {
                let query = try service.query(PhotosQueryRequest(libraryPath: library, person: placeholder))
                #expect(query.results.isEmpty)
            }
        }
    }

    @Test("People decodes a placeholder cluster and maps only recognized verification values",
          arguments: [0, 1, 2, 9])
    func clusterVerification(_ value: Int) throws {
        try withClusterFixture { service, library, writer in
            try PhotosSQLiteTestBuilder.exec(writer, "UPDATE ZPERSON SET ZVERIFIEDTYPE = \(value) WHERE Z_PK = 1;")
            let people = try service.people(libraryPath: library, includeUnnamed: true).results
            let cluster = try #require(people.first)
            #expect(cluster.id == clusterID)
            #expect(cluster.isNamed == false)
            #expect(cluster.fullName == nil)
            #expect(cluster.assetCount == 5)
            #expect(cluster.sampleAssetIds == nil)
            #expect(cluster.verifiedType == [0: "unverified", 1: "user_verified", 2: "graph_verified"][value])
        }
    }

    @Test("Samples favor visible personal assets and choose one asset per perceptual match group")
    func clusterSamples() throws {
        try withClusterFixture { service, library, writer in
            try PhotosSQLiteTestBuilder.exec(writer, """
                ALTER TABLE ZASSET ADD COLUMN ZDUPLICATEPERCEPTUALMATCHINGALBUM INTEGER;
                ALTER TABLE ZASSET ADD COLUMN ZBUNDLESCOPE INTEGER;
                UPDATE ZASSET SET ZDUPLICATEPERCEPTUALMATCHINGALBUM = 11 WHERE Z_PK IN (1, 2);
                UPDATE ZASSET SET ZBUNDLESCOPE = 2 WHERE Z_PK = 5;
                """)
            let people = try service.people(libraryPath: library, includeHidden: true, includeUnnamed: true, samples: 8)
            #expect(people.results.first?.sampleAssetIds == [1, 3, 4, 5, 6].map(assetID))
        }
    }

    @Test("Missing optional columns leave verification unset and preserve asset-level samples")
    func clusterSamplesWithoutOptionalColumns() throws {
        try withClusterFixture { service, library, writer in
            try PhotosSQLiteTestBuilder.exec(writer, """
                ALTER TABLE ZPERSON DROP COLUMN ZVERIFIEDTYPE;
                ALTER TABLE ZDETECTEDFACE DROP COLUMN ZQUALITY;
                ALTER TABLE ZASSET DROP COLUMN ZSAVEDASSETTYPE;
                """)
            let people = try service.people(libraryPath: library, includeUnnamed: true, samples: 5)
            let cluster = try #require(people.results.first)
            #expect(cluster.verifiedType == nil)
            #expect(cluster.sampleAssetIds == [5, 1, 2, 3, 4].map(assetID))
        }
    }

    @Test("Samples prefer local full-size images, then non-screenshots, then usable faces")
    func clusterSamplesPreferLocalClearFaces() throws {
        try withClusterFixture { service, library, writer in
            try PhotosSQLiteTestBuilder.exec(writer, """
                ALTER TABLE ZINTERNALRESOURCE ADD COLUMN ZUNORIENTEDWIDTH INTEGER;
                ALTER TABLE ZINTERNALRESOURCE ADD COLUMN ZUNORIENTEDHEIGHT INTEGER;
                INSERT INTO ZINTERNALRESOURCE
                    (ZASSET, ZRESOURCETYPE, ZLOCALAVAILABILITY, ZUNORIENTEDWIDTH, ZUNORIENTEDHEIGHT) VALUES
                    (4, 0, 1, 384, 512), (3, 0, 1, 511, 300), (3, 14, 1, 2048, 1536),
                    (3, 0, -1, 2048, 1536), (2, 0, 1, NULL, NULL);
                UPDATE ZASSET SET ZKINDSUBTYPE = 10 WHERE Z_PK = 5;
                UPDATE ZDETECTEDFACE SET ZSIZE = 0.01 WHERE Z_PK = 1;
                UPDATE ZDETECTEDFACE SET ZSIZE = 0.05 WHERE Z_PK = 2;
                """)
            let withDimensions = try service.people(libraryPath: library, includeUnnamed: true, samples: 8)
            #expect(withDimensions.results.first?.sampleAssetIds == [4, 2, 3, 1, 5].map(assetID))
            try PhotosSQLiteTestBuilder.exec(writer, "UPDATE ZASSET SET ZWIDTH = 0, ZHEIGHT = 0;")
            let withoutDimensions = try service.people(libraryPath: library, includeUnnamed: true, samples: 8)
            #expect(withoutDimensions.results.first?.sampleAssetIds == [4, 3, 1, 2, 5].map(assetID))
        }
    }

    @Test("Unnamed-only lists Face Clusters without named Persons and rejects the include-unnamed combination")
    func unnamedOnlyClusters() throws {
        try withClusterFixture { service, library, _ in
            let both = try service.people(libraryPath: library, includeUnnamed: true)
            #expect(both.results.map(\.isNamed) == [false, true])
            let unnamed = try service.people(libraryPath: library, unnamedOnly: true, samples: 1)
            #expect(unnamed.results.map(\.id) == [clusterID])
            #expect(unnamed.results.first?.isNamed == false)
            #expect(unnamed.results.first?.sampleAssetIds == [assetID(5)])
            #expect {
                try service.people(libraryPath: library, includeUnnamed: true, unnamedOnly: true)
            } throws: { error in
                (error as? SmithError)?.code == "usage_error" && (error as? SmithError)?.exitCode == .usageError
            }
        }
    }

    @Test("Get exposes the Face Cluster ID independently of a named Person ID")
    func detectedClusterIDs() throws {
        try withClusterFixture { service, library, _ in
            let faces = try #require(service.get(id: assetID(1), libraryPath: library).results.first).persons
            #expect(faces.map(\.clusterId) == [clusterID, "LEGACY-PERSON", nil, clusterID])
            #expect(faces.map(\.personId) == [nil, "LEGACY-PERSON", nil, nil])
        }
    }

    @Test("People returns invalid_query for zero and negative numeric options",
          arguments: ["--min-faces", "--limit", "--samples"])
    func invalidPeopleOption(_ flag: String) async throws {
        for value in ["0", "-1"] {
            let result = try await PhotosCLITestHelper.run(["photos", "people", flag, value, "--direct"])
            #expect(result.exitCode == 2)
            let error = try PhotosCLITestHelper.parseJSON(result.stdout)["error"] as? [String: Any]
            #expect(error?["code"] as? String == "invalid_query")
        }
    }

    private var clusterID: String { "A1000000-0000-0000-0000-000000000001" }

    private func assetID(_ key: Int) -> String { "A2000000-0000-0000-0000-00000000000\(key)" }

    private func withClusterFixture(
        _ check: (PhotosService, String, OpaquePointer) throws -> Void
    ) throws {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "cobble-decoder-clusters")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Clusters.photoslibrary")
        let writer = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(writer) }
        for key in 1...7 {
            try PhotosSQLiteTestBuilder.insertAsset(writer, band: .band261, seed: SyntheticAssetSeed(
                primaryKey: key, uuid: assetID(key), filename: "ASSET_\(key).JPG", originalFilename: "Asset.JPG",
                hidden: key == 6 ? 1 : 0
            ))
        }
        try PhotosSQLiteTestBuilder.exec(writer, """
            INSERT INTO ZPERSON (Z_PK, ZPERSONUUID, ZFULLNAME, ZDETECTIONTYPE, ZVERIFIEDTYPE) VALUES
                (1, '\(clusterID.lowercased())', '_UNKNOWN_', 1, 2),
                (2, 'LEGACY-PERSON', 'Named Subject', 3, 1);
            INSERT INTO ZDETECTEDFACE
                (Z_PK, ZASSETFORFACE, ZPERSONFORFACE, ZSIZE, ZQUALITY, ZHIDDEN) VALUES
                (1, 1, 1, 0.4, 0.9, 0), (2, 2, 1, 0.3, 0.8, 0), (3, 3, 1, 0.2, 0.7, 0),
                (4, 4, 1, 0.1, 0.6, 0), (5, 5, 1, 0.6, 0.99, 0), (6, 6, 1, 0.7, 1, 0),
                (7, 1, 2, 0.1, 0.65, 0), (8, 1, NULL, 0.1, 0.6, 0),
                (9, 1, 1, 0.1, 0.5, 0), (10, 7, 1, 0.9, 1, 1);
            """)
        try check(Stage2DecoderSupport.makeService(home: root), library.path, writer)
    }
}
