import Foundation
import SmithCore

extension PhotosService {
    public func importAssets(_ request: PhotosImportRequest) async throws -> PhotosResult<PhotoImportReceipt> {
        try await write("import", libraryPath: request.libraryPath, dryRun: request.dryRun) { library in
            let album = try request.album.map { try resolveAlbum($0) }
            let groups = try await PhotosInputPairGrouper.units(paths: request.paths, noPair: request.noPair)
            let digests = PhotosImportDeduplicator.Digests()
            let matches = request.allowDuplicate ? [:]
                : try PhotosImportDeduplicator.matches(groups, library: library, digests: digests)
            let unmatched = groups.filter { matches[$0.primary.url] == nil }
            let duplicates = request.allowDuplicate ? [:]
                : try PhotosImportDeduplicator.batchDuplicates(unmatched, digests: digests)
            let pending = unmatched.filter { duplicates[$0.primary.url] == nil }
            var created: [URL: String] = [:]
            if !request.dryRun, !pending.isEmpty {
                let ids = try await libraryEngine.createAssets(
                    units: pending.map(\.input), targetAlbumID: album?.localIdentifier
                )
                guard ids.count == pending.count, Set(ids).count == ids.count,
                      let records = try? requireAssets(ids), records.count == ids.count else {
                    throw PhotosErrorTranslator.uncertain("the imported Media Assets")
                }
                let canonicalIDs = ids.map(PhotosLibraryIdentityBridge.assetUUID)
                if let album {
                    try verifyMembership(canonicalIDs, album: album, adding: true)
                }
                created = Dictionary(uniqueKeysWithValues: zip(pending.map(\.primary.url), canonicalIDs))
            }
            return groups.map { group in
                let unit = group.input
                let match = matches[group.primary.url]
                let duplicate = duplicates[group.primary.url]
                return PhotoImportReceipt(
                    status: match != nil || duplicate != nil ? .skipped : (request.dryRun ? .previewed : .imported),
                    unitKind: unit.unitKind, sourcePaths: unit.resources.map(\.fileURL.path),
                    id: created[group.primary.url], albumId: album?.id,
                    duplicateOf: match?.id ?? duplicate.flatMap { created[$0] },
                    matchKind: match?.kind ?? (duplicate == nil ? nil : .sha256), dryRun: request.dryRun
                )
            }
        }
    }

    public func editAssets(_ request: PhotosEditRequest) async throws -> PhotosResult<PhotoEditReceipt> {
        if request.title != nil {
            throw SmithError(code: "unsupported_field",
                              message: "Asset title cannot be modified via public PhotoKit; use --caption instead.",
                              exitCode: .usageError,
                              remediation: "Replace --title with --caption.")
        }
        let edit = try PhotoEditPlan(request)
        return try await write("edit", libraryPath: request.libraryPath, dryRun: request.dryRun) { _ in
            try await applyEdits(requireAssets(request.ids).map { (edit, $0) }, dryRun: request.dryRun)
        }
    }

    /// Per-asset edits in one PhotoKit commit: a missing or locked Media Asset means nothing is written.
    public func editAssetsBatch(
        _ items: [PhotosBatchEditItem], dryRun: Bool, libraryPath: String?
    ) async throws -> PhotosResult<PhotoEditReceipt> {
        let plans = try PhotosBatchEditParser.plans(items, dryRun: dryRun, libraryPath: libraryPath)
        return try await write("edit", libraryPath: libraryPath, dryRun: dryRun) { _ in
            // The plans name distinct Media Assets, so the records come back one per plan, in order.
            let assets = try requireAssets(items.map { $0.id.trimmingCharacters(in: .whitespacesAndNewlines) })
            return try await applyEdits(Array(zip(plans, assets)), dryRun: dryRun)
        }
    }

    private func applyEdits(
        _ edits: [(plan: PhotoEditPlan, asset: PhotoEngineAssetRecord)], dryRun: Bool
    ) async throws -> [PhotoEditReceipt] {
        if let locked = edits.first(where: { !$0.asset.canEditProperties }) {
            throw PhotosErrorTranslator.lockedAsset(locked.asset.id)
        }
        let planned = edits.map { (plan: $0.plan, asset: $0.asset, preview: $0.plan.receipt($0.asset)) }
        let previews = planned.map(\.preview)
        let changes = planned.filter { !$0.preview.changedFields.isEmpty }
        guard !dryRun, !changes.isEmpty else { return previews }
        let updated = try await libraryEngine.applyAssetEdits(
            changes.map { $0.plan.mutation($0.asset.localIdentifier) }
        )
        let snapshots = Dictionary(updated.map { ($0.id, $0.snapshot) }, uniquingKeysWith: { first, _ in first })
        guard updated.count == changes.count, changes.allSatisfy({ change in
            snapshots[change.preview.id].map { change.plan.verified($0, expected: change.preview.after) } == true
        }) else { throw PhotosErrorTranslator.uncertain("the edited Media Assets") }
        return previews.map {
            PhotoEditReceipt(id: $0.id, changedFields: $0.changedFields, before: $0.before,
                             after: snapshots[$0.id] ?? $0.before)
        }
    }

