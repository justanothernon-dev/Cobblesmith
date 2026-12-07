import Foundation
import SmithCore
import CobbleVoiceMemos
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Voice Memos Acceptance")
struct VoiceMemosAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("list filters by folder, since, deleted, and limit while preserving local false booleans")
    func listFiltersAndPreservesLocalFlag() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-list")
        defer { try? FileManager.default.removeItem(at: fixturesDir) }

        let audioURL = fixturesDir.appendingPathComponent("local.m4a")
        try Data("fake-m4a-bytes".utf8).write(to: audioURL)

        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_750_000_000)
        let store = FixtureVoiceMemosStore(records: [
            VoiceMemoRecord(
                id: "1", title: "Alpha Kickoff", date: newer, duration: 42.5,
                folder: "Work", isDeleted: false, localAudioURL: audioURL, localAudioSize: 14
            ),
            VoiceMemoRecord(
                id: "2", title: "Cloud Draft", date: newer, duration: 15.0,
                folder: "Work", isDeleted: false, localAudioURL: nil, localAudioSize: 0
            ),
            VoiceMemoRecord(
                id: "3", title: "Old Note", date: older, duration: 9.0,
                folder: "Work", isDeleted: false, localAudioURL: audioURL, localAudioSize: 14
            ),
            VoiceMemoRecord(
                id: "4", title: "Trashed Note", date: newer, duration: 5.0,
                folder: "Work", isDeleted: true, localAudioURL: audioURL, localAudioSize: 14
            ),
            VoiceMemoRecord(
                id: "5", title: "Personal Idea", date: newer, duration: 12.0,
                folder: "Ideas", isDeleted: false, localAudioURL: audioURL, localAudioSize: 14
            )
        ])
        let service = VoiceMemosService(store: store)

        let filtered = try await service.list(
            filter: VoiceMemoListFilter(folder: "Work", since: Date(timeIntervalSince1970: 1_720_000_000), limit: 10)
        )
        #expect(filtered.map(\.id) == ["1", "2"])
        #expect(filtered[0].local == true)
        #expect(filtered[1].local == false)

        let encoded = try SmithRenderer.renderList(SmithPage(results: filtered)).stdout
        let raw = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let items = try #require(raw?["results"] as? [[String: Any]])
        #expect(items[1]["local"] as? Bool == false)
        #expect(items[1]["hasEmbeddedTranscript"] == nil)

        let deletedOnly = try await service.list(filter: VoiceMemoListFilter(includeDeleted: true, limit: 10))
        #expect(deletedOnly.map(\.id) == ["4"])

        let capped = try await service.list(filter: VoiceMemoListFilter(folder: "Work", limit: 1))
        #expect(capped.count == 1)
    }

    @Test("search matches titles case- and diacritic-insensitively")
    func searchMatchesCaseAndDiacriticInsensitively() async throws {
        let store = FixtureVoiceMemosStore(records: [
            VoiceMemoRecord(id: "10", title: "Café Résumé Review", duration: 20.0),
            VoiceMemoRecord(id: "11", title: "Quarterly Budget", duration: 30.0)
        ])
        let service = VoiceMemosService(store: store)

        let matches = try await service.search(query: "cafe resume")
        #expect(matches.map(\.id) == ["10"])
    }

    @Test("Search defaults to 25 matches and forwards explicit limits, --all, and view")
    func searchLimitAndView() async throws {
        let records = (1...30).map {
            VoiceMemoRecord(id: "\($0)", uniqueId: "recording-\($0)", title: "Field recording \($0)")
        }
        let service = VoiceMemosService(store: FixtureVoiceMemosStore(records: records))

        let summary = try await service.search(query: "Field")
        #expect(summary.count == 25)
        #expect(summary.allSatisfy { $0.uniqueId == nil })
        let full = try await service.search(query: "Field", limit: 2, view: .full)
        #expect(full.map(\.uniqueId) == ["recording-1", "recording-2"])
        let all = try await service.search(query: "Field", limit: 2, all: true)
        #expect(all.count == records.count)
        let list = try await service.list(filter: .init(all: true))
        #expect(list.count == records.count)
    }

    @Test("transcript returns Apple embedded transcript tagged apple_tsrp and fails icloud_only when absent")
    func transcriptTagsAppleTSRPAndDetectsICloudOnly() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-transcript")
        defer { try? FileManager.default.removeItem(at: fixturesDir) }

        let localURL = fixturesDir.appendingPathComponent("note.qta")
        try Data("qta-audio-payload".utf8).write(to: localURL)

        let store = FixtureVoiceMemosStore(
            records: [
                VoiceMemoRecord(
                    id: "20", title: "Design Sync", duration: 10.0,
                    localAudioURL: localURL, localAudioSize: 17, hasEmbeddedTranscript: true
                ),
                VoiceMemoRecord(
                    id: "21", title: "Remote Only", duration: 10.0,
                    localAudioURL: nil, localAudioSize: 0
                )
            ],
            transcripts: [
                "20": VoiceMemoTranscriptResult(
                    id: "20",
                    title: "Design Sync",
                    source: "apple_tsrp",
                    locale: "en_US",
                    text: "Ship the read-only memo store.",
                    segments: [TranscriptSegment(start: 0.0, end: 2.0, text: "Ship the read-only memo store.")]
                )
            ]
        )
        let service = VoiceMemosService(store: store)

        let result = try await service.transcript(for: "20")
        #expect(result.source == "apple_tsrp")
        #expect(result.text == "Ship the read-only memo store.")

        do {
            _ = try await service.transcript(for: "21")
            Issue.record("Expected icloud_only for undownloaded memo transcript")
        } catch let error as SmithError {
            #expect(error.code == "icloud_only")
        }
    }

    @Test("export copies intact audio without mutating source and fails icloud_only on missing or 0-byte audio")
    func exportCopiesIntactAudioAndRejectsICloudOnly() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-export-src")
        let outDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-export-out")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: outDir)
        }

        let originalBytes = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20])
        let localURL = fixturesDir.appendingPathComponent("recording.m4a")
        let zeroByteURL = fixturesDir.appendingPathComponent("evicted.m4a")
        try originalBytes.write(to: localURL)
        try Data().write(to: zeroByteURL)

        let store = FixtureVoiceMemosStore(records: [
            VoiceMemoRecord(
                id: "30", title: "Local Memo", localAudioURL: localURL, localAudioSize: originalBytes.count
            ),
            VoiceMemoRecord(
                id: "31", title: "Evicted Zero Byte", localAudioURL: zeroByteURL, localAudioSize: 0
            ),
            VoiceMemoRecord(
                id: "32", title: "Evicted Missing", localAudioURL: nil, localAudioSize: nil
            )
        ])
        let service = VoiceMemosService(store: store)

        let exportDest = outDir.appendingPathComponent("copied.m4a")
        let receipt = try await service.exportAudio(for: "30", to: exportDest)
        #expect(receipt.saved == exportDest.path)
        #expect(receipt.bytes == originalBytes.count)
        #expect(try Data(contentsOf: exportDest) == originalBytes)
        #expect(try Data(contentsOf: localURL) == originalBytes)

        for cloudID in ["31", "32"] {
            do {
                _ = try await service.exportAudio(for: cloudID, to: outDir.appendingPathComponent("\(cloudID).m4a"))
                Issue.record("Expected icloud_only error for memo \(cloudID)")
            } catch let error as SmithError {
                #expect(error.code == "icloud_only")
                #expect((error.remediation ?? error.hint ?? error.message).lowercased().contains("voice memos"))
            }
        }
    }

    @Test("cobble memos subcommands expose expected CLI interface and require Permission Host by default")
    func cliMemosSubcommandsRouteThroughPermissionHost() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let helpRun = try await AudioFixtureBuilder.runProcess(executable: binaryURL, arguments: ["memos", "--help"])
        #expect(helpRun.exitCode == 0)
        for sub in ["list", "search", "transcript", "export"] {
            #expect(helpRun.stdout.contains(sub))
        }
        #expect(!helpRun.stdout.contains("--json"))
        #expect(!helpRun.stdout.contains("--human"))

        let tempDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-cli")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var env = ProcessInfo.processInfo.environment
        env["COBBLE_APP_BUNDLE"] = tempDir.appendingPathComponent("MissingCobblesmith.app").path
        env["HOME"] = tempDir.path

        let invocations: [[String]] = [
            ["memos", "list"],
            ["memos", "search", "standup"],
            ["memos", "transcript", "1"],
            ["memos", "export", "1", "--out", tempDir.appendingPathComponent("out.m4a").path]
        ]
        for args in invocations {
            let run = try await AudioFixtureBuilder.runProcess(executable: binaryURL, arguments: args, environment: env)
            #expect(run.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
            let payload = try JSONSerialization.jsonObject(with: Data(run.stdout.utf8)) as? [String: Any]
            #expect((payload?["error"] as? [String: Any])?["code"] as? String == "permission_host_missing")
        }
    }
}
