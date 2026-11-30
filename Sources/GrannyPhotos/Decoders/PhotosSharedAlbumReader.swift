// CollectionShare and comment linkage adapted from osxphotos (MIT).
import Foundation

struct PhotosSharedAlbumReader {
    let store: PhotosSQLiteStore
    let schema: PhotosSchemaResolver

    func albums(includeHidden: Bool, containing assetKey: Int?) throws -> [PhotoAlbumInfo] {
        guard let entity = schema.collectionShareEntity else { return [] }
        let visible = includeHidden ? "" : "AND a.ZHIDDEN = 0"
        let selection = assetKey.map {
            "AND EXISTS (SELECT 1 FROM ZASSET a WHERE a.Z_PK = \($0) AND a.ZCOLLECTIONSHARE = s.Z_PK)"
        } ?? ""
        return try store.rows("""
            SELECT s.*, (SELECT count(*) FROM ZASSET a WHERE a.ZCOLLECTIONSHARE = s.Z_PK
              AND a.ZTRASHEDSTATE = 0 \(visible)) AS assetCount
            FROM ZSHARE s WHERE s.Z_ENT = ? AND s.ZTRASHEDSTATE = 0 \(selection)
            """, [String(entity)]) { row in
                guard let key = row.integer("Z_PK"), let uuid = row.string("ZUUID") else {
                    throw PhotosSchemaResolver.unsupported("Missing Shared Album key or UUID.")
                }
                let members = try participants(shareKey: key)
                return PhotoAlbumInfo(
                    id: uuid.uppercased(), title: row.string("ZTITLE") ?? "", kind: .shared,
                    assetCount: row.integer("assetCount") ?? 0, startDate: row.date("ZSTARTDATE"),
                    endDate: row.date("ZENDDATE"), owner: members.first { $0.info.role == "owner" }?.info.name,
                    participants: members.map(\.info)
                )
            }
    }

    func comments(assetKey: Int) throws -> [PhotoSharedComment] {
        guard let entity = schema.collectionShareEntity,
              !(try store.columns(in: "ZCLOUDSHAREDCOMMENT")).isEmpty else { return [] }
        let shares = try store.rows("""
            SELECT s.Z_PK FROM ZASSET a JOIN ZSHARE s ON s.Z_PK = a.ZCOLLECTIONSHARE
            WHERE a.Z_PK = ? AND s.Z_ENT = ? AND s.ZTRASHEDSTATE = 0
            """, [String(assetKey), String(entity)]) { $0.integer("Z_PK") }.compactMap { $0 }
        guard let shareKey = shares.first else { return [] }
        let members = try participants(shareKey: shareKey)
        return try store.rows("""
            SELECT * FROM ZCLOUDSHAREDCOMMENT WHERE ZCOMMENTEDASSET = ? OR ZLIKEDASSET = ?
            ORDER BY ZCOMMENTDATE, Z_PK
            """, [String(assetKey), String(assetKey)]) { row -> PhotoSharedComment? in
                let like = row.integer("ZISLIKE") == 1
                let body = row.string("ZCOMMENTTEXT")
                guard like || body?.isEmpty == false, let key = row.integer("Z_PK") else { return nil }
                return PhotoSharedComment(
                    id: row.string("ZUUID")?.uppercased() ?? String(key), isLike: like, text: like ? nil : body,
                    author: Self.author(row, members: members), isMine: row.integer("ZISMYCOMMENT") == 1,
                    createdAt: row.date("ZCOMMENTDATE")
                )
            }.compactMap { $0 }
    }

    private struct Participant {
        let key: Int?
        let hash: String?
        let info: PhotoShareParticipant
    }

    private func participants(shareKey: Int) throws -> [Participant] {
        let columns = try store.columns(in: "ZSHAREPARTICIPANT")
        guard columns.contains("ZSHARE") else { return [] }
        let roleColumn = columns.contains("ZCPLROLE") ? "ZCPLROLE" : "ZROLE"
        return try store.rows("""
            SELECT * FROM ZSHAREPARTICIPANT WHERE ZSHARE = ? ORDER BY Z_PK
            """, [String(shareKey)]) { row in
                let role = switch row.integer(roleColumn) {
                case 1: "owner"
                case 2: "privateUser"
                case 3: "publicUser"
                case 4: "administrator"
                default: "unknown"
                }
                let info = PhotoShareParticipant(
                    name: Self.participantName(row.blob("ZNAMECOMPONENTS")), email: row.string("ZEMAILADDRESS"),
                    phone: row.string("ZPHONENUMBER"), role: role, isCurrentUser: row.integer("ZISCURRENTUSER") == 1
                )
                return Participant(key: row.integer("Z_PK"), hash: row.string("ZHASHEDPERSONID"), info: info)
            }
    }

    private static func author(_ row: PhotoSQLRow, members: [Participant]) -> String? {
        if let key = row.integer("ZSHAREPARTICIPANT"),
           let name = members.first(where: { $0.key == key })?.info.name { return name }
        guard let hash = row.string("ZCOMMENTERHASHEDPERSONID"), !hash.isEmpty else { return nil }
        let names = Set(members.filter { $0.hash == hash }.compactMap { $0.info.name })
        return names.count == 1 ? names.first : nil
    }

    private static func participantName(_ blob: Data?) -> String? {
        guard let blob, let decoder = try? NSKeyedUnarchiver(forReadingFrom: blob) else { return nil }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        let name = decoder.decodeObject(of: NSPersonNameComponents.self, forKey: NSKeyedArchiveRootObjectKey)
        decoder.finishDecoding()
        guard let name, decoder.error == nil else { return nil }
        let fullName = [name.givenName, name.familyName].compactMap { $0 }.joined(separator: " ")
        return fullName.isEmpty ? nil : fullName
    }
}
