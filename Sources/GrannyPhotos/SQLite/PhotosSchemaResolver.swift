// Copyright (c) 2026 Evgeny Abramovich
// Copyright 2025 Tijs Teulings
// Copyright (c) 2021 Andreas Bentele
// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PhotosDatabase.swift.
// Modified for GrannySwift: resolve entity IDs, validate join columns and reject unsupported model versions.
// Keyword and optional-column probes also follow PhotosExporter and PhotosImportChecker (MIT).
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import GrannyCore

/// Resolve Core Data relationship names from entity IDs, then verify the physical tables and columns.
struct PhotosSchemaResolver {
    let albumTable: String
    let albumColumn: String
    let keywordColumn: String
    let ratingProjection: String
    let rawAlternatePredicate: String
    let utiProjection: String
    let modelVersion: Int
    let placeProjection: String
    let bundleScopeProjection: String
    let savedAssetTypeProjection: String
    let collectionShareProjection: String
    let hasPeople: Bool
    let collectionShareEntity: Int?

    var assetScopeProjection: String {
        PhotosModelConstants.assetScope(
            bundleScope: bundleScopeProjection,
            savedAssetType: savedAssetTypeProjection,
            collectionShare: collectionShareProjection
        )
    }

    init(_ store: PhotosSQLiteStore) throws {
        let tables = Set(try store.rows("SELECT name FROM sqlite_schema WHERE type = 'table'") { $0.string("name") })
        _ = try store.requireColumns("Z_METADATA", requiring: ["Z_VERSION", "Z_PLIST"])
        modelVersion = try Self.modelVersion(store)
        guard (19_063...19_999).contains(modelVersion) || (270_000_000...270_999_999).contains(modelVersion) else {
            throw Self.unsupported("Expected a macOS 26 or 27 Photos model in the latest metadata.")
        }
        _ = try store.requireColumns("Z_PRIMARYKEY", requiring: ["Z_ENT", "Z_NAME"])
        let album = try store.entity("Album")
        albumTable = "Z_\(album)ASSETS"
        albumColumn = "Z_\(album)ALBUMS"
        keywordColumn = "Z_\(try store.entity("Keyword"))KEYWORDS"
        guard try store.entity("AdditionalAssetAttributes") == 1, try store.entity("Asset") == 3 else {
            throw Self.unsupported("Unexpected asset or attributes entity number.")
        }
        _ = try store.requireColumns(albumTable, requiring: [albumColumn, "Z_3ASSETS", "Z_FOK_3ASSETS"])
        let keywordColumns = try store.requireColumns("Z_1KEYWORDS", requiring: ["Z_1ASSETATTRIBUTES", keywordColumn])
        let relationships = keywordColumns.filter { $0.wholeMatch(of: /Z_[0-9]+KEYWORDS/) != nil }
        guard relationships == [keywordColumn] else { throw Self.unsupported("Ambiguous keyword relationship.") }
        _ = try store.requireColumns("ZKEYWORD", requiring: ["Z_PK", "ZTITLE"])
        _ = try store.requireColumns("ZGENERICALBUM", requiring: ["Z_PK", "ZUUID", "ZTITLE", "ZKIND", "ZPARENTFOLDER",
                                                      "ZTRASHEDSTATE", "ZSTARTDATE", "ZENDDATE"])
        let attributes = try store.requireColumns("ZADDITIONALASSETATTRIBUTES", requiring: Self.attributeColumns)
        _ = try store.requireColumns("ZASSETDESCRIPTION", requiring: ["Z_PK", "ZLONGDESCRIPTION"])
        let asset = try store.requireColumns("ZASSET", requiring: Self.assetColumns)
        ratingProjection = Self.optionalAssetColumn("ZRATING", in: asset)
        bundleScopeProjection = Self.optionalAssetColumn("ZBUNDLESCOPE", in: asset)
        savedAssetTypeProjection = Self.optionalAssetColumn("ZSAVEDASSETTYPE", in: asset)
        collectionShareProjection = Self.optionalAssetColumn("ZCOLLECTIONSHARE", in: asset)
        placeProjection = attributes.isSuperset(of: ["ZREVERSELOCATIONDATA", "ZREVERSELOCATIONDATAISVALID"])
            ? "CASE WHEN x.ZREVERSELOCATIONDATAISVALID = 1 THEN x.ZREVERSELOCATIONDATA END" : "NULL"
        hasPeople = tables.contains("ZPERSON") || tables.contains("ZDETECTEDFACE")
        if hasPeople {
            _ = try store.requireColumns("ZPERSON", requiring: PhotosPeopleAndFacesDecoder.personColumns)
            _ = try store.requireColumns("ZDETECTEDFACE", requiring: PhotosPeopleAndFacesDecoder.faceColumns)
        }
        collectionShareEntity = try Self.resolveCollectionShare(
            hasShareTable: tables.contains("ZSHARE"), asset: asset, store: store
        )
        if tables.contains("ZINTERNALRESOURCE") {
            let resourceColumns: Set<String> = ["Z_PK", "ZASSET", "ZCOMPACTUTI", "ZDATASTORESUBTYPE"]
            _ = try store.requireColumns("ZINTERNALRESOURCE", requiring: resourceColumns)
            rawAlternatePredicate = Self.rawAlternate
            utiProjection = Self.resourceUTI
        } else {
            rawAlternatePredicate = "0"
            utiProjection = "a.ZUNIFORMTYPEIDENTIFIER"
        }
    }

