import CobblePhone
import Darwin
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("VoicemailExportAndTranscribeAcceptanceTests")
struct VoicemailExportTranscribeTests {
    private static let amrID = "A1111111-2222-4333-8444-555555555501"
    private static let m4aID = "A1111111-2222-4333-8444-555555555502"
    private static let movAudioID = "A1111111-2222-4333-8444-555555555503"
    private static let videoID = "A1111111-2222-4333-8444-555555555504"
    private static let oggID = "A1111111-2222-4333-8444-555555555505"
    private static let missingAudioID = "A1111111-2222-4333-8444-555555555506"
    private static let zeroAudioID = "A1111111-2222-4333-8444-555555555507"
    private static let sparseLargeID = "A1111111-2222-4333-8444-555555555508"
    private static let symlinkFileID = "A1111111-2222-4333-8444-555555555509"
    private static let badFileTypeID = "A1111111-2222-4333-8444-555555555510"

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test("S-12: MediaAudioDecoder includes amr and decodes synthetic .amr and .m4a audio into 16 kHz mono PCM")
    func mediaAudioDecoderSupportsAndDecodesAMRAndM4A() async throws {
        #expect(MediaAudioDecoder.supportedExtensions.contains("amr"))

        let workDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-amr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let amrURL = workDir.appendingPathComponent("carrier.amr")
        try Self.syntheticAMRBytes().write(to: amrURL)
        let amrDuration = try await MediaAudioDecoder.withStagedPCM(from: amrURL, temporaryRoot: workDir) { staged in
            #expect(staged.sampleRate == 16_000)
            #expect(staged.channels == 1)
            let bytes = try Data(contentsOf: staged.url)
            #expect(bytes.count > 128)
            return staged.duration
        }
        #expect(amrDuration > 0.2)

        let m4aURL = workDir.appendingPathComponent("facetime.m4a")
        try await AudioFixtureBuilder.writeSyntheticM4A(to: m4aURL, durationSeconds: 0.4)
        let m4aDuration = try await MediaAudioDecoder.withStagedPCM(from: m4aURL, temporaryRoot: workDir) { staged in
            #expect(staged.sampleRate == 16_000)
            return staged.duration
        }
        #expect(m4aDuration > 0.2)
    }

    @Test("S-13: cobble voicemail export writes new file, existing directory, and missing safe parent with 0600 mode")
    func voicemailExportHappyPathsAndSchemaConformance() async throws {
        let builder = try VoicemailFixtureBuilder(prefix: "cbl-vx")
        defer { builder.cleanup() }
        let baseDate = Date(timeIntervalSince1970: 1_796_572_800)
        let amrPayload = Self.syntheticAMRBytes()
        let m4aURL = builder.homeURL.appendingPathComponent("seed.m4a")
        try await AudioFixtureBuilder.writeSyntheticM4A(to: m4aURL, durationSeconds: 0.35)
        let m4aPayload = try Data(contentsOf: m4aURL)

        try builder.insertVoicemail(.init(
            uuidString: Self.amrID, dateCreated: baseDate, fileType: "amr", audioBytes: amrPayload
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.m4aID, dateCreated: baseDate.addingTimeInterval(10),
            provider: "com.apple.FaceTime", messageType: 1, fileType: "m4a", audioBytes: m4aPayload
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.movAudioID, dateCreated: baseDate.addingTimeInterval(20),
            provider: "com.apple.FaceTime", messageType: 1, fileType: "MOV", audioBytes: m4aPayload
        ))

        let host = try await builder.startHost()
        defer { host.stop() }

        let outRoot = builder.homeURL.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let explicitFile = outRoot.appendingPathComponent("saved-carrier.amr")
        let fileRun = try await host.run(["voicemail", "export", Self.amrID.lowercased(), "--out", explicitFile.path])
        #expect(fileRun.exitCode == 0, Comment(rawValue: "export file failed: \(fileRun.stdout) \(fileRun.stderr)"))
        #expect(try Data(contentsOf: explicitFile) == amrPayload)
        let mode = try FileManager.default.attributesOfItem(atPath: explicitFile.path)[.posixPermissions] as? Int
        #expect((mode ?? 0) & 0o777 == 0o600)
        let violations = try await JSONSchemaChecker.violations(
            response: fileRun.stdout, command: ["voicemail", "export"]
        )
        #expect(violations.isEmpty, Comment(rawValue: "Schema violations: \(violations)"))

        let dirRun = try await host.run(["voicemail", "export", Self.movAudioID, "--out", outRoot.path])
        #expect(dirRun.exitCode == 0, Comment(rawValue: "export dir failed: \(dirRun.stdout)"))
        let dirTarget = outRoot.appendingPathComponent("\(Self.movAudioID).mov")
        #expect(try Data(contentsOf: dirTarget) == m4aPayload)

        let nestedFile = outRoot.appendingPathComponent("missing-parent/sub/clip.m4a")
        let nestedRun = try await host.run(["voicemail", "export", Self.m4aID, "--out", nestedFile.path])
        #expect(nestedRun.exitCode == 0, Comment(rawValue: "export nested failed: \(nestedRun.stdout)"))
        #expect(try Data(contentsOf: nestedFile) == m4aPayload)
    }

