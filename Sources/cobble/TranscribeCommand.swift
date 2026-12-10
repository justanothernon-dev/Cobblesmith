import ArgumentParser
import CobblePhone
import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithMLContract

struct Transcribe: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local media files, a Voice Memo, or a Voicemail on-device."
    )
    static let defaultView: OutputView = .summary

    @Argument(help: "Local AMR, WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String] = []

    @Option(help: "Resolve and transcribe a Voice Memo by ID or title query.")
    var memo: String?

    @Option(help: "Resolve and transcribe a Voicemail by UUID.")
    var voicemail: String?

    @Option(help: "On-device transcription engine.")
    var engine: TranscriptionEngineKind = .fluid

    @OptionGroup var contract: TranscribeContractOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var options: CobbleOptions

    /// Voicemail transcription always stages raw bytes in the Permission Host and decodes outside it.
    var route: CommandRoute {
        let local = (memo == nil && voicemail == nil)
            || (voicemail == nil && !engine.supports(diarize: contract.diarize))
        let domain = (voicemail != nil && memo == nil)
            ? CobbleVoicemailDomain.descriptor : CobbleMemosDomain.descriptor
        var route = CommandRoute.host(domain: domain, rendered).runningLocally(when: local)
        if let voicemail {
            route.callerHandoff = { call in try await transcribeVoicemail(id: voicemail, call: call) }
            return route
        }
        guard engine == .fluid, let memo else { return route }
        route.callerHandoff = { call in
            let bridge = try await MLBridge.verified()
            let reply = try await call.send(["memos", "stage", "--", memo], .concurrent)
            guard reply.exitCode == SmithExitCode.success.rawValue else { return reply }
            let staged = try Self.stagedMemo(fromHostReply: reply.stdout)
            return try await transcribe(staged, through: bridge, callerCwd: call.callerCwd)
        }
        return route
    }

    func validate() throws {
        let inputs = [!files.isEmpty, memo != nil, voicemail != nil]
        guard inputs.filter({ $0 }).count == 1 else {
            throw ValidationError("Choose exactly one input: files, --memo <id-or-title>, or --voicemail <uuid>.")
        }
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try engine.validate(configuration: contract.engineConfiguration)
        guard voicemail == nil else {
            throw SmithError(
                code: "unsupported_command",
                message: "Voicemail transcription runs outside the Permission Host after staging.",
                exitCode: .usageError
            )
        }
        switch engine {
        case .apple:
            return try await transcribeWithAppleSpeech(host: host)
        case .fluid:
            guard host == nil else {
                throw SmithError(
                    code: "unsupported_command",
                    message: "Fluid transcription of a staged recording runs in the caller.",
                    exitCode: .usageError
                )
            }
            let cwd = FileManager.default.currentDirectoryPath
            guard let memo else {
                let arguments = mlArguments(callerCwd: cwd) + ["--"] + files
                return try await MLBridge.transcriptionTransport {
                    try await MLBridge.verified().forward(arguments)
                }.transcribe(.files(files.map { URL(fileURLWithPath: $0) }), options: transcriptionOptions(cwd: cwd))
            }
            let bridge = try await MLBridge.verified()
            // `--direct`: this process reads the Voice Memos library itself, so it stages the audio too.
            let staged = try await VoiceMemoStagingService(store: LiveTSRPVoiceMemosStore()).stage(matching: memo)
            return try await transcribe(staged, through: bridge, callerCwd: cwd)
        }
    }

    private func transcribeVoicemail(
        id: String, call: CallerHandoff
    ) async throws -> PermissionHostOneShotResult {
        try engine.validate(configuration: contract.engineConfiguration)
        if engine == .apple, PermissionHostContext.current().isRunningInsidePermissionHost {
            throw SmithError.directNotAllowed(domainId: "voicemail")
        }
        guard VoicemailService.isValidID(id) else { throw PhoneErrors.invalidVoicemailID(id) }
        let bridge = engine == .fluid ? try await MLBridge.verified() : nil
        return try await call.lease(["voicemail", "stage", "--", id]) { line in
            let staged: StagedVoicemail = try Self.stagedRecording(
                from: Data(line.utf8), errorCode: "voicemail_stage_failed", name: "Voicemail"
            )
            return try await withStagedVoicemail(staged) { url, source, root in
                if let bridge {
                    return try await forwardResolved(
                        url, source: source, protectedRoots: [root], through: bridge, callerCwd: call.callerCwd
                    )
                }
                let service = TranscriptionService(engine: AppleSpeechTranscriptionEngine())
                let item = try await service.transcribeResolvedAudio(
                    at: url, source: source, options: transcriptionOptions(cwd: call.callerCwd), protectedRoots: [root]
                )
                return try renderPage(SmithPage(results: [item]))
            }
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

    /// Hands a staged Voice Memo to the Model Listener or `cobble-ml` and removes the staging directory
    /// whether or not it succeeds.
    private func transcribe(
        _ staged: StagedVoiceMemo, through bridge: MLBridge, callerCwd: String
    ) async throws -> PermissionHostOneShotResult {
        defer { Self.removeStagingDirectory(staged.tempDir) }
        let library = LiveTSRPVoiceMemosStore().recordingsDirectory
        return try await forwardResolved(
            URL(fileURLWithPath: staged.stagedPath),
            source: TranscriptionSourceLabel(memoId: staged.memo.id, title: staged.memo.title),
            protectedRoots: library.map { [$0] } ?? [],
            through: bridge, callerCwd: callerCwd
        )
    }

    private func forwardResolved(
        _ url: URL, source: TranscriptionSourceLabel, protectedRoots: [URL],
        through bridge: MLBridge, callerCwd: String
    ) async throws -> PermissionHostOneShotResult {
        var sourceArguments = [String]()
        if let memoId = source.memoId { sourceArguments += ["--memo-id", memoId] }
        if let title = source.title { sourceArguments += ["--memo-title", title] }
        if let voicemailId = source.voicemailId { sourceArguments += ["--voicemail-id", voicemailId] }
        let roots = protectedRoots.flatMap { ["--protected-root", $0.path] }
        let forwarded = mlArguments(callerCwd: callerCwd) + sourceArguments + roots + ["--", url.path]
        return try await MLBridge.transcriptionTransport { try await bridge.forward(forwarded) }.transcribe(
            .resolved(url, source: source, protectedRoots: protectedRoots),
            options: transcriptionOptions(cwd: callerCwd)
        )
    }

    private func withStagedVoicemail(
        _ staged: StagedVoicemail,
        perform: (URL, TranscriptionSourceLabel, URL) async throws -> PermissionHostOneShotResult
    ) async throws -> PermissionHostOneShotResult {
        let token = SmithSignalCleanup.register { Self.removeStagingDirectory(staged.tempDir) }
        defer {
            Self.removeStagingDirectory(staged.tempDir)
            SmithSignalCleanup.unregister(token)
        }
        return try await perform(
            URL(fileURLWithPath: staged.stagedPath), TranscriptionSourceLabel(voicemailId: staged.id),
            VoicemailStorePaths.assetsDirectoryURL(in: VoicemailStorePaths.defaultDataStoreURL())
        )
    }

    private func transcriptionOptions(cwd: String) -> TranscriptionOptions {
        contract.transcriptionOptions(view: viewOptions.view ?? Self.defaultView) { path in
            URL(fileURLWithPath: SmithPaths.resolvePath(path, relativeTo: cwd)).standardizedFileURL.path
        }
    }

    private func mlArguments(callerCwd: String) -> [String] {
        ["transcribe"] + contract.forwardedArguments(view: viewOptions.view ?? Self.defaultView) { path in
            URL(fileURLWithPath: SmithPaths.resolvePath(path, relativeTo: callerCwd)).standardizedFileURL.path
        }
    }

    static func stagedMemo(fromHostReply stdout: Data) throws -> StagedVoiceMemo {
        try stagedRecording(
            from: stdout,
            errorCode: "voice_memo_stage_failed", name: "Voice Memo"
        )
    }

    private struct StageReply<Item: Decodable>: Decodable { let results: [Item] }

    private static func stagedRecording<Item: Decodable>(
        from stdout: Data, errorCode: String, name: String
    ) throws -> Item {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let staged = try? decoder.decode(StageReply<Item>.self, from: stdout).results.first else {
            if let root = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any],
               let first = (root["results"] as? [[String: Any]])?.first,
               let leakedDir = first["tempDir"] as? String {
                removeStagingDirectory(leakedDir)
            }
            throw SmithError(
                code: errorCode, message: "The Permission Host did not return a staged \(name).",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return staged
    }

    /// Removes only a directory the staging service names, so a malformed reply cannot delete anything else.
    static func removeStagingDirectory(_ path: String) {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let name = directory.lastPathComponent
        guard name.hasPrefix(VoiceMemoStagingService.directoryPrefix)
                || name.hasPrefix(VoicemailStagingService.directoryPrefix) else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}
