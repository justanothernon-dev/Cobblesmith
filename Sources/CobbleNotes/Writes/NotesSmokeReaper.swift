import Foundation
import SmithCore

public struct NotesSmokeReaper: Sendable {
    public init() {}

    public static func validateSmokeName(_ candidate: String) throws {
        guard candidate.hasPrefix(SmithSmokePrefix.requiredPrefix) else {
            throw NotesErrors.usage("invalid_smoke_prefix", "Use a disposable folder beginning with the smoke prefix.")
        }
    }

    public func reapOrphanedSmokeFolders(
        serviceConfiguration: NotesServiceConfiguration,
        bridge: any NotesBridgeControlling
    ) throws -> [String] {
        let targets = try serviceConfiguration.withWriteReader(.init(smoke: true), requireWAL: false) { reader in
            reader.folders.values.filter {
                $0.name.hasPrefix(SmithSmokePrefix.requiredPrefix) && $0.type == 0 &&
                    $0.kind == "folder" && !reader.isInTrash($0)
            }.sorted { $0.path.count > $1.path.count }.map { ($0.identifier, reader.coreID($0)) }
        }
        for (_, key) in targets { try bridge.trashFolder(folderCoreDataID: key) }
        return targets.map(\.0)
    }
}