    @Test("S-13: cobble voicemail export enforces protected roots, overwrite, 100 MiB cap, symlinks, and media guards")
    func voicemailExportSecurityAndMediaGuards() async throws {
        let builder = try VoicemailFixtureBuilder(prefix: "cbl-vg")
        defer { builder.cleanup() }
        try seedGuardFixtures(in: builder)

        let host = try await builder.startHost()
        defer { host.stop() }

        let safeOut = builder.homeURL.appendingPathComponent("SafeOut", isDirectory: true)
        try FileManager.default.createDirectory(at: safeOut, withIntermediateDirectories: true)
        let existingTarget = safeOut.appendingPathComponent("existing.amr")
        try Data("keep-me".utf8).write(to: existingTarget)

        let overwriteRun = try await host.run(["voicemail", "export", Self.amrID, "--out", existingTarget.path])
        Self.expectError(overwriteRun, exitCode: 2, code: "overwrite_refused")
        #expect(try String(contentsOf: existingTarget, encoding: .utf8) == "keep-me")

        try await verifyProtectedDestinationRefusals(host: host, homeURL: builder.homeURL, safeOut: safeOut)

        for (vmID, code) in [
            (Self.sparseLargeID, (Int32(4), "voicemail_asset_too_large")),
            (Self.videoID, (2, "unsupported_media")),
            (Self.oggID, (2, "unsupported_media")),
            (Self.symlinkFileID, (5, "unsafe_voicemail_asset")),
            (Self.badFileTypeID, (5, "unsafe_voicemail_asset")),
            (Self.missingAudioID, (3, "icloud_only")),
            (Self.zeroAudioID, (3, "icloud_only"))
        ] {
            let outPath = vmID == Self.sparseLargeID ? safeOut.appendingPathComponent("large.amr").path : safeOut.path
            Self.expectError(
                try await host.run(["voicemail", "export", vmID, "--out", outPath]),
                exitCode: code.0, code: code.1
            )
        }
    }

    @Test("S-02 & S-12: cobble transcribe --voicemail runs on .amr and .m4a under voicemail:r and cleans staging")
    func transcribeVoicemailScopeIsolationAMRAndM4AAndCleanup() async throws {
        let builder = try VoicemailFixtureBuilder(prefix: "cbl-vt")
        defer { builder.cleanup() }
        let baseDate = Date(timeIntervalSince1970: 1_796_572_800)
        let amrPayload = Self.syntheticAMRBytes()
        let m4aURL = builder.homeURL.appendingPathComponent("seed-tx.m4a")
        try await AudioFixtureBuilder.writeSyntheticM4A(to: m4aURL, durationSeconds: 0.35)
        let m4aPayload = try Data(contentsOf: m4aURL)

        try builder.insertVoicemail(.init(
            uuidString: Self.amrID, dateCreated: baseDate, fileType: "amr", audioBytes: amrPayload
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.m4aID, dateCreated: baseDate.addingTimeInterval(10),
            provider: "com.apple.FaceTime", messageType: 1, fileType: "m4a", audioBytes: m4aPayload
        ))

        let vmToken = "cbl_voicemail_only_slice4_token"
        let memosToken = "cbl_memos_only_slice4_token"
        try builder.writeScopes([
            "vm-only": (token: vmToken, domains: ["voicemail": ScopeDomainRule(level: "r")]),
            "memos-only": (token: memosToken, domains: ["memos": ScopeDomainRule(level: "r")])
        ])

        let harness = try await makeIsolatedTranscribeHarness(homeURL: builder.homeURL)
        defer { harness.host.stop() }

        try await verifyTranscribeRunsAndCleansStaging(
            harness: harness, vmToken: vmToken, amrPayload: amrPayload, m4aPayload: m4aPayload
        )

        Self.expectError(
            try await harness.host.run(["memos", "list"], scopeToken: vmToken),
            exitCode: 4, code: "scope_denied"
        )
        Self.expectError(
            try await harness.host.run(["calls", "list"], scopeToken: vmToken),
            exitCode: 4, code: "scope_denied"
        )
        Self.expectError(
            try await harness.host.run(["transcribe", "--voicemail", Self.amrID], scopeToken: memosToken),
            exitCode: 4, code: "scope_denied"
        )
        Self.expectError(
            try await harness.host.run(["transcribe", "--voicemail", Self.amrID, "--direct"], scopeToken: vmToken),
            exitCode: 4, code: "direct_not_allowed"
        )
        let conflict = try await harness.host.run(["transcribe", "--voicemail", Self.amrID, "--memo", "42"])
        #expect(conflict.exitCode == 2)
    }

