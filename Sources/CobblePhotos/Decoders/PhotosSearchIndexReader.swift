// Copyright (c) 2019-2026 Rhet Turnbull
// PSI UUIDs, LEO lexeme packing and search categories adapted from osxphotos (MIT).
import Foundation
import SmithCore

struct PhotosSearchIndexReader {
    let library: URL
    let modelVersion: Int

    func labels(for ids: [String]) throws -> [String: PhotoSearchLabels] {
        guard !ids.isEmpty else { return [:] }
        let search = library.appendingPathComponent("database/search")
        let preferred: [Index] = modelVersion >= 270_000_000 ? [.leo, .psi] : [.psi, .leo]
        for index in preferred {
            let path = search.appendingPathComponent(index.rawValue + ".sqlite").path
            do {
                return try PhotosSQLiteStore.snapshot(path: path) { store in
                    let rows = try index == .leo ? leo(store, ids: ids) : psi(store, ids: ids)
                    return rows.mapValues(Self.group)
                }
            } catch let error as SmithError where error.code == "not_found" {
                continue
            }
        }
        throw SmithError(code: "photos_search_index_missing", message: "Photo Library search index is missing.")
    }

    private enum Index: String { case psi, leo }

    private struct Entry {
        let category: Int
        let text: String

        init?(_ row: PhotoSQLRow) {
            guard let content = row.string("content"), let category = row.integer("category") else { return nil }
            let text = content.replacingOccurrences(of: "\0", with: "").precomposedStringWithCanonicalMapping
            guard !text.isEmpty, text.wholeMatch(of: /PG[A-Za-z0-9]+SearchableText/) == nil else { return nil }
            self.category = category
            self.text = text
        }
    }

    private static func group(_ entries: [Entry]) -> PhotoSearchLabels {
        func values(_ psi: Int, _ leo: Int) -> [String] {
            Set(entries.filter { $0.category == psi || $0.category == leo }.map(\.text)).sorted()
        }
        return PhotoSearchLabels(
            labels: values(1500, 4000),
            richLabels: values(1510, 4010),
            landmarks: values(1520, 4020),
            detectedText: values(1203, 4120),
            documentTypes: values(2800, 4080)
        )
    }

    private func psi(_ store: PhotosSQLiteStore, ids: [String]) throws -> [String: [Entry]] {
        var results: [String: [Entry]] = [:]
        let pairs = ids.compactMap(UUID.init(uuidString:)).map { uuid in
            withUnsafeBytes(of: uuid.uuid) { bytes in
                (String(Int64(littleEndian: bytes.loadUnaligned(as: Int64.self))),
                 String(Int64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: Int64.self))))
            }
        }
        for start in stride(from: 0, to: pairs.count, by: 200) {
            let batch = pairs[start..<min(start + 200, pairs.count)]
            let pairsSQL = Array(repeating: "(a.uuid_0 = ? AND a.uuid_1 = ?)", count: batch.count)
                .joined(separator: " OR ")
            try store.forEachRow("""
                SELECT a.uuid_0, a.uuid_1, g.category, g.content_string AS content
                FROM assets a JOIN ga ON ga.assetid = a.rowid JOIN groups g ON g.rowid = ga.groupid
                WHERE g.category IN (1203, 1500, 1510, 1520, 2800) AND (\(pairsSQL))
                """, batch.flatMap { [$0.0, $0.1] }) { row in
                    guard let first = row.integer("uuid_0"), let second = row.integer("uuid_1"),
                          let entry = Entry(row) else { return }
                    let halves = [Int64(first).littleEndian, Int64(second).littleEndian]
                    let uuid = halves.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                    results[uuid.uuidString, default: []].append(entry)
                }
        }
        return results
    }

    private func leo(_ store: PhotosSQLiteStore, ids: [String]) throws -> [String: [Entry]] {
        guard !ids.isEmpty else { return [:] }
        var items: [String: Set<UInt32>] = [:]
        func collect(_ row: PhotoSQLRow, wanted: Set<String>?) {
            guard let id = row.string("identifier") else { return }
            let upper = id.uppercased()
            if let wanted, !wanted.contains(upper) { return }
            guard let blob = row.blob("lexeme_ids") else { return }
            blob.withUnsafeBytes { bytes in
                let size = MemoryLayout<UInt32>.size
                for index in 0..<(bytes.count / size) {
                    let idValue = bytes.loadUnaligned(fromByteOffset: index * size, as: UInt32.self)
                    items[upper, default: []].insert(UInt32(littleEndian: idValue))
                }
            }
        }
        if ids.count > 200 {
            let wanted = Set(ids.map { $0.uppercased() })
            try store.forEachRow("SELECT identifier, lexeme_ids FROM items WHERE type = 1", []) {
                collect($0, wanted: wanted)
            }
        } else {
            let variants = Array(Set(ids.flatMap { [$0, $0.uppercased(), $0.lowercased()] }))
            try store.forEachRow("""
                SELECT identifier, lexeme_ids FROM items WHERE type = 1
                AND identifier IN (\(Self.placeholders(variants.count)))
                """, variants) { collect($0, wanted: nil) }
        }
        let lexicon = try leoLexicon(store, ids: Set(items.values.flatMap { $0 }))
        return items.mapValues { $0.compactMap { lexicon[$0] } }
    }

    private func leoLexicon(_ store: PhotosSQLiteStore, ids: Set<UInt32>) throws -> [UInt32: Entry] {
        guard !ids.isEmpty else { return [:] }
        var lexicon: [UInt32: Entry] = [:]
        if ids.count > 1_000 {
            try store.forEachRow("""
                SELECT lexeme_id, category, content FROM lexicon WHERE type = 1
                AND category IN (4000, 4010, 4020, 4080, 4120) ORDER BY pk
                """, []) { row in
                    guard let raw = row.integer("lexeme_id"), let id = UInt32(exactly: raw),
                          ids.contains(id), let entry = Entry(row) else { return }
                    lexicon[id] = entry
                }
            return lexicon
        }
        let list = Array(ids)
        for start in stride(from: 0, to: list.count, by: 200) {
            let batch = list[start..<min(start + 200, list.count)]
            try store.forEachRow("""
                SELECT lexeme_id, category, content FROM lexicon WHERE type = 1
                AND category IN (4000, 4010, 4020, 4080, 4120) AND lexeme_id IN (\(Self.placeholders(batch.count)))
                ORDER BY pk
                """, batch.map(String.init)) { row in
                    guard let raw = row.integer("lexeme_id"), let id = UInt32(exactly: raw),
                          let entry = Entry(row) else { return }
                    lexicon[id] = entry
                }
        }
        return lexicon
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }
}