    public func createAlbum(
        title: String, dryRun: Bool = false, libraryPath: String? = nil
    ) async throws -> PhotosResult<PhotoAlbumWriteReceipt> {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PhotosErrorTranslator.usage("Supply a nonempty Album title.")
        }
        return try await write("album create", libraryPath: libraryPath, dryRun: dryRun) { _ in
            let matches = try libraryEngine.fetchAlbums().filter {
                ($0.folderPath ?? "").isEmpty && $0.title.caseInsensitiveCompare(title) == .orderedSame
            }
            let album: PhotoEngineAlbumRecord?
            if !matches.isEmpty {
                album = try editableAlbum(matches, query: title)
            } else {
                album = dryRun ? nil : try await libraryEngine.createUserAlbum(title: title)
            }
            return [PhotoAlbumWriteReceipt(action: "create", id: album?.id ?? "", title: album?.title ?? title,
                                           dryRun: dryRun)]
        }
    }

    public func addAlbumMembers(
        album: String, assetIDs: [String], dryRun: Bool = false, libraryPath: String? = nil
    ) async throws -> PhotosResult<PhotoAlbumWriteReceipt> {
        try await changeMembers(album, ids: assetIDs, adding: true, dryRun: dryRun, libraryPath: libraryPath)
    }

    public func removeAlbumMembers(
        album: String, assetIDs: [String], dryRun: Bool = false, libraryPath: String? = nil
    ) async throws -> PhotosResult<PhotoAlbumWriteReceipt> {
        try await changeMembers(album, ids: assetIDs, adding: false, dryRun: dryRun, libraryPath: libraryPath)
    }

    private func changeMembers(
        _ query: String, ids: [String], adding: Bool, dryRun: Bool, libraryPath: String?
    ) async throws -> PhotosResult<PhotoAlbumWriteReceipt> {
        let action = adding ? "add" : "remove"
        return try await write("album \(action)", libraryPath: libraryPath, dryRun: dryRun) { _ in
            let album = try resolveAlbum(query)
            let assets = try requireAssets(ids)
            let wanted = assets.map(\.id)
            guard let current = try libraryEngine.fetchAlbumMembers(albumID: album.localIdentifier) else {
                throw PhotosErrorTranslator.missing(query)
            }
            let members = Set(current)
            let present = wanted.filter { members.contains($0) }
            let absent = wanted.filter { !members.contains($0) }
            let changes = adding ? absent : present
            if !dryRun, !changes.isEmpty {
                let changedIDs = Set(changes)
                let localIDs = assets.filter { changedIDs.contains($0.id) }.map(\.localIdentifier)
                if adding {
                    try await libraryEngine.addAssets(localIDs, toAlbumID: album.localIdentifier)
                } else {
                    try await libraryEngine.removeAssets(localIDs, fromAlbumID: album.localIdentifier)
                }
                try verifyMembership(wanted, album: album, adding: adding)
            }
            return [PhotoAlbumWriteReceipt(action: action, id: album.id, title: album.title,
                                           addedIds: adding ? absent : [], alreadyPresentIds: adding ? present : [],
                                           removedIds: adding ? [] : present, notPresentIds: adding ? [] : absent,
                                           dryRun: dryRun)]
        }
    }

    private func verifyMembership(_ ids: [String], album: PhotoEngineAlbumRecord, adding: Bool) throws {
        guard let current = try? libraryEngine.fetchAlbumMembers(albumID: album.localIdentifier) else {
            throw PhotosErrorTranslator.uncertain("Album membership")
        }
        let members = Set(current)
        guard ids.allSatisfy({ members.contains($0) == adding }) else {
            throw PhotosErrorTranslator.uncertain("Album membership")
        }
    }

    private func resolveAlbum(_ query: String) throws -> PhotoEngineAlbumRecord {
        let albums = try libraryEngine.fetchAlbums()
        let ids = albums.filter { $0.localIdentifier.caseInsensitiveCompare(query) == .orderedSame ||
            PhotosLibraryIdentityBridge.assetUUID($0.id) == query.uppercased() }
        let matches = ids.isEmpty ? albums.filter {
            let path = [$0.folderPath, $0.title].compactMap { $0 }.joined(separator: "/")
            return path.caseInsensitiveCompare(query) == .orderedSame
                || $0.title.caseInsensitiveCompare(query) == .orderedSame
        } : ids
        return try editableAlbum(matches, query: query)
    }

    private func editableAlbum(_ matches: [PhotoEngineAlbumRecord], query: String) throws -> PhotoEngineAlbumRecord {
        guard let album = matches.first else { throw PhotosErrorTranslator.missing(query) }
        guard matches.count == 1 else {
            let candidates = matches.sorted { $0.id < $1.id }.map {
                SmithCandidate(id: $0.id, title: $0.title, source: $0.folderPath ?? "/")
            }
            throw SmithError(code: "ambiguous_target", message: "Several Albums match \(query). Specify an Album ID.",
                              exitCode: .ambiguousTarget, candidates: candidates)
        }
        guard album.isEditableUserAlbum else { throw PhotosErrorTranslator.lockedAlbum(album.id) }
        return album
    }

    private func requireAssets(_ ids: [String]) throws -> [PhotoEngineAssetRecord] {
        guard !ids.isEmpty else { throw PhotosErrorTranslator.usage("Supply at least one Media Asset ID.") }
        let distinct = PhotosLibraryIdentityBridge.preferredAssetIDs(ids)
        let records = try libraryEngine.fetchAssets(ids: distinct)
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try distinct.map {
            guard let record = byID[PhotosLibraryIdentityBridge.assetUUID($0)] else {
                throw PhotosErrorTranslator.missing($0)
            }
            return record
        }
    }

    private func write<T: Encodable & Sendable>(
        _ command: String, libraryPath: String?, dryRun: Bool, _ body: (URL) async throws -> [T]
    ) async throws -> PhotosResult<T> {
        do {
            let library = try requirePhotoKitSystemLibrary(libraryPath: libraryPath)
            let results = try await body(library)
            return SmithPage(outcome: SmithOutcome(total: results.count, dryRun: dryRun),
                             extras: PhotosOutcomeExtras(), results: results)
        } catch {
            throw PhotosErrorTranslator.translate(error)
        }
    }
}