    @Test("S-13 & S-16: ADR 0004 and skills/phone/SKILL.md document voicemail export and transcribe --voicemail")
    func adrAndSkillDocumentExportAndTranscribeVoicemail() throws {
        let adr = try String(
            contentsOf: repoRoot.appendingPathComponent("docs/adr/0004-on-demand-permission-host-and-cli-contract.md"),
            encoding: .utf8
        )
        #expect(adr.contains("transcribe --voicemail"))

        let skill = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/phone/SKILL.md"),
            encoding: .utf8
        )
        #expect(skill.contains("voicemail export"))
        #expect(skill.contains("transcribe --voicemail"))
        #expect(!skill.lowercased().contains("deleting or exporting voicemails"))
    }
}

private extension VoicemailExportTranscribeTests {
    struct TranscribeHarness {
        let isolatedCobble: URL
        let stageRoot: URL
        let failMarkerURL: URL
        let env: [String: String]
        let host: TestPermissionHost
    }

    static func syntheticAMRBytes() -> Data {
        var amr = Data("#!AMR\n".utf8)
        for _ in 0..<25 {
            amr.append(0x3C)
            amr.append(contentsOf: [UInt8](repeating: 0, count: 31))
        }
        return amr
    }

    static func expectError(_ run: TestProcessOutput, exitCode: Int32, code: String) {
        #expect(
            run.exitCode == exitCode,
            Comment(rawValue: "Expected exit \(exitCode), got \(run.exitCode): \(run.stdout)")
        )
        #expect(run.stdout.contains("\"code\":\"\(code)\""), Comment(rawValue: "Expected \(code) in \(run.stdout)"))
    }

    func seedGuardFixtures(in builder: VoicemailFixtureBuilder) throws {
        let now = Date(timeIntervalSince1970: 1_796_572_800)
        let amr = Self.syntheticAMRBytes()
        try builder.insertVoicemail(.init(uuidString: Self.amrID, dateCreated: now, fileType: "amr", audioBytes: amr))
        try builder.insertVoicemail(.init(
            uuidString: Self.videoID, dateCreated: now,
            provider: "com.apple.FaceTime", messageType: 2, fileType: "MOV", audioBytes: Data("video".utf8)
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.oggID, dateCreated: now, fileType: "ogg", audioBytes: Data("ogg".utf8)
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.missingAudioID, dateCreated: now, fileType: "amr", audioBytes: nil
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.zeroAudioID, dateCreated: now, fileType: "amr", audioBytes: Data()
        ))
        try builder.insertVoicemail(.init(
            uuidString: Self.sparseLargeID, dateCreated: now, fileType: "amr", audioBytes: Data([0x23])
        ))
        let sparseURL = builder.assetsURL
            .appendingPathComponent(String(Self.sparseLargeID.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(Self.sparseLargeID).amr")
        let descriptor = Darwin.open(sparseURL.path, O_RDWR)
        #expect(descriptor >= 0)
        if descriptor >= 0 {
            _ = ftruncate(descriptor, 105 * 1_048_576)
            Darwin.close(descriptor)
        }

        try builder.insertVoicemail(.init(
            uuidString: Self.symlinkFileID, dateCreated: now, fileType: "amr", audioBytes: amr
        ))
        let outsideAudio = builder.homeURL.appendingPathComponent("outside.amr")
        try amr.write(to: outsideAudio)
        let assetLinkURL = builder.assetsURL
            .appendingPathComponent(String(Self.symlinkFileID.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(Self.symlinkFileID).amr")
        try FileManager.default.removeItem(at: assetLinkURL)
        try FileManager.default.createSymbolicLink(at: assetLinkURL, withDestinationURL: outsideAudio)

        try builder.insertVoicemail(.init(
            uuidString: Self.badFileTypeID, dateCreated: now, fileType: "../amr", audioBytes: nil
        ))
    }

    func verifyProtectedDestinationRefusals(host: TestPermissionHost, homeURL: URL, safeOut: URL) async throws {
        let symlinkEscape = homeURL.appendingPathComponent("symlink-out")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: safeOut)

        let blockedPaths = [
            homeURL.appendingPathComponent("Library/Application Support/CallHistoryDB/evil.amr"),
            homeURL.appendingPathComponent("Library/Application Support/CallHistoryTransactions/newdir/evil.amr"),
            homeURL.appendingPathComponent("Library/Group Containers/evil.amr"),
            symlinkEscape.appendingPathComponent("evil.amr")
        ]
        for target in blockedPaths {
            let run = try await host.run(["voicemail", "export", Self.amrID, "--out", target.path])
            Self.expectError(run, exitCode: 4, code: "protected_output_path")
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }

    func makeIsolatedTranscribeHarness(homeURL: URL) async throws -> TranscribeHarness {
        let builtCobble = try await TestCLI.buildIfMissing()
        let binDir = homeURL.appendingPathComponent("bin", isDirectory: true)
        let stageRoot = homeURL.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stageRoot, withIntermediateDirectories: true)

        let isolatedCobble = binDir.appendingPathComponent("cobble")
        try FileManager.default.copyItem(at: builtCobble, to: isolatedCobble)
        let phoneBundle = builtCobble.deletingLastPathComponent()
            .appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
        if FileManager.default.fileExists(atPath: phoneBundle.path) {
            try FileManager.default.copyItem(
                at: phoneBundle, to: binDir.appendingPathComponent("PhoneNumberKit_PhoneNumberKit.bundle")
            )
        }
        let failMarkerURL = homeURL.appendingPathComponent("fail-ml-once")
        try writeCobbleMLStub(at: binDir.appendingPathComponent("cobble-ml"), failMarkerURL: failMarkerURL)

        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "COBBLE_IN_PERMISSION_HOST")
        env.removeValue(forKey: "COBBLE_APP_BUNDLE")
        env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        env.removeValue(forKey: "COBBLE_ML_LISTENER_URL")
        env["COBBLE_BUILD_COMMIT"] = "voicemail-slice4-v1"
        env["TMPDIR"] = stageRoot.path
        let host = try await TestPermissionHost.start(executable: isolatedCobble, home: homeURL, environment: env)
        return TranscribeHarness(
            isolatedCobble: isolatedCobble, stageRoot: stageRoot,
            failMarkerURL: failMarkerURL, env: env, host: host
        )
    }

    func writeCobbleMLStub(at stubURL: URL, failMarkerURL: URL) throws {
        let script = """
        #!/bin/bash
        set -euo pipefail
        if [[ "${1:-}" == "status" ]]; then
            printf '{"cachedModels":[],"commit":"%s","traits":["Diarizer"],"version":"%s"}\\n' \
                "${COBBLE_BUILD_COMMIT:-dev}" "\(SmithCore.version)"
            exit 0
        fi
        if [[ -f "\(failMarkerURL.path)" ]]; then
            printf '{"error":{"code":"ml_runtime_failed","message":"Simulated failure.","retrySafe":true}}\\n'
            exit 5
        fi
        vm_id=""
        last_arg=""
        while [[ $# -gt 0 ]]; do
            if [[ "$1" == "--voicemail-id" ]]; then
                vm_id="$2"
                shift 2
            else
                last_arg="$1"
                shift
            fi
        done
        [[ -s "$last_arg" ]] || exit 9
        bytes=$(wc -c < "$last_arg" | tr -d ' ')
        cat <<JSON
        {"results":[
        {"characters":18,"duration":0.5,"file":"$last_arg","text":"Bytes:$bytes","voicemailId":"$vm_id"}
        ]}
        JSON
        """
        try script.write(to: stubURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubURL.path)
    }

    func verifyTranscribeRunsAndCleansStaging(
        harness: TranscribeHarness,
        vmToken: String,
        amrPayload: Data,
        m4aPayload: Data
    ) async throws {
        for (vmID, expectedBytes) in [(Self.amrID.lowercased(), amrPayload.count), (Self.m4aID, m4aPayload.count)] {
            let run = try await harness.host.run(["transcribe", "--voicemail", vmID], scopeToken: vmToken)
            #expect(run.exitCode == 0, Comment(rawValue: "transcribe failed: \(run.stdout) \(run.stderr)"))
            #expect(run.stdout.contains("\"voicemailId\":\"\(vmID.uppercased())\""))
            #expect(run.stdout.contains("\"text\":\"Bytes:\(expectedBytes)\""))
            let violations = try await JSONSchemaChecker.violations(response: run.stdout, command: ["transcribe"])
            #expect(violations.isEmpty, Comment(rawValue: "Schema violations: \(violations)"))
            #expect(try stagedDirectories(in: harness.stageRoot).isEmpty)
        }

        try Data("1".utf8).write(to: harness.failMarkerURL)
        defer { try? FileManager.default.removeItem(at: harness.failMarkerURL) }
        let failedRun = try await harness.host.run(["transcribe", "--voicemail", Self.amrID], scopeToken: vmToken)
        #expect(failedRun.exitCode != 0)
        #expect(try stagedDirectories(in: harness.stageRoot).isEmpty)
    }

    func stagedDirectories(in root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(VoicemailStagingService.directoryPrefix) }
    }
}
