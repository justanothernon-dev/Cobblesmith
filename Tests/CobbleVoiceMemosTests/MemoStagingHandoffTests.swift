import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Synchronization
import Testing

@Suite("cobble transcribe --memo hands a staged Voice Memo to cobble-ml")
struct MemoStagingHandoffTests {
    @Test("The host stages the memo, cobble-ml receives the staged copy, and the staging directory is removed")
    func stagedMemoReachesCobbleMLAndIsCleanedUp() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.remove() }
        try await fixture.withHost {
            let run = try await fixture.transcribe(memo: "42", extra: ["--diarize"])
            #expect(run.exitCode == 0, "Expected exit 0, got \(run.exitCode): \(run.stdout) \(run.stderr)")
            #expect(run.stdout.contains(#""memoId":"42""#))
            #expect(fixture.hostRequests == [["memos", "stage", "--", "42"]])
            #expect(try await JSONSchemaChecker.violations(response: run.stdout, command: ["transcribe"]).isEmpty)

            let forwarded = try fixture.forwardedArguments()
            #expect(forwarded.first == "transcribe")
            #expect(forwarded.contains("--diarize"))
            #expect(forwarded.containsPair("--memo-id", "42"))
            #expect(forwarded.containsPair("--memo-title", "Architecture Note"))
            let stagedPath = try #require(forwarded.last)
            #expect(stagedPath.hasPrefix(fixture.stageRoot.path))
            #expect(stagedPath.contains(VoiceMemoStagingService.directoryPrefix))
            #expect(try fixture.stagedDirectories().isEmpty)
        }
    }

    @Test("A cobble-ml failure is forwarded unchanged and still removes the staging directory")
    func failedTranscriptionStillCleansUp() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.remove() }
        try Data().write(to: fixture.failFlag)
        try await fixture.withHost {
            let run = try await fixture.transcribe(memo: "42")
            #expect(run.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
            #expect(run.stdout.contains("transcription_failed"))
            #expect(try fixture.forwardedArguments().contains("--memo-id"))
            #expect(try fixture.stagedDirectories().isEmpty)
        }
    }

    @Test("An offloaded memo fails with voice_memo_icloud_only before cobble-ml transcribes anything")
    func offloadedMemoNeverReachesCobbleML() async throws {
        let fixture = try await HandoffFixture()
        defer { fixture.remove() }
        try await fixture.withHost {
            let run = try await fixture.transcribe(memo: "99")
            #expect(run.exitCode == SmithExitCode.notFound.rawValue)
            #expect(run.stdout.contains("voice_memo_icloud_only"))
            #expect(!FileManager.default.fileExists(atPath: fixture.argumentsLog.path))
            #expect(try fixture.stagedDirectories().isEmpty)
        }
    }
}

private extension [String] {
    func containsPair(_ flag: String, _ value: String) -> Bool {
        guard let index = firstIndex(of: flag), index + 1 < count else { return false }
        return self[index + 1] == value
    }
}

/// An isolated `cobble` beside a stub `cobble-ml`, talking to an in-process stand-in for the Permission Host
/// that stages invented Voice Memos.
private final class HandoffFixture: Sendable {
    let root: URL
    let home: URL
    let stageRoot: URL
    let argumentsLog: URL
    let failFlag: URL
    private let cobble: URL
    private let stager: VoiceMemoStagingService
    private let requests = Mutex<[[String]]>([])

    var hostRequests: [[String]] { requests.withLock { $0 } }

    init() async throws {
        // Short path: the Permission Host socket lives under the home directory.
        root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-mh-\(UUID().uuidString.prefix(6))", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        stageRoot = root.appendingPathComponent("stage", isDirectory: true)
        argumentsLog = root.appendingPathComponent("cobble-ml-args.txt")
        failFlag = root.appendingPathComponent("fail")
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        cobble = bin.appendingPathComponent("cobble")
        for directory in [home, stageRoot, bin] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let built = try await TestCLI.buildIfMissing()
        try FileManager.default.copyItem(at: built, to: cobble)
        let phoneBundle = "PhoneNumberKit_PhoneNumberKit.bundle"
        try FileManager.default.copyItem(
            at: built.deletingLastPathComponent().appendingPathComponent(phoneBundle),
            to: bin.appendingPathComponent(phoneBundle)
        )
        let audio = root.appendingPathComponent("architecture-note.m4a")
        try Data("synthetic-m4a-payload".utf8).write(to: audio)
        stager = VoiceMemoStagingService(
            store: FixtureVoiceMemosStore(records: [
                VoiceMemoRecord(id: "42", title: "Architecture Note", localAudioURL: audio, localAudioSize: 21),
                VoiceMemoRecord(id: "99", title: "Offloaded Memo")
            ]),
            temporaryRoot: stageRoot
        )
        try writeStub(to: bin.appendingPathComponent("cobble-ml"))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Runs `body` while a stand-in Permission Host answers `memos stage` on this fixture's socket.
    func withHost(_ body: () async throws -> Void) async throws {
        let server = PermissionHostServer(
            paths: .default(environment: ["HOME": home.path])
        ) { [self] request, _ in
            requests.withLock { $0.append(request.arguments) }
            do {
                let staged = try await stager.stage(matching: request.arguments.last ?? "")
                return try SmithRenderer.renderList(SmithPage(results: [staged]))
            } catch {
                return SmithRenderer.renderError(error)
            }
        }
        try server.start()
        do {
            try await body()
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    func transcribe(memo: String, extra: [String] = []) async throws -> TestProcessOutput {
        try await TestCLI.runIsolated(
            cobble, ["transcribe", "--memo", memo] + extra, home: home.path,
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        )
    }

    func forwardedArguments() throws -> [String] {
        try String(contentsOf: argumentsLog, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func stagedDirectories() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: stageRoot.path)
    }

    private func writeStub(to url: URL) throws {
        let script = """
        #!/bin/bash
        set -euo pipefail
        if [[ "${1:-}" == "status" ]]; then
            printf '{"cachedModels":[],"commit":"%s","traits":["Diarizer"],"version":"%s"}\\n' \\
                "\(SmithCore.buildCommit)" "\(SmithCore.version)"
            exit 0
        fi
        printf '%s\\n' "$@" > "\(argumentsLog.path)"
        staged="${@: -1}"
        if [[ ! -f $staged || -e "\(failFlag.path)" ]]; then
            echo '{"error":{"code":"transcription_failed","message":"Stub failure.","retrySafe":false}}'
            exit 5
        fi
        printf '{"results":[\\n{"characters":2,"file":"%s","memoId":"42","text":"hi"}\\n]}\\n' "$staged"
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
