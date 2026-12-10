import Darwin
import Foundation
import SmithCore
import SmithMLContract
import SmithSubprocess

/// Hands ML work from `cobble` to the sibling `cobble-ml` executable, so no model code links into `cobble`
/// or the Permission Host. `cobble-ml`'s stdout and exit code come back verbatim.
struct MLBridge: Sendable {
    let executableURL: URL

    /// Finds `cobble-ml` beside the running `cobble`, in the installed location, then on `PATH`.
    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> MLBridge {
        guard let url = MLRuntimePaths.locateExecutable(
            invokedExecutable: invokedExecutableURL(), environment: environment
        ) else {
            throw SmithError(
                code: "capability_not_built",
                message: "This command needs cobble-ml, which is not installed beside cobble or on PATH.",
                exitCode: .usageError,
                remediation: "Build cobble-ml with: \(MLRuntimePaths.buildCommand)"
            )
        }
        return MLBridge(executableURL: url)
    }

    /// Locates `cobble-ml` and refuses one built from a different commit than this `cobble`.
    static func verified() async throws -> MLBridge {
        let bridge = try locate()
        let status = try await bridge.status()
        try bridge.checkCommit(status)
        return bridge
    }

    static func verifiedStatus() async throws -> MLRuntimeStatus {
        let bridge = try locate()
        let status = try await bridge.status()
        try bridge.checkCommit(status)
        return status
    }

    private func checkCommit(_ status: MLRuntimeStatus) throws {
        guard status.commit == SmithCore.buildCommit else {
            throw SmithError(
                code: "ml_version_mismatch",
                message: "cobble-ml at \(executableURL.path) was built from commit \(status.commit), "
                    + "but cobble was built from \(SmithCore.buildCommit).",
                exitCode: .usageError,
                remediation: "Rebuild both from one checkout with scripts/install-macos.sh."
            )
        }
    }

    /// What `cobble doctor` reports: where `cobble-ml` is and what its `status` says. It loads no model,
    /// and an absent or unresponsive `cobble-ml` is reported rather than thrown.
    static func observe() async -> MLRuntimeObservation {
        guard let bridge = try? locate() else { return .absent }
        let path = bridge.executableURL.path
        guard let status = try? await bridge.status(timeout: .seconds(5)) else {
            return MLRuntimeObservation(binaryPath: path, commit: nil, traits: [], cachedModels: [])
        }
        return status.observation(binaryPath: path)
    }

    func status(timeout: Duration = .seconds(30)) async throws -> MLRuntimeStatus {
        let result = try await run(["status"], timeout: timeout)
        guard result.exitCode == 0,
              let status = try? JSONDecoder().decode(MLRuntimeStatus.self, from: result.stdout) else {
            throw SmithError(
                code: "ml_runtime_failed",
                message: "cobble-ml at \(executableURL.path) did not report its status.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Rebuild cobble-ml with: \(MLRuntimePaths.buildCommand)"
            )
        }
        return status
    }

    /// Runs one `cobble-ml` subcommand to completion and returns its output and exit code unchanged.
    func forward(_ arguments: [String], stdinData: Data? = nil) async throws -> PermissionHostOneShotResult {
        // Long recordings and first-time model compiles run far past ordinary subprocess deadlines.
        let result = try await run(arguments, stdinData: stdinData, timeout: .seconds(12 * 60 * 60))
        return PermissionHostOneShotResult(exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr)
    }

