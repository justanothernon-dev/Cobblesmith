import Foundation
import SmithCore
import CobblePhotos
import SQLite3
import Testing

extension CobblePhotosSuite.PhotosUnnamedClustersAcceptanceTests {
    @Test("People keeps named-only default and surfaces opt-in unnamed Face Clusters with filters and samples")
    func peopleNamedDefaultAndOptInUnnamedClusters() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-unnamed-people")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try ClusterFixture.makeClusterBundle(in: root)

        let defaultRun = try await PhotosCLITestHelper.run(["photos", "people", "--library", bundle.path, "--direct"])
        #expect(defaultRun.exitCode == 0)
        let defaultItems = try ClusterFixture.results(from: defaultRun.stdout)
        #expect(defaultItems.map { $0["id"] as? String } == [ClusterFixture.namedHumanID, ClusterFixture.namedDogID])
        #expect(defaultItems.allSatisfy { ($0["isNamed"] as? Bool) == true })

        let optInRun = try await PhotosCLITestHelper.run([
            "photos", "people", "--library", bundle.path, "--include-unnamed", "--samples", "2", "--direct"
        ])
        #expect(optInRun.exitCode == 0, "Unnamed people failed: \(optInRun.stdout) \(optInRun.stderr)")
        let optInItems = try ClusterFixture.results(from: optInRun.stdout)
        #expect(optInItems.count == 4)
        #expect(optInItems.first?["id"] as? String == ClusterFixture.unnamedHumanID)

        let unnamedHuman = try #require(optInItems.first { $0["id"] as? String == ClusterFixture.unnamedHumanID })
        #expect(unnamedHuman["isNamed"] as? Bool == false)
        #expect(unnamedHuman["verifiedType"] as? String == "graph_verified")
        #expect(unnamedHuman["assetCount"] as? Int == 4)
        let samples = try #require(unnamedHuman["sampleAssetIds"] as? [String])
        #expect(samples.count == 2)
        #expect(!samples.contains(ClusterFixture.hiddenClusterAssetID))
        let dupPair = Set([ClusterFixture.clusterAssetDup1, ClusterFixture.clusterAssetDup2])
        #expect(!dupPair.isSubset(of: Set(samples)))

        let unnamedCat = try #require(optInItems.first { $0["id"] as? String == ClusterFixture.unnamedCatID })
        #expect(unnamedCat["isNamed"] as? Bool == false)
        #expect(unnamedCat["verifiedType"] as? String == "unverified")
        #expect(unnamedCat["detectionKind"] as? String == "cat")
        let namedHuman = try #require(optInItems.first { $0["id"] as? String == ClusterFixture.namedHumanID })
        #expect(namedHuman["verifiedType"] as? String == "user_verified")

