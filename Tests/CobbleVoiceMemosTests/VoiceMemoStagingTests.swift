import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Voice Memo Staging and MLBridge Subprocess Handoff")
struct VoiceMemoStagingTests {
    @Test("S-03: VoiceMemoStagingService stages local memo with 0700 dir and 0600 file and rejects offloaded memo")
    func voiceMemoStagingServicePermissionsAndICloudRejection() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s03-stage-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let sourceDir = tempRoot.appendingPathComponent("source", isDirectory: true)
        let stageParent = tempRoot.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stageParent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let localAudio = sourceDir.appendingPathComponent("architecture-note.m4a")
        let audioBytes = Data("synthetic-m4a-payload".utf8)
        try audioBytes.write(to: localAudio)

        let store = StagingStubVoiceMemosStore(records: [
            VoiceMemoRecord(
                id: "42",
                uniqueId: "11111111-2222-3333-4444-555555555555",
                title: "Architecture Note",
                date: Date(timeIntervalSince1970: 1_750_000_000),
                duration: 12.5,
                localAudioURL: localAudio,
                localAudioSize: audioBytes.count
            ),
            VoiceMemoRecord(
                id: "99",
                uniqueId: "99999999-8888-7777-6666-555555555555",
                title: "Offloaded Memo",
                duration: 30.0,
                localAudioURL: nil,
                localAudioSize: 0
            )
        ])

        let service = VoiceMemoStagingService(store: store, temporaryRoot: stageParent)
        let staged = try await service.stage(matching: "42")
        #expect(staged.memo.id == "42")
        #expect(staged.memo.title == "Architecture Note")

        let stagedDirURL = URL(fileURLWithPath: staged.tempDir)
        let stagedFileURL = URL(fileURLWithPath: staged.stagedPath)
        #expect(stagedDirURL.lastPathComponent.hasPrefix("cobble-memo-stage-"))
        #expect(try Data(contentsOf: stagedFileURL) == audioBytes)

        let dirPerms = try FileManager.default.attributesOfItem(atPath: staged.tempDir)[.posixPermissions] as? Int
        let filePerms = try FileManager.default.attributesOfItem(atPath: staged.stagedPath)[.posixPermissions] as? Int
        #expect((dirPerms ?? 0) & 0o777 == 0o700)
        #expect((filePerms ?? 0) & 0o777 == 0o600)

        try FileManager.default.removeItem(at: stagedDirURL)
        #expect(!FileManager.default.fileExists(atPath: staged.tempDir))

        do {
            _ = try await service.stage(matching: "99")
            Issue.record("Expected voice_memo_icloud_only error for offloaded memo")
        } catch let error as SmithError {
            #expect(error.code == "voice_memo_icloud_only")
            #expect(error.retrySafe == false)
        }
    }

    @Test("S-03: cobble transcribe forwards --diarize through sibling cobble-ml and emits schema-valid JSON")
    func cliForwardsDiarizeToSiblingCobbleML() async throws {
        let builtCobble = try await TestCLI.buildIfMissing()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s03-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let binDir = tempRoot.appendingPathComponent("bin", isDirectory: true)
        let homeDir = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let isolatedCobble = binDir.appendingPathComponent("cobble")
        try FileManager.default.copyItem(at: builtCobble, to: isolatedCobble)
        let phoneBundle = builtCobble.deletingLastPathComponent()
            .appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
        if FileManager.default.fileExists(atPath: phoneBundle.path) {
            try FileManager.default.copyItem(
                at: phoneBundle,
                to: binDir.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            )
        }

        let argsLogURL = tempRoot.appendingPathComponent("cobble-ml-args.txt")
        let wavURL = tempRoot.appendingPathComponent("sample.wav")
        try Data("RIFF".utf8).write(to: wavURL)

        let stubScript = """
        #!/bin/bash
        set -euo pipefail
        if [[ "${1:-}" == "status" ]]; then
            printf '{"cachedModels":[],"commit":"%s","traits":["Diarizer"],"version":"%s"}\\n' \
                "\(SmithCore.buildCommit)" "\(SmithCore.version)"
            exit 0
        fi
        printf '%s\\n' "$@" > "\(argsLogURL.path)"
        cat <<'JSON'
        {"results":[
        {"characters":13,"duration":1.2,"file":"\(wavURL.path)","text":"Morning team."}
        ]}
        JSON
        """
        let stubURL = binDir.appendingPathComponent("cobble-ml")
        try stubScript.write(to: stubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubURL.path)

        let run = try await TestCLI.runIsolated(
            isolatedCobble,
            ["transcribe", "--engine", "fluid", "--diarize", wavURL.path],
            home: homeDir.path,
            environment: ["HOME": homeDir.path, "PATH": "/usr/bin:/bin"]
        )
        #expect(run.exitCode == 0, "Expected exit 0, got \(run.exitCode): \(run.stdout) \(run.stderr)")
        let recordedArgs = try String(contentsOf: argsLogURL, encoding: .utf8)
        #expect(recordedArgs.contains("--diarize"))

        let violations = try await JSONSchemaChecker.violations(response: run.stdout, command: ["transcribe"])
        #expect(violations.isEmpty, "Schema violations: \(violations)")
    }
}

private struct StagingStubVoiceMemosStore: VoiceMemosStore {
    let records: [VoiceMemoRecord]

    func listRecordings(filter: VoiceMemoListFilter) async throws -> [VoiceMemoRecord] {
        records.filter { $0.isDeleted == filter.includeDeleted }
    }

    func recording(matchingID id: String) async throws -> VoiceMemoRecord {
        if let match = records.first(where: { $0.id == id || $0.uniqueId == id }) {
            return match
        }
        throw SmithError(code: "not_found", message: "No Voice Memo \(id).", exitCode: .notFound)
    }

    func embeddedTranscript(for id: String) async throws -> VoiceMemoTranscriptResult? {
        _ = try await recording(matchingID: id)
        return nil
    }

    func localAudioURL(for id: String) async throws -> URL? {
        let record = try await recording(matchingID: id)
        guard record.isLocal else { return nil }
        return record.localAudioURL
    }
}