    static func classify<Input>(
        _ contract: ClassifyOptions<Input>, batchInput: Data? = nil
    ) async throws -> PermissionHostOneShotResult {
        let cwd = FileManager.default.currentDirectoryPath
        func resolve(_ path: String) -> String { SmithPaths.resolvePath(path, relativeTo: cwd) }
        let input = try batchInput ?? contract.jsonl.map {
            try ClassifyBatchInput.read(path: $0 == "-" ? "-" : resolve($0))
        }
        let lines = try input.map { try ClassifyBatchInput.parse($0, defaults: contract) }
        if let client = try listenerClient() {
            do {
                if let lines {
                    do {
                        let items = try await client.classify(lines, relativeTo: cwd, offline: contract.offline)
                        let partial = items.contains { $0.error != nil }
                        return try SmithRenderer.renderList(SmithPage(results: items, hasBatchPartialFailure: partial))
                    } catch let partialFallback as ModelListenerXPCClient.PartialClassifyFallback {
                        return try await finishPartialClassify(
                            input: input, lines: lines, completed: partialFallback.completed,
                            contract: contract, resolve: resolve
                        )
                    }
                }
                let text = try contract.text ?? contract.textFile.map {
                    try readUTF8TextFile(atPath: resolve($0))
                } ?? ""
                let item = ClassifyBatchItem(options: try contract.optionSet(), question: contract.question,
                                             text: text, imagePath: contract.image)
                let answers = try await client.classify([.init(id: nil, item: .success(item))],
                                                        relativeTo: cwd, offline: contract.offline, singleItem: true)
                guard let answer = answers.first else { throw ModelListenerXPC.invalidMessage }
                if let failure = answer.error {
                    throw SmithError(code: failure.code, message: failure.message, exitCode: .usageError)
                }
                return try SmithRenderer.renderList(SmithPage(results: [answer]))
            } catch is ModelListenerXPCClient.Fallback {}
        }
        var arguments = contract.forwardedArguments(resolvePath: resolve)
        if batchInput != nil { arguments += ["--jsonl", "-"] }
        return try await verified().forward(["classify"] + arguments, stdinData: input)
    }

    /// Asks one yes-or-no `question` about each of `texts` in a single batch, answering in input order: on the
    /// Model Listener's warm model, or a one-shot `cobble-ml classify --jsonl`. It never downloads a model.
    static func classifyYesNo(question: String, texts: [String]) async throws -> [ClassifyBatchResultItem] {
        if let client = try listenerClient() {
            let options = try ClassifyOptionSet.parse(nil, kind: .noul)
            let lines = texts.map {
                let item = ClassifyBatchItem(options: options, question: question, text: $0)
                return ClassifyBatchLine(id: nil, item: .success(item))
            }
            do {
                return try await client.classify(lines, relativeTo: "/", offline: true)
            } catch is ModelListenerXPCClient.Fallback {}
        }
        let input = try texts.map { try JSONEncoder().encode(["text": $0]) }.joined(separator: Data("\n".utf8))
        let result = try await verified().forward(
            ["classify", "--schema", "noul", "--question", question, "--jsonl", "-", "--offline"],
            stdinData: Data(input)
        )
        return try batchClassifications(from: result)
    }

    /// Embeds `texts` exactly as given. An installed Model Listener serves them from its warm model;
    /// without one, a one-shot `cobble-ml embed` does. With `offline` no model is ever downloaded.
    static func embedTexts(_ texts: [String], offline: Bool = false) async throws -> EmbeddedTextBatch {
        if let client = try listenerClient() {
            do {
                return try await client.request(.embed, ListenerEmbedRequest(texts: texts, offline: offline),
                                                as: EmbeddedTextBatch.self).0
            } catch is ModelListenerXPCClient.Fallback {}
        }
        return try await verified().embedInSubprocess(texts, offline: offline)
    }

    /// Speaks `request.text` into its output file. An installed Model Listener synthesizes the audio and
    /// `cobble` writes the file; without one, or when the listener has no speech model, a one-shot
    /// `cobble-ml speak` does both.
    static func speak(
        _ request: SpeakRequest, subprocessArguments: [String]
    ) async throws -> PermissionHostOneShotResult {
        try await SpeechTransport(client: listenerClient()) {
            try await speechBridge().forward(["speak"] + subprocessArguments)
        }.speak(request)
    }

    /// The transport for a `cobble transcribe --engine fluid` run: an installed Model Listener's warm model
    /// for a plain run, and otherwise `runSubprocess`, the one-shot `cobble-ml transcribe`.
    static func transcriptionTransport(
        runSubprocess: @escaping TranscriptionTransport.Subprocess
    ) -> TranscriptionTransport {
        TranscriptionTransport(listener: listenerClient, rawFallback: transcribeOneFile, subprocess: runSubprocess)
    }