        try await ClusterFixture.assertFilterAndValidationFlags(bundlePath: bundle.path)
    }

    @Test("People --unnamed-only lists Face Clusters by asset count, honors filters, and rejects --include-unnamed")
    func peopleUnnamedOnly() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-unnamed-only")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try ClusterFixture.makeClusterBundle(in: root)
        let base = ["photos", "people", "--library", bundle.path, "--direct", "--unnamed-only"]

        let sampled = try await PhotosCLITestHelper.run(base + ["--samples", "2"])
        #expect(sampled.exitCode == 0, "Unnamed-only people failed: \(sampled.stdout) \(sampled.stderr)")
        let items = try ClusterFixture.results(from: sampled.stdout)
        #expect(items.map { $0["id"] as? String } == [ClusterFixture.unnamedHumanID, ClusterFixture.unnamedCatID])
        #expect(items.map { $0["assetCount"] as? Int } == [4, 2])
        #expect(items.allSatisfy { ($0["isNamed"] as? Bool) == false })
        #expect(items.allSatisfy { ($0["sampleAssetIds"] as? [String])?.count == 2 })

        let expectations: [([String], [String])] = [
            (["--min-faces", "3"], [ClusterFixture.unnamedHumanID]),
            (["--detection-kind", "cat"], [ClusterFixture.unnamedCatID]),
            (["--detection-kind", "dog"], []),
            (["--limit", "1"], [ClusterFixture.unnamedHumanID])
        ]
        for (flags, expected) in expectations {
            let run = try await PhotosCLITestHelper.run(base + flags)
            #expect(run.exitCode == 0)
            #expect(try ClusterFixture.results(from: run.stdout).compactMap { $0["id"] as? String } == expected)
        }

        let conflict = try await PhotosCLITestHelper.run(base + ["--include-unnamed"])
        #expect(conflict.exitCode == 2)
        let error = try PhotosCLITestHelper.parseJSON(conflict.stdout)["error"] as? [String: Any]
        #expect(error?["code"] as? String == "usage_error")

        let cropDir = root.appendingPathComponent("crops").path
        let removedCrops = try await PhotosCLITestHelper.run(base + ["--export-crops", cropDir])
        #expect(removedCrops.exitCode == 2)
        #expect(!FileManager.default.fileExists(atPath: cropDir))
    }

    @Test("Passive people reads honor --include-hidden and omit crop and duplicate keys")
    func passivePeopleOmitsCropKeys() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-people-passive")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try ClusterFixture.makeClusterBundle(in: root)
        let run = try await PhotosCLITestHelper.run([
            "photos", "people", "--library", bundle.path, "--include-unnamed", "--include-hidden",
            "--min-faces", "1", "--detection-kind", "human", "--limit", "5", "--samples", "3", "--direct"
        ])
        #expect(run.exitCode == 0, "\(run.stdout) \(run.stderr)")
        let json = try PhotosCLITestHelper.parseJSON(run.stdout)
        #expect(json["exportedCrops"] == nil && json["skippedDuplicates"] == nil)
        let items = try ClusterFixture.results(from: run.stdout)
        #expect(!items.isEmpty)
        #expect(items.allSatisfy { $0["exportedCrops"] == nil && $0["skippedDuplicates"] == nil })
        #expect(!run.stdout.contains("exportedCrops") && !run.stdout.contains("skippedDuplicates"))
        let unnamed = try #require(items.first { $0["id"] as? String == ClusterFixture.unnamedHumanID })
        #expect((unnamed["sampleAssetIds"] as? [String])?.isEmpty == false)
    }

    @Test("Query --person matches unnamed Face Cluster UUIDs and get exposes clusterId while keeping personId named")
    func queryByClusterUUIDAndGetClusterId() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-cluster-query-get")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try ClusterFixture.makeClusterBundle(in: root)

        let byUUID = try await PhotosCLITestHelper.run([
            "photos", "query", "--library", bundle.path,
            "--person", ClusterFixture.unnamedHumanID.lowercased(), "--direct"
        ])
        #expect(byUUID.exitCode == 0)
        let matchedIDs = Set(try ClusterFixture.results(from: byUUID.stdout).compactMap { $0["id"] as? String })
        #expect(matchedIDs == Set([
            ClusterFixture.clusterAssetDup1, ClusterFixture.clusterAssetDup2,
            ClusterFixture.clusterAssetDistinct, ClusterFixture.multiFaceAssetID
        ]))

        let byPlaceholder = try await PhotosCLITestHelper.run([
            "photos", "query", "--library", bundle.path, "--person", "_UNKNOWN_", "--direct"
        ])
        #expect(byPlaceholder.exitCode == 0)
        #expect(try ClusterFixture.results(from: byPlaceholder.stdout).isEmpty)

        let getRun = try await PhotosCLITestHelper.run([
            "photos", "get", ClusterFixture.multiFaceAssetID, "--library", bundle.path, "--direct"
        ])
        #expect(getRun.exitCode == 0)
        let detail = try #require(try ClusterFixture.results(from: getRun.stdout).first)
        let faces = try #require(detail["persons"] as? [[String: Any]])
        #expect(faces.count == 3)

        let namedFace = try #require(faces.first { $0["personId"] as? String == ClusterFixture.namedHumanID })
        #expect(namedFace["clusterId"] as? String == ClusterFixture.namedHumanID)

        let unnamedFace = try #require(faces.first {
            $0["clusterId"] as? String == ClusterFixture.unnamedHumanID
        })
        #expect(unnamedFace["personId"] == nil)
        #expect(unnamedFace["displayName"] == nil)

        let unclusteredFace = try #require(faces.first { $0["clusterId"] == nil })
        #expect(unclusteredFace["personId"] == nil)
    }
}

