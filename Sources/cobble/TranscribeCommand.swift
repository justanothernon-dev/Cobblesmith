import ArgumentParser
import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithMLContract

struct Transcribe: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local audio and video files, or a Voice Memo, on-device."
    )
    static let defaultView: OutputView = .summary

    @Argument(help: "Local WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String] = []

    @Option(help: "Resolve and transcribe a Voice Memo by ID or title query.")
    var memo: String?

    @Option(help: "On-device transcription engine.")
    var engine: TranscriptionEngineKind = .fluid

    @OptionGroup var contract: TranscribeContractOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var options: CobbleOptions

    /// Reading Voice Memos needs the Permission Host's grants; local files and early usage errors stay local.
    /// The fluid engine runs in `cobble-ml`, never in the host, so the host only stages a Voice Memo's audio
    /// and the caller hands the staged copy to `cobble-ml`.
    var route: CommandRoute {
        let local = memo == nil || !engine.supports(diarize: contract.diarize)
        var route = CommandRoute.host(rendered).runningLocally(when: local)
        if !local, engine == .fluid, let memo {
            route.callerHandoff = { call in
                let bridge = try await MLBridge.verified()
                let reply = try await call.send(["memos", "stage", "--", memo], .concurrent)
                guard reply.exitCode == SmithExitCode.success.rawValue else { return reply }
                let staged = try Self.stagedMemo(fromHostReply: reply.stdout)
                return try await transcribe(staged, through: bridge, callerCwd: call.callerCwd)
            }
        }
        return route
    }

    func validate() throws {
        if memo != nil, !files.isEmpty {
            throw ValidationError("Pass either --memo or input files, not both.")
        }
        if memo == nil, files.isEmpty {
            throw ValidationError("Pass one or more input files, or --memo <id-or-title>.")
        }
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try engine.validate(configuration: contract.engineConfiguration)
        switch engine {
        case .apple:
            return try await transcribeWithAppleSpeech(host: host)
        case .fluid:
            guard host == nil else {
                throw SmithError(
                    code: "unsupported_command",
                    message: "The Permission Host stages Voice Memos; cobble-ml transcribes them for the caller.",
                    exitCode: .usageError
                )
            }
            let bridge = try await MLBridge.verified()
            let cwd = FileManager.default.currentDirectoryPath
            guard let memo else {
                return try await bridge.forward(mlArguments(callerCwd: cwd) + ["--"] + files)
            }
            // `--direct`: this process reads the Voice Memos library itself, so it stages the audio too.
            let staged = try await VoiceMemoStagingService(store: LiveTSRPVoiceMemosStore()).stage(matching: memo)
            return try await transcribe(staged, through: bridge, callerCwd: cwd)
        }
    }

    private func transcribeWithAppleSpeech(host: WarmHostInvocation?) async throws -> PermissionHostOneShotResult {
        let service = TranscriptionService(engine: AppleSpeechTranscriptionEngine())
        let transcriptionOptions = contract.transcriptionOptions(view: viewOptions.view ?? Self.defaultView) {
            WarmHostInvocation.resolvePath($0, host: host)
        }
        if let memo {
            let item = try await service.transcribeMemo(
                matching: memo, store: LiveTSRPVoiceMemosStore(), options: transcriptionOptions
            )
            return try renderPage(SmithPage(results: [item]))
        }
        let batch = try await service.transcribeBatch(
            urls: files.map { URL(fileURLWithPath: $0) },
            options: transcriptionOptions
        )
        return try renderPage(SmithPage(results: batch.items, hasBatchPartialFailure: batch.partialFailure))
    }

    /// Hands a staged Voice Memo to `cobble-ml` and removes the staging directory whether or not it succeeds.
    private func transcribe(
        _ staged: StagedVoiceMemo, through bridge: MLBridge, callerCwd: String
    ) async throws -> PermissionHostOneShotResult {
        defer { Self.removeStagingDirectory(staged.tempDir) }
        var arguments = mlArguments(callerCwd: callerCwd)
        arguments += ["--memo-id", staged.memo.id, "--memo-title", staged.memo.title]
        if let library = LiveTSRPVoiceMemosStore().recordingsDirectory {
            arguments += ["--protected-root", library.path]
        }
        return try await bridge.forward(arguments + ["--", staged.stagedPath])
    }

    private func mlArguments(callerCwd: String) -> [String] {
        ["transcribe"] + contract.forwardedArguments(view: viewOptions.view ?? Self.defaultView) { path in
            URL(fileURLWithPath: SmithPaths.resolvePath(path, relativeTo: callerCwd)).standardizedFileURL.path
        }
    }

    private static func stagedMemo(fromHostReply stdout: Data) throws -> StagedVoiceMemo {
        struct Reply: Decodable { let results: [StagedVoiceMemo] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let staged = try? decoder.decode(Reply.self, from: stdout).results.first else {
            throw SmithError(
                code: "voice_memo_stage_failed",
                message: "The Permission Host did not return a staged Voice Memo.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return staged
    }

    /// Removes only a directory the staging service names, so a malformed reply cannot delete anything else.
    private static func removeStagingDirectory(_ path: String) {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        guard directory.lastPathComponent.hasPrefix(VoiceMemoStagingService.directoryPrefix) else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}