    /// If one file in a warm batch loses admission, keep prior exports and run just that file one-shot.
    private static func transcribeOneFile(_ url: URL, offline: Bool) async throws -> RawTranscriptionOutput {
        let arguments = ["transcribe", "--inline", "--view", "full", "--words"]
            + (offline ? ["--offline"] : []) + ["--", url.path]
        let reply = try await verified().forward(arguments)
        struct Page: Decodable { let results: [TranscriptionResultItem] }
        guard reply.exitCode == 0, let item = try? JSONDecoder().decode(Page.self, from: reply.stdout).results.first,
              let text = item.text, let duration = item.duration else {
            throw SmithError.reported(stdout: reply.stdout, exitCode: reply.exitCode)
                ?? SmithError(code: "ml_runtime_failed", message: "cobble-ml returned no transcript.",
                              exitCode: .runtimeOrUncertainFailure)
        }
        return RawTranscriptionOutput(text: text, duration: duration, words: item.words ?? [],
                                      segments: item.segments ?? [])
    }

    private static func listenerClient() throws -> ModelListenerXPCClient? {
        let home = SmithPaths.homeDirectoryURL()
        guard FileManager.default.fileExists(atPath: MLRuntimePaths.listenerPlistURL(home: home).path),
              let located = MLRuntimePaths.locateExecutable(invokedExecutable: invokedExecutableURL()),
              located.resolvingSymlinksInPath().standardizedFileURL ==
                MLRuntimePaths.installedExecutableURL(home: home).resolvingSymlinksInPath().standardizedFileURL else {
            return nil
        }
        return try ModelListenerXPCClient.live()
    }

    /// Embeds recordings or images with a one-shot `cobble-ml embed-media`. The vectors share the text model's
    /// ID and vector space, so a text query ranks them beside text.
    static func embedMedia(_ request: EmbedMediaRequest, offline: Bool = false) async throws -> EmbeddedTextBatch {
        let bridge = try await verified()
        // Long recordings and a first-time compile of the GPU encoders run well past a minute.
        let result = try await bridge.run(request.arguments(offline: offline), timeout: .seconds(2 * 60 * 60))
        return try bridge.embeddedBatch(from: result)
    }

    private func embedInSubprocess(_ texts: [String], offline: Bool) async throws -> EmbeddedTextBatch {
        let payload = try JSONEncoder().encode(EmbedRequest(texts: texts))
        let arguments = ["embed"] + (offline ? ["--offline"] : [])
        return try embeddedBatch(from: try await run(arguments, stdinData: payload, timeout: .seconds(60 * 60)))
    }

