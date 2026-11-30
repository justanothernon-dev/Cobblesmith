import ArgumentParser
import GrannyCore
import GrannyPhotos

extension PhotosCLI {
    struct People: PhotosHostCommand {
        static let configuration = CommandConfiguration(
            abstract: "List named Persons (humans and pets) with asset counts."
        )
        @OptionGroup var options: GrannyOptions
        @OptionGroup var selection: LibraryOption
        @Flag(help: "Count hidden assets.") var includeHidden = false

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            let output = try PhotosService().people(libraryPath: selection.path(host), includeHidden: includeHidden)
            return try render(
                meta: output.meta,
                results: output.results,
                exitCode: output.exitCode,
                preservingFalseFor: ["isSystemLibrary", "isFavorite"],
                preservingEmptyArraysFor: ["results"]
            )
        }
    }
}
