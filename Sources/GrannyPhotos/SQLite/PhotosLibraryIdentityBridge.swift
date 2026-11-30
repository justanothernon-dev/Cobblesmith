import Foundation
import GrannyCore

enum PhotosLibraryIdentityBridge {
    static var unverified: GrannyError {
        GrannyError(code: "library_identity_unverified",
                    message: "Cannot verify the SQLite Media Assets against the System Photo Library.",
                    exitCode: .permissionOrGuardBlocked,
                    remediation: "Confirm the System Photo Library in Apple Photos settings.")
    }

    static func read<T>(library: URL, _ body: (PhotosSQLiteStore) throws -> T) throws -> T {
        do {
            return try PhotosSQLiteStore.read(library: library, body)
        } catch let error as GrannyError where error.missingPermission == "full_disk_access" {
            throw GrannyError(code: "full_disk_access_required", message: error.message,
                              exitCode: .permissionOrGuardBlocked, missingPermission: error.missingPermission,
                              remediation: error.remediation)
        } catch {
            throw unverified
        }
    }

    /// Match the visible, complete personal and iTunes-synced assets in the top-level PhotoKit fetch.
    private static func assetPredicate(in store: PhotosSQLiteStore) throws -> String {
        let columns = try store.columns(in: "ZASSET")
        var conditions = ["ZTRASHEDSTATE = 0"]
        if columns.contains("ZHIDDEN") {
            conditions.append("COALESCE(ZHIDDEN, 0) = 0")
        }
        if columns.contains("ZSAVEDASSETTYPE") {
            conditions.append("COALESCE(ZSAVEDASSETTYPE, 3) NOT IN (4, 12)")
        }
        if columns.contains("ZBUNDLESCOPE") {
            conditions.append("COALESCE(ZBUNDLESCOPE, 0) = 0")
        }
        if columns.contains("ZCOMPLETE") {
            conditions.append("COALESCE(ZCOMPLETE, 1) != 0")
        }
        return conditions.joined(separator: " AND ")
    }

    static func sampledAssetIDs(in library: URL) throws -> [String] {
        try read(library: library) { store in
            let predicate = try assetPredicate(in: store)
            var ids = Set<String>()
            for order in ["ASC", "DESC"] {
                let sample = try store.rows("""
                    SELECT ZUUID FROM ZASSET WHERE \(predicate)
                    ORDER BY ZDATECREATED \(order), Z_PK \(order) LIMIT 25
                    """) { row in
                        guard let id = row.string("ZUUID"), !id.isEmpty else {
                            throw PhotosLibraryIdentityBridge.unverified
                        }
                        return PhotosLibraryIdentityBridge.assetUUID(id)
                    }
                ids.formUnion(sample)
            }
            return ids.sorted()
        }
    }

    static func verifySQLite(in library: URL, photoKitCount: Int, ids: Set<String>) throws {
        try read(library: library) { store in
            let predicate = try assetPredicate(in: store)
            let counts = try store.rows("SELECT COUNT(*) AS total FROM ZASSET WHERE \(predicate)") {
                $0.integer("total")
            }
            guard counts == [photoKitCount] else { throw unverified }
            guard !ids.isEmpty else { return }
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
            let matches = try store.rows("""
                SELECT ZUUID FROM ZASSET WHERE \(predicate) AND ZUUID COLLATE NOCASE IN (\(placeholders))
                """, Array(ids)) { $0.string("ZUUID")?.uppercased() }
            guard Set(matches.compactMap { $0 }) == ids else { throw unverified }
        }
    }

    /// Canonical bundle paths distinguish a library from a backup containing the same database UUIDs.
    static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Preserve receipt order, preferring a caller's full identifier when its bare UUID also appears.
    static func preferredAssetIDs(_ ids: [String]) -> [String] {
        var result: [String] = []
        var positions: [String: Int] = [:]
        for id in ids {
            let uuid = assetUUID(id)
            if let index = positions[uuid] {
                if id.contains("/"), !result[index].contains("/") { result[index] = id }
            } else {
                positions[uuid] = result.count
                result.append(id)
            }
        }
        return result
    }

    static func assetUUID(_ identifier: String) -> String {
        let uuid = identifier.prefix { $0 != "/" }
        return uuid.uppercased()
    }
}
