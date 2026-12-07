import Foundation
import SmithCore

public struct NotesSmokeReaper: Sendable {
    public init() {}

    public static func validateSmokeName(_ candidate: String) throws {
        guard candidate.hasPrefix(SmithSmokePrefix.requiredPrefix) else {
            throw NotesErrors.usage("invalid_smoke_prefix", "Use a disposable folder beginning with the smoke prefix.")
        }
    }

    public func reapOrphanedSmokeFolders(using coordinator: NotesWriteCoordinator) async throws -> [String] {
        try await coordinator.prepareForWrite()
        let targets = try coordinator.serviceConfiguration.withWriteReader(
            .init(smoke: true), requireWAL: false
        ) { reader in
            reader.folders.values.filter {
                $0.name.hasPrefix(SmithSmokePrefix.requiredPrefix) && $0.type == 0 &&
                    $0.kind == "folder" && !reader.isInTrash($0)
            }.sorted { $0.path.count > $1.path.count }.map(\.identifier)
        }
        for id in targets {
            _ = try await coordinator.trashFolder(.init(folder: id), requiringSmokePrefix: true)
        }
        return targets
    }
}
