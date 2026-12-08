import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Pass 3: Photos Batch Pipes, Per-Photo JSONL Edits, and Direct Photo Classification")
struct Pass3PhotosMLPipesAcceptanceTests {
    @Test("S-01/S-02: album add/remove and edit expose --stdin/--ids-from and enforce caller-side guardrails")
    func batchIDPipeFlagsAndGuardrails() async throws {
        let cobble = try await TestCLI.buildIfMissing()

        for subcommand in [["photos", "album", "add"], ["photos", "album", "remove"], ["photos", "edit"]] {
            let help = try await TestProcess.run(
                executable: cobble, arguments: subcommand + ["--help"], standardInput: .nullDevice
            )
            #expect(help.exitCode == 0)
            #expect(help.stdout.contains("--stdin"))
            #expect(help.stdout.contains("--ids-from"))
        }

        let mutualExclusion = try await TestProcess.run(
            executable: cobble,
            arguments: [
                "photos", "album", "add", "Review", "72000000-0000-0000-0000-000000000001", "--stdin", "--dry-run"
            ],
            standardInput: .nullDevice
        )
        #expect(mutualExclusion.exitCode == SmithExitCode.usageError.rawValue)

        let dir = try PhotosCLITestHelper.makeTempDir(prefix: "pass3-ids-from")
        defer { try? FileManager.default.removeItem(at: dir) }

        let errorEnvelopeFile = dir.appendingPathComponent("error.json")
        try Data(#"{"error":{"code":"upstream_failed","message":"boom"}}"#.utf8).write(to: errorEnvelopeFile)
        let errorEnvelopeRun = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "album", "add", "Review", "--ids-from", errorEnvelopeFile.path, "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(errorEnvelopeRun.exitCode == SmithExitCode.usageError.rawValue)

        let emptyFile = dir.appendingPathComponent("empty.txt")
        try Data("\n  \n".utf8).write(to: emptyFile)
        let emptyRun = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "album", "add", "Review", "--ids-from", emptyFile.path, "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(emptyRun.exitCode == SmithExitCode.usageError.rawValue)

        let overCapFile = dir.appendingPathComponent("over-cap.txt")
        let overCapLines = (1...501).map { String(format: "72000000-0000-0000-0000-%012d", $0) }.joined(separator: "\n")
        try Data(overCapLines.utf8).write(to: overCapFile)
        let overCapRun = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "album", "add", "Review", "--ids-from", overCapFile.path, "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(overCapRun.exitCode == SmithExitCode.usageError.rawValue)
    }

    @Test("S-03/S-04: cobble photos edit --jsonl validates schema, conflicts, and duplicate canonical IDs")
    func editJSONLValidation() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let help = try await TestProcess.run(
            executable: cobble, arguments: ["photos", "edit", "--help"], standardInput: .nullDevice
        )
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("--jsonl"))

        let dir = try PhotosCLITestHelper.makeTempDir(prefix: "pass3-edit-jsonl")
        defer { try? FileManager.default.removeItem(at: dir) }