private enum ClusterFixture {
    static let namedHumanID = "C1000000-0000-0000-0000-000000000001"
    static let namedDogID = "C1000000-0000-0000-0000-000000000002"
    static let unnamedHumanID = "C1000000-0000-0000-0000-000000000003"
    static let unnamedCatID = "C1000000-0000-0000-0000-000000000004"

    static let namedAsset1 = "C2000000-0000-0000-0000-000000000001"
    static let multiFaceAssetID = "C2000000-0000-0000-0000-000000000002"
    static let dogAssetID = "C2000000-0000-0000-0000-000000000003"
    static let clusterAssetDup1 = "C2000000-0000-0000-0000-000000000004"
    static let clusterAssetDup2 = "C2000000-0000-0000-0000-000000000005"
    static let clusterAssetDistinct = "C2000000-0000-0000-0000-000000000006"
    static let hiddenClusterAssetID = "C2000000-0000-0000-0000-000000000007"
    static let catAsset1 = "C2000000-0000-0000-0000-000000000008"
    static let catAsset2 = "C2000000-0000-0000-0000-000000000009"

    struct ClusterAssetRow {
        let rowKey: Int
        let uuid: String
        let hidden: Int
    }

    static func makeClusterBundle(in root: URL) throws -> URL {
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Clusters.photoslibrary")
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(
            handle, "ALTER TABLE ZASSET ADD COLUMN ZDUPLICATEPERCEPTUALMATCHINGALBUM INTEGER;"
        )
        try PhotosSQLiteTestBuilder.exec(handle, """
            INSERT INTO ZPERSON (
                Z_PK, ZPERSONUUID, ZFULLNAME, ZDISPLAYNAME, ZTYPE, ZMANUALORDER, ZDETECTIONTYPE, ZVERIFIEDTYPE
            ) VALUES
                (1, '\(namedHumanID)', 'Jordan Park', 'Jordan', 1, 1, 1, 1),
                (2, '\(namedDogID)', 'Biscuit', 'Biscuit', 0, 2, 3, 1),
                (3, '\(unnamedHumanID)', '', '', 0, 10, 1, 2),
                (4, '\(unnamedCatID)', '_UNKNOWN_', NULL, 0, 11, 4, 0);
            """)
        let assets: [ClusterAssetRow] = [
            ClusterAssetRow(rowKey: 1, uuid: namedAsset1, hidden: 0),
            ClusterAssetRow(rowKey: 2, uuid: multiFaceAssetID, hidden: 0),
            ClusterAssetRow(rowKey: 3, uuid: dogAssetID, hidden: 0),
            ClusterAssetRow(rowKey: 4, uuid: clusterAssetDup1, hidden: 0),
            ClusterAssetRow(rowKey: 5, uuid: clusterAssetDup2, hidden: 0),
            ClusterAssetRow(rowKey: 6, uuid: clusterAssetDistinct, hidden: 0),
            ClusterAssetRow(rowKey: 7, uuid: hiddenClusterAssetID, hidden: 1),
            ClusterAssetRow(rowKey: 8, uuid: catAsset1, hidden: 0),
            ClusterAssetRow(rowKey: 9, uuid: catAsset2, hidden: 0)
        ]
        for row in assets {
            try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
                primaryKey: row.rowKey, uuid: row.uuid, filename: "CL_\(row.rowKey).JPG",
                originalFilename: "Cl_\(row.rowKey).JPG",
                dateCreated: Double(786_600_000 + row.rowKey), hidden: row.hidden
            ))
        }
        try seedClusterFaces(handle)
        return bundle
    }

    private static func seedClusterFaces(_ handle: OpaquePointer) throws {
        try PhotosSQLiteTestBuilder.exec(handle, """
            UPDATE ZASSET SET ZDUPLICATEPERCEPTUALMATCHINGALBUM = 77 WHERE Z_PK IN (4, 5);
            INSERT INTO ZDETECTEDFACE (
                Z_PK, ZUUID, ZASSETFORFACE, ZPERSONFORFACE, ZCENTERX, ZCENTERY, ZSIZE,
                ZSOURCEWIDTH, ZSOURCEHEIGHT, ZDETECTIONTYPE, ZQUALITY
            ) VALUES
                (1, 'F-1', 1, 1, 0.5, 0.5, 0.20, 4032, 3024, 1, 0.8),
                (2, 'F-2', 2, 1, 0.3, 0.5, 0.22, 4032, 3024, 1, 0.8),
                (3, 'F-3', 2, 3, 0.7, 0.5, 0.15, 4032, 3024, 1, 0.7),
                (4, 'F-4', 2, NULL, 0.1, 0.2, 0.10, 4032, 3024, 1, 0.5),
                (5, 'F-5', 3, 2, 0.5, 0.5, 0.30, 4032, 3024, 3, 0.9),
                (6, 'F-6', 4, 3, 0.5, 0.5, 0.40, 4032, 3024, 1, 0.95),
                (7, 'F-7', 5, 3, 0.5, 0.5, 0.38, 4032, 3024, 1, 0.94),
                (8, 'F-8', 6, 3, 0.5, 0.5, 0.35, 4032, 3024, 1, 0.90),
                (9, 'F-9', 7, 3, 0.5, 0.5, 0.50, 4032, 3024, 1, 0.99),
                (10, 'F-10', 8, 4, 0.5, 0.5, 0.25, 4032, 3024, 4, 0.85),
                (11, 'F-11', 9, 4, 0.5, 0.5, 0.24, 4032, 3024, 4, 0.80);
            """)
    }

    static func assertFilterAndValidationFlags(bundlePath: String) async throws {
        let minFaces = try await PhotosCLITestHelper.run([
            "photos", "people", "--library", bundlePath, "--include-unnamed", "--min-faces", "3", "--direct"
        ])
        #expect(minFaces.exitCode == 0)
        #expect(try results(from: minFaces.stdout).map { $0["id"] as? String } == [unnamedHumanID])

        let pets = try await PhotosCLITestHelper.run([
            "photos", "people", "--library", bundlePath, "--include-unnamed",
            "--detection-kind", "dog", "--detection-kind", "cat", "--direct"
        ])
        #expect(pets.exitCode == 0)
        #expect(Set(try results(from: pets.stdout).compactMap { $0["id"] as? String }) == Set([
            namedDogID, unnamedCatID
        ]))

        let limited = try await PhotosCLITestHelper.run([
            "photos", "people", "--library", bundlePath, "--include-unnamed", "--limit", "2", "--direct"
        ])
        #expect(limited.exitCode == 0)
        #expect(try results(from: limited.stdout).count == 2)

        let badMin = try await PhotosCLITestHelper.run([
            "photos", "people", "--library", bundlePath, "--include-unnamed", "--min-faces", "0", "--direct"
        ])
        #expect(badMin.exitCode == 2)
        let badJSON = try PhotosCLITestHelper.parseJSON(badMin.stdout)
        #expect((badJSON["error"] as? [String: Any])?["code"] as? String == "invalid_query")
    }

    static func results(from stdout: String) throws -> [[String: Any]] {
        let json = try PhotosCLITestHelper.parseJSON(stdout)
        return try #require(json["results"] as? [[String: Any]])
    }
}