    private static func optionalAssetColumn(_ name: String, in columns: Set<String>) -> String {
        columns.contains(name) ? "a.\(name)" : "NULL"
    }

    private static func resolveCollectionShare(
        hasShareTable: Bool, asset: Set<String>, store: PhotosSQLiteStore
    ) throws -> Int? {
        guard hasShareTable else { return nil }
        _ = try store.requireColumns("ZSHARE", requiring: ["Z_PK", "Z_ENT", "ZUUID", "ZTITLE", "ZTRASHEDSTATE"])
        guard asset.contains("ZCOLLECTIONSHARE") else { throw Self.unsupported("Missing ZASSET.ZCOLLECTIONSHARE.") }
        return try store.entity("CollectionShare")
    }

    private static let rawAlternate = """
        EXISTS (SELECT 1 FROM ZINTERNALRESOURCE r WHERE r.ZASSET = a.Z_PK AND r.ZDATASTORESUBTYPE = 17
            AND \(CompactUTITable.rawPredicate("r.ZCOMPACTUTI")))
        """

    private static let resourceUTI = """
        coalesce(nullif(a.ZUNIFORMTYPEIDENTIFIER, ''), (
          SELECT r.ZCOMPACTUTI FROM ZINTERNALRESOURCE r WHERE r.ZASSET = a.Z_PK
          AND r.ZDATASTORESUBTYPE = 1 AND r.ZCOMPACTUTI IS NOT NULL ORDER BY r.Z_PK LIMIT 1))
        """

    private static let attributeColumns: Set<String> = [
        "Z_PK", "ZORIGINALFILENAME", "ZTITLE", "ZASSETDESCRIPTION", "ZTIMEZONENAME", "ZTIMEZONEOFFSET",
        "ZCAMERACAPTUREDEVICE", "ZORIGINALFILESIZE"
    ]

    private static let assetColumns: Set<String> = [
        "Z_PK", "ZUUID", "ZKIND", "ZKINDSUBTYPE", "ZFILENAME", "ZUNIFORMTYPEIDENTIFIER", "ZADDITIONALATTRIBUTES",
        "ZWIDTH", "ZHEIGHT", "ZORIENTATION", "ZDURATION", "ZDATECREATED", "ZMODIFICATIONDATE", "ZADDEDDATE",
        "ZFAVORITE", "ZHIDDEN", "ZTRASHEDSTATE", "ZADJUSTMENTSSTATE", "ZLATITUDE", "ZLONGITUDE", "ZSPATIALTYPE",
        "ZAVALANCHEUUID", "ZAVALANCHEPICKTYPE"
    ]

    static func modelVersion(_ store: PhotosSQLiteStore) throws -> Int {
        let sql = "SELECT Z_PLIST FROM Z_METADATA ORDER BY Z_VERSION DESC LIMIT 1"
        guard let blob = try store.rows(sql, map: { $0.blob("Z_PLIST") }).first ?? nil,
              let plist = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
              let raw = plist["PLModelVersion"],
              let version = versionNumber(raw) else {
            throw unsupported("Expected a macOS 26 or 27 Photos model in the latest metadata.")
        }
        return version
    }

    private static func versionNumber(_ raw: Any) -> Int? {
        if let string = raw as? String {
            guard string.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(string)
        }
        return raw as? Int
    }

    static func unsupported(_ reason: String) -> GrannyError {
        GrannyError(code: "unsupported_photos_schema", message: reason, exitCode: .permissionOrGuardBlocked)
    }
}

private extension PhotosSQLiteStore {
    func requireColumns(_ table: String, requiring required: Set<String>) throws -> Set<String> {
        let names = try columns(in: table)
        guard !names.isEmpty else { throw PhotosSchemaResolver.unsupported("Missing table \(table).") }
        guard names.isSuperset(of: required) else {
            let missing = required.subtracting(names).sorted()
            throw PhotosSchemaResolver.unsupported("Missing columns in \(table): \(missing).")
        }
        return names
    }

    func entity(_ name: String) throws -> Int {
        let ids = try rows("SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = ?", [name]) { $0.integer("Z_ENT") }
        guard ids.count == 1, let id = ids[0], id > 0 else {
            throw PhotosSchemaResolver.unsupported("Invalid entity \(name).")
        }
        return id
    }
}
