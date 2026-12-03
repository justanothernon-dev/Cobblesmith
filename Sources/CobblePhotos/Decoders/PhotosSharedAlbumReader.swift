// Copyright (c) 2019-2026 Rhet Turnbull
// CollectionShare and comment linkage adapted from osxphotos (MIT).
import Foundation

struct PhotosSharedAlbumReader {
    let store: PhotosSQLiteStore
    let schema: PhotosSchemaResolver

    func albums(
        includeHidden: Bool, containing assetKey: Int?, includeParticipants: Bool
    ) throws -> [PhotoAlbumSnapshot] {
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
                let album = PhotoAlbumInfo(
                    id: uuid.uppercased(), title: row.string("ZTITLE") ?? "", kind: .shared,
                    assetCount: row.integer("assetCount") ?? 0, startDate: row.date("ZSTARTDATE"),
                    endDate: row.date("ZENDDATE")
                )
                return try PhotoAlbumSnapshot(album: album, participants: includeParticipants ? participants(key) : [])
            }
    }

    func comments(assetKey: Int) throws -> PhotoSharedCommentsSnapshot {
        guard let entity = schema.collectionShareEntity,
              !(try store.columns(in: "ZCLOUDSHAREDCOMMENT")).isEmpty else { return .init() }
        let shares = try store.rows("""
            SELECT s.Z_PK FROM ZASSET a JOIN ZSHARE s ON s.Z_PK = a.ZCOLLECTIONSHARE
            WHERE a.Z_PK = ? AND s.Z_ENT = ? AND s.ZTRASHEDSTATE = 0
            """, [String(assetKey), String(entity)]) { $0.integer("Z_PK") }.compactMap { $0 }
        guard let shareKey = shares.first else { return .init() }
        let comments = try store.rows("""
            SELECT * FROM ZCLOUDSHAREDCOMMENT WHERE ZCOMMENTEDASSET = ? OR ZLIKEDASSET = ?
            ORDER BY ZCOMMENTDATE, Z_PK
            """, [String(assetKey), String(assetKey)], map: PhotoCommentRow.init).compactMap { $0 }
        return try PhotoSharedCommentsSnapshot(comments: comments, participants: participants(shareKey))
    }

    private func participants(_ shareKey: Int) throws -> [PhotoParticipantRow] {
        let columns = try store.columns(in: "ZSHAREPARTICIPANT")
        guard columns.contains("ZSHARE") else { return [] }
        let roleColumn = columns.contains("ZCPLROLE") ? "ZCPLROLE" : "ZROLE"
        return try store.rows("""
            SELECT * FROM ZSHAREPARTICIPANT WHERE ZSHARE = ? ORDER BY Z_PK
            """, [String(shareKey)]) { PhotoParticipantRow($0, roleColumn: roleColumn) }
    }
}

struct PhotoAlbumSnapshot {
    let album: PhotoAlbumInfo
    var participants: [PhotoParticipantRow] = []

    func decoded() -> PhotoAlbumInfo {
        guard !participants.isEmpty else { return album }
        let members = participants.map(\.info)
        return PhotoAlbumInfo(
            id: album.id, title: album.title, kind: album.kind, assetCount: album.assetCount,
            startDate: album.startDate, endDate: album.endDate, owner: members.first { $0.role == "owner" }?.name,
            participants: members
        )
    }
}

struct PhotoParticipantRow {
    let key: Int?
    let hash: String?
    let archive: Data?
    let email: String?
    let phone: String?
    let role: String
    let isCurrentUser: Bool

    init(_ row: PhotoSQLRow, roleColumn: String) {
        key = row.integer("Z_PK")
        hash = row.string("ZHASHEDPERSONID")
        archive = row.blob("ZNAMECOMPONENTS")
        email = row.string("ZEMAILADDRESS")
        phone = row.string("ZPHONENUMBER")
        isCurrentUser = row.integer("ZISCURRENTUSER") == 1
        role = switch row.integer(roleColumn) {
        case 1: "owner"
        case 2: "privateUser"
        case 3: "publicUser"
        case 4: "administrator"
        default: "unknown"
        }
    }

    var info: PhotoShareParticipant {
        PhotoShareParticipant(name: name, email: email, phone: phone, role: role, isCurrentUser: isCurrentUser)
    }

    var name: String? {
        guard let archive, let decoder = try? NSKeyedUnarchiver(forReadingFrom: archive) else { return nil }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        let name = decoder.decodeObject(of: NSPersonNameComponents.self, forKey: NSKeyedArchiveRootObjectKey)
        decoder.finishDecoding()
        guard let name, decoder.error == nil else { return nil }
        let fullName = [name.givenName, name.familyName].compactMap { $0 }.joined(separator: " ")
        return fullName.isEmpty ? nil : fullName
    }
}

struct PhotoCommentRow {
    let id: String
    let isLike: Bool
    let text: String?
    let authorKey: Int?
    let authorHash: String?
    let isMine: Bool
    let date: Date?

    init?(_ row: PhotoSQLRow) {
        isLike = row.integer("ZISLIKE") == 1
        let body = row.string("ZCOMMENTTEXT")
        guard isLike || body?.isEmpty == false, let key = row.integer("Z_PK") else { return nil }
        id = row.string("ZUUID")?.uppercased() ?? String(key)
        text = isLike ? nil : body
        authorKey = row.integer("ZSHAREPARTICIPANT")
        authorHash = row.string("ZCOMMENTERHASHEDPERSONID")
        isMine = row.integer("ZISMYCOMMENT") == 1
        date = row.date("ZCOMMENTDATE")
    }
}

struct PhotoSharedCommentsSnapshot {
    var comments: [PhotoCommentRow] = []
    var participants: [PhotoParticipantRow] = []

    func decoded() -> [PhotoSharedComment] {
        var keyedNames: [Int: String] = [:]
        var hashedNames: [String: Set<String>] = [:]
        for member in participants {
            guard let name = member.name else { continue }
            if let key = member.key { keyedNames[key] = name }
            if let hash = member.hash, !hash.isEmpty { hashedNames[hash, default: []].insert(name) }
        }
        return comments.map { comment in
            let names = comment.authorHash.flatMap { hashedNames[$0] }
            let name = comment.authorKey.flatMap { keyedNames[$0] } ?? (names?.count == 1 ? names?.first : nil)
            return PhotoSharedComment(id: comment.id, isLike: comment.isLike, text: comment.text, author: name,
                                      isMine: comment.isMine, createdAt: comment.date)
        }
    }
}
