import ArgumentParser
import Foundation
import GrannyCore
import GrannyTranscription

struct Transcribe: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local audio and video files on-device."
    )

    @Argument(help: "Local WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String]

    @Flag(help: "Include word-level timestamps.")
    var words = false

    @Flag(help: "Use cached models and disable network downloads.")
    var offline = false

    @Flag(help: "Attach anonymous speaker labels using Nemotron 3 diarization.")
    var diarize = false

    @OptionGroup var options: GrannyOptions

    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult {
        let service = TranscriptionService(engine: FluidAudioTranscriptionEngine())
        let transcriptionOptions = TranscriptionOptions(includeWords: words, offline: offline, diarize: diarize)
        var results: [TranscriptionResultItem] = []
        for file in files {
            let url = URL(fileURLWithPath: file)
            results.append(try await service.transcribeFile(at: url, options: transcriptionOptions))
        }
        return try response(results)
    }
}
