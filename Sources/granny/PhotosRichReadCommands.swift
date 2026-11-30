import ArgumentParser
import GrannyCore
import GrannyPhotos

extension PhotoPersonDetectionKind: ExpressibleByArgument {
    public static var allValueStrings: [String] { allCases.filter { $0 != .unknown }.map(\.rawValue) }

    public init?(argument: String) {
        guard Self.allValueStrings.contains(argument) else { return nil }
        self.init(rawValue: argument)
    }
}

extension PhotosCLI {
    struct People: PhotosHostCommand {
        static let configuration = CommandConfiguration(
            abstract: "List named Persons and optionally unnamed Face Clusters with asset counts."
        )
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Flag(help: "Count hidden assets.") var includeHidden = false
        @Flag(help: "Include unnamed Face Clusters and sort by asset count.") var includeUnnamed = false
        @Option(parsing: .unconditional, help: "Minimum number of visible, non-trashed Media Assets.")
        var minFaces: Int?
        @Option(help: "Filter by detection kind (repeatable).") var detectionKind: [PhotoPersonDetectionKind] = []
        @Option(parsing: .unconditional, help: "Maximum number of results.") var limit: Int?
        @Option(parsing: .unconditional, help: "Maximum representative Media Assets per Person or Face Cluster.")
        var samples: Int?

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            let output = try PhotosService().people(
                libraryPath: selection.path(host), includeHidden: includeHidden, includeUnnamed: includeUnnamed,
                minFaces: minFaces, detectionKinds: detectionKind, limit: limit, samples: samples
            )
            return try render(
                meta: output.meta,
                results: output.results,
                exitCode: output.exitCode,
                preservingFalseFor: ["isSystemLibrary", "isFavorite", "isNamed"],
                preservingEmptyArraysFor: ["results", "sampleAssetIds"]
            )
        }
    }
}