    /// The batch an `embed` or `embed-media` run printed, or the typed error it reported.
    private func embeddedBatch(from result: SubprocessResult) throws -> EmbeddedTextBatch {
        if result.exitCode == 0, let batch = try? JSONDecoder().decode(EmbeddedTextBatch.self, from: result.stdout) {
            return batch
        }
        if let reported = SmithError.reported(stdout: result.stdout, exitCode: result.exitCode) {
            throw reported
        }
        throw SmithError(
            code: "ml_runtime_failed",
            message: "cobble-ml at \(executableURL.path) returned no embeddings (exit \(result.exitCode)).",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    /// The Model Listener's launchd job for this user, driven through `/bin/launchctl`.
    static func listenerAgent() -> ModelListenerLaunchAgent {
        ModelListenerLaunchAgent(launchctl: { arguments in
            let runner = SubprocessRunnerRegistry.defaultRunner ?? LiveSubprocessRunner()
            guard let result = try? await runner.run(SubprocessInvocation(
                executablePath: "/bin/launchctl", arguments: arguments, timeout: .seconds(15)
            )) else {
                return (exitCode: -1, stdout: "launchctl did not run.")
            }
            let output = result.stdout + result.stderr
            return (exitCode: result.exitCode, stdout: String(bytes: output, encoding: .utf8) ?? "")
        })
    }

    private func run(
        _ arguments: [String], stdinData: Data? = nil, timeout: Duration
    ) async throws -> SubprocessResult {
        let runner = SubprocessRunnerRegistry.defaultRunner ?? LiveSubprocessRunner()
        do {
            return try await runner.run(SubprocessInvocation(
                executablePath: executableURL.path, arguments: arguments, stdinData: stdinData, timeout: timeout
            ))
        } catch let SubprocessFailure.outputLimitExceeded(_, limit) {
            throw SmithError(
                code: "ml_output_limit_exceeded",
                message: "cobble-ml at \(executableURL.path) wrote more than \(limit) bytes of output.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: false
            )
        } catch let failure as SubprocessFailure {
            throw SmithError(
                code: "ml_runtime_failed",
                message: "cobble-ml at \(executableURL.path) did not finish: \(Self.describe(failure))",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private static func describe(_ failure: SubprocessFailure) -> String {
        switch failure {
        case .timedOut(_, let timeout): "it ran past \(timeout)."
        case .launchFailed(_, let message): "it could not start (\(message))."
        case .signaled(_, let signal): "it stopped on signal \(signal)."
        case .outputLimitExceeded(_, let limit): "it wrote more than \(limit) bytes of output."
        }
    }

    /// The path this process was launched from, before symlinks are resolved, so a copied or linked
    /// `cobble` looks beside itself first.
    static func invokedExecutableURL() -> URL? {
        var size = UInt32(0)
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        if _NSGetExecutablePath(&buffer, &size) == 0,
           let path = String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) {
            return URL(fileURLWithPath: path)
        }
        guard let invoked = CommandLine.arguments.first, invoked.contains("/") else { return nil }
        return URL(fileURLWithPath: invoked)
    }
}

extension MLBridge {
    static func batchClassifications(from result: PermissionHostOneShotResult) throws -> [ClassifyBatchResultItem] {
        // Exit 5 still carries a page, with the failed lines' errors inline.
        struct ClassifyFallbackPage: Decodable { let results: [ClassifyBatchResultItem] }
        if let page = try? JSONDecoder().decode(ClassifyFallbackPage.self, from: result.stdout) {
            return page.results
        }
        throw SmithError.reported(stdout: result.stdout, exitCode: result.exitCode) ?? SmithError(
            code: "ml_runtime_failed",
            message: "cobble-ml returned no classifications (exit \(result.exitCode)).",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

private extension MLBridge {
    static func finishPartialClassify<Input: ClassifyInputOptions>(
        input: Data?, lines: [ClassifyBatchLine], completed: [Int: ClassifyBatchResultItem],
        contract: ClassifyOptions<Input>, resolve: (String) -> String
    ) async throws -> PermissionHostOneShotResult {
        let rawLines = (input.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasSuffix("\r") ? String($0.dropLast()) : String($0) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let pendingIndices = lines.indices.filter { completed[$0] == nil }
        guard rawLines.count == lines.count, !pendingIndices.isEmpty else {
            var arguments = contract.forwardedArguments(resolvePath: resolve)
            if input != nil { arguments += ["--jsonl", "-"] }
            return try await verified().forward(["classify"] + arguments, stdinData: input)
        }
        let pendingInput = Data(pendingIndices.map { rawLines[$0] }.joined(separator: "\n").utf8)
        var arguments = contract.forwardedArguments(resolvePath: resolve)
        if !arguments.contains("--jsonl") { arguments += ["--jsonl", "-"] }
        let oneShot = try await verified().forward(["classify"] + arguments, stdinData: pendingInput)
        let pendingAnswers = try batchClassifications(from: oneShot)
        guard pendingAnswers.count == pendingIndices.count else { throw ModelListenerXPC.invalidMessage }
        var merged = completed
        for (index, answer) in zip(pendingIndices, pendingAnswers) { merged[index] = answer }
        let ordered = lines.indices.compactMap { merged[$0] }
        let partial = ordered.contains { $0.error != nil }
        return try SmithRenderer.renderList(SmithPage(results: ordered, hasBatchPartialFailure: partial))
    }

    /// `verified()` for speech, where a missing `cobble-ml` still leaves the Apple voice.
    static func speechBridge() async throws -> MLBridge {
        do {
            return try await verified()
        } catch let error as SmithError where error.code == "capability_not_built" {
            throw SmithError(
                code: error.code, message: error.message, exitCode: error.exitCode,
                remediation: "Use --model apple for a built-in macOS voice, or build cobble-ml with: "
                    + MLRuntimePaths.buildCommand
            )
        }
    }
}