        let validFile = dir.appendingPathComponent("valid.jsonl")
        try Data(#"{"id":"72000000-0000-0000-0000-000000000001","favorite":true}"#.utf8).write(to: validFile)
        let flagConflict = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "edit", "--jsonl", validFile.path, "--caption", "nope", "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(flagConflict.exitCode == SmithExitCode.usageError.rawValue)

        let unknownKeyFile = dir.appendingPathComponent("unknown.jsonl")
        try Data(#"{"id":"72000000-0000-0000-0000-000000000001","bogusKey":1}"#.utf8).write(to: unknownKeyFile)
        let unknownKeyRun = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "edit", "--jsonl", unknownKeyFile.path, "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(unknownKeyRun.exitCode == SmithExitCode.usageError.rawValue)
        #expect(unknownKeyRun.stdout.contains("line 1") || unknownKeyRun.stderr.contains("line 1"))

        let conflictingKeysFile = dir.appendingPathComponent("conflict.jsonl")
        let conflictJSON = #"{"id":"72000000-0000-0000-0000-000000000001","caption":"hi","clearCaption":true}"#
        try Data(conflictJSON.utf8).write(to: conflictingKeysFile)
        let conflictRun = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "edit", "--jsonl", conflictingKeysFile.path, "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(conflictRun.exitCode == SmithExitCode.usageError.rawValue)

        let duplicateIDsFile = dir.appendingPathComponent("dupes.jsonl")
        let dupes = """
        {"id":"72000000-0000-0000-0000-000000000001","favorite":true}
        {"id":"72000000-0000-0000-0000-000000000001/L0/001","rating":5}
        """
        try Data(dupes.utf8).write(to: duplicateIDsFile)
        let dupesRun = try await TestProcess.run(
            executable: cobble,
            arguments: ["photos", "edit", "--jsonl", duplicateIDsFile.path, "--dry-run"],
            standardInput: .nullDevice
        )
        #expect(dupesRun.exitCode == SmithExitCode.usageError.rawValue)
    }

    @Test("S-05: cobble classify --photo-id enforces max-size cap, mutual exclusion, and photos:r Scope Token")
    func classifyPhotoIDFlagsAndScopeGate() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let help = try await TestProcess.run(
            executable: cobble, arguments: ["classify", "--help"], standardInput: .nullDevice
        )
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("--photo-id"))
        #expect(help.stdout.contains("--max-size"))

        let mutualExclusion = try await TestProcess.run(
            executable: cobble,
            arguments: [
                "classify", "--schema", "noul", "--question", "Receipt?",
                "--photo-id", "72000000-0000-0000-0000-000000000001", "--text", "hello"
            ],
            standardInput: .nullDevice
        )
        #expect(mutualExclusion.exitCode == SmithExitCode.usageError.rawValue)

        let overMaxSize = try await TestProcess.run(
            executable: cobble,
            arguments: [
                "classify", "--schema", "noul", "--question", "Receipt?",
                "--photo-id", "72000000-0000-0000-0000-000000000001", "--max-size", "2048"
            ],
            standardInput: .nullDevice
        )
        #expect(overMaxSize.exitCode == SmithExitCode.usageError.rawValue)

        let scopeHome = try PhotosCLITestHelper.makeTempDir(prefix: "pass3-scope-home")
        defer { try? FileManager.default.removeItem(at: scopeHome) }
        let token = ScopeToken.generate()
        let scopesURL = ScopeStore.defaultURL(environment: ["HOME": scopeHome.path])
        try ScopeStore(url: scopesURL).mutate { document in
            document.scopes["contacts-only"] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(token), createdAt: "2026-01-01T00:00:00Z",
                domains: ["contacts": ScopeDomainRule(level: "r")]
            )
        }
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = scopeHome.path
        env["COBBLE_SCOPE_TOKEN"] = token
        let scopeDenied = try await TestProcess.run(
            executable: cobble,
            arguments: [
                "classify", "--schema", "noul", "--question", "Receipt?",
                "--photo-id", "72000000-0000-0000-0000-000000000001", "--direct"
            ],
            environment: env,
            standardInput: .nullDevice
        )
        #expect(scopeDenied.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(scopeDenied.stdout.contains("scope_denied"))
    }

    @Test("S-06: schemas validate and skills/photos/SKILL.md documents Pass 3 pipes")
    func schemasAndShippedSkills() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        for schemaArgs in [["schema", "photos", "edit"], ["schema", "photos", "album", "add"], ["schema", "classify"]] {
            let run = try await TestProcess.run(
                executable: cobble, arguments: schemaArgs, standardInput: .nullDevice
            )
            #expect(run.exitCode == 0)
        }

        let photosSkill = try String(
            contentsOf: PhotosCLITestHelper.repoRoot.appendingPathComponent("skills/photos/SKILL.md"),
            encoding: .utf8
        )
        #expect(photosSkill.contains("--stdin"))
        #expect(photosSkill.contains("--ids-from"))
        #expect(photosSkill.contains("--jsonl"))
        #expect(photosSkill.contains("--photo-id"))
    }
}
