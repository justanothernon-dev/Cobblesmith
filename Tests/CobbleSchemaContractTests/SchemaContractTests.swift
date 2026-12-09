import CobbleCalendar
import CobbleContacts
@testable import CobbleMail
import CobbleMessages
import CobblePhotos
import CobbleReminders
import CobbleSchemas
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

/// Representative responses must validate against the schema `cobble schema` emits for their command and view.
@Suite("cobble schema matches representative responses")
struct SchemaContractTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let schema: [String]
        let view: OutputView?
        let response: @Sendable () throws -> String

        init(schema: [String], view: OutputView? = nil, response: @escaping @Sendable () throws -> String) {
            self.schema = schema
            self.view = view
            self.response = response
        }

        var testDescription: String {
            let base = schema.joined(separator: " ")
            return view.map { "\(base) (\($0.rawValue))" } ?? base
        }
    }

    @Test("Summary schema rejects full-only Contact Card fields")
    func contactsFindSummarySchemaRejectsFullOnlyFields() async throws {
        let response = """
        {"total":1,"results":[{"id":"card-1","displayName":"Sample Card","givenName":"Sample"}]}
        """
        let violations = try await JSONSchemaChecker.violations(response: response, command: ["contacts", "find"])
        #expect(violations == ["$.results[0]: undeclared property givenName"])
        #expect(try await JSONSchemaChecker.violations(
            response: response, command: ["contacts", "find"], view: .full
        ).isEmpty)
    }

    @Test("Fixture response validates against its emitted schema", arguments: cases)
    func responseMatchesSchema(_ testCase: Case) async throws {
        let violations = try await JSONSchemaChecker.violations(
            response: testCase.response(),
            command: testCase.schema,
            view: testCase.view
        )
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
    }

    @Test("Notes write schema rejects the retired preview engine")
    func notesWriteSchemaRejectsPreviewEngine() throws {
        let schema = try JSONSchemaChecker.schemaObject(for: ["notes", "create"], view: nil)
        let response = try NotesSchemaFixtures.writeReceiptJSON(action: "create", engine: "dryRun")
        let document = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        let violations = JSONSchemaChecker.violations(of: document, against: schema)
        #expect(violations.count == 1)
        #expect(violations.first?.contains("$.results[0].engine") == true)
    }

    @Test("No singleton schema declares a top-level error property")
    func singletonSchemasProhibitTopLevelError() throws {
        let platformTargets: [([String], OutputView?)] = [
            (["doctor"], nil),
            (["doctor"], .full),
            (["authorize"], nil),
            (["stop-host"], nil)
        ]
        let mailTargets = ["status", "sync", "rebuild"].map { (["mail", "index", $0], OutputView?.none) }
        let mlTargets = [
            ["ml", "status"], ["ml", "warm"], ["ml", "prune"],
            ["ml", "listener", "status"], ["ml", "listener", "install"], ["ml", "listener", "uninstall"]
        ].map { ($0, OutputView?.none) }
        let searchTargets = ["status", "sync", "rebuild"].map { (["search", "index", $0], OutputView?.none) }
        let notesShortcutTargets = ["status", "install", "uninstall"].map {
            (["notes", "shortcuts", $0], OutputView?.none)
        }
        for (target, view) in platformTargets + mailTargets + mlTargets + searchTargets + notesShortcutTargets {
            let schema = try JSONSchemaChecker.schemaObject(for: target, view: view)
            let props = schema["properties"] as? [String: Any] ?? [:]
            #expect(props["error"] == nil, "Singleton schema \(target) must not declare top-level error")
            #expect(props["meta"] == nil && props["results"] == nil)
            if target.first == "mail" {
                let violations = JSONSchemaChecker.violations(of: ["present": false, "error": [:]], against: schema)
                #expect(violations == ["$: undeclared property error"])
            }
        }
    }

    @Test("cobble schema CLI matches SchemaCatalog for --list, summary, full view, and unknown target")
    func schemaCLISubprocessSmokeMatchesCatalog() async throws {
        let binary = try await TestCLI.buildIfMissing()

        let listRun = try await TestProcess.run(
            executable: binary, arguments: ["schema", "--list"], standardInput: .nullDevice
        )
        #expect(listRun.exitCode == 0)
        let listJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(listRun.stdout.utf8)) as? [String: Any]
        )
        let listed = try #require(listJSON["results"] as? [[String: Any]])
        #expect(listed.compactMap { $0["target"] as? String } == SchemaCatalog.allTargets.map(\.id))

        let doctorRun = try await TestProcess.run(
            executable: binary, arguments: ["schema", "doctor"], standardInput: .nullDevice
        )
        #expect(doctorRun.exitCode == 0)
        let expectedDoctor = try SmithRenderer.renderSingleton(
            try #require(SchemaCatalog.schema(for: "doctor"))
        ).stdout
        #expect(Data(doctorRun.stdout.utf8) == expectedDoctor)

        let fullRun = try await TestProcess.run(
            executable: binary,
            arguments: ["schema", "contacts", "find", "--view", "full"],
            standardInput: .nullDevice
        )
        #expect(fullRun.exitCode == 0)
        let expectedFull = try SmithRenderer.renderSingleton(
            try #require(SchemaCatalog.schema(for: "contacts.find", view: .full))
        ).stdout
        #expect(Data(fullRun.stdout.utf8) == expectedFull)

        let missingRun = try await TestProcess.run(
            executable: binary, arguments: ["schema", "nonexistent-target"], standardInput: .nullDevice
        )
        #expect(missingRun.exitCode == SmithExitCode.notFound.rawValue)
        #expect(missingRun.stderr.isEmpty)
        let missingJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(missingRun.stdout.utf8)) as? [String: Any]
        )
        #expect((missingJSON["error"] as? [String: Any])?["code"] as? String == "not_found")
    }

    @Test("The doctor schema requires the ml object in both views and rejects undeclared ml fields")
    func doctorSchemaRequiresTheMLObject() async throws {
        let base = #""commit":"dev","executionMode":"direct","healthy":true,"permissions":{},"#
            + #""phoneNumberMetadataReady":true,"signatureKind":"adhoc","version":"0.1.0""#
        let installed = #""ml":{"binaryPath":"/opt/cobble/cobble-ml","cachedModels":["parakeet-ultra"],"#
            + #""commit":"dev","licenses":["Apache-2.0","MIT"],"listener":{"pid":4242,"plistInstalled":true,"#
            + #""running":true},"semanticIndex":{"present":true,"syncedAt":"2026-12-07T10:00:00Z","#
            + #""vectorSpaceId":"space-1"},"traits":["Diarizer"],"versionMatches":true}"#
        let undeclared = #""ml":{"cachedModels":[],"licenses":[],"listener":{"plistInstalled":false,"#
            + #""running":false},"modelPath":"/tmp/model","semanticIndex":{"present":false},"traits":[],"#
            + #""versionMatches":false}"#
        for view in [OutputView.summary, .full] {
            #expect(try await JSONSchemaChecker.violations(
                response: "{\(base)}", command: ["doctor"], view: view
            ) == ["$: missing required ml"])
            #expect(try await JSONSchemaChecker.violations(
                response: "{\(base),\(installed)}", command: ["doctor"], view: view
            ).isEmpty)
            #expect(try await JSONSchemaChecker.violations(
                response: "{\(base),\(undeclared)}", command: ["doctor"], view: view
            ) == ["$.ml: undeclared property modelPath"])
        }
    }

    @Test("cobble ml warm and prune hand their flags to cobble-ml and forward receipts that match their schemas")
    func mlWarmAndPruneForwardSchemaValidReceipts() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-ml-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cobble = try await Self.stageCobbleBesideStubML(in: root)
        let home = root.appendingPathComponent("home", isDirectory: true)
        func run(_ arguments: [String]) async throws -> TestProcessOutput {
            try await TestCLI.runIsolated(
                cobble, arguments, home: home.path, environment: ["PATH": "/usr/bin:/bin"]
            )
        }
        func forwarded() throws -> String {
            try String(contentsOf: root.appendingPathComponent("arguments.txt"), encoding: .utf8)
        }

        let warm = try await run(["ml", "warm", "--models", "embeddings, d3-mini,embeddings", "--offline"])
        #expect(warm.exitCode == 0)
        #expect(try forwarded() == "warm --models embeddings,d3-mini --offline\n")
        #expect(try await JSONSchemaChecker.violations(response: warm.stdout, command: ["ml", "warm"]).isEmpty)

        let defaults = try await run(["ml", "warm"])
        #expect(defaults.exitCode == 0)
        #expect(try forwarded() == "warm\n")

        let prune = try await run(["ml", "prune"])
        #expect(prune.exitCode == 0)
        #expect(try forwarded() == "prune\n")
        #expect(try await JSONSchemaChecker.violations(response: prune.stdout, command: ["ml", "prune"]).isEmpty)

        let unknown = try await run(["ml", "warm", "--models", "llama"])
        #expect(unknown.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try forwarded() == "prune\n")
        let undeclared = #"{"cacheRoot":"/models","compiledBundles":[],"modelPath":"x","warmedFamilies":["asr"]}"#
        #expect(try await JSONSchemaChecker.violations(response: undeclared, command: ["ml", "warm"])
            == ["$: undeclared property modelPath"])
    }

    /// An isolated copy of cobble beside a stand-in cobble-ml that reports cobble's commit, records the
    /// arguments it is handed, and prints an invented receipt.
    private static func stageCobbleBesideStubML(in root: URL) async throws -> URL {
        let files = FileManager.default
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        let built = try await TestCLI.buildIfMissing()
        let cobble = bin.appendingPathComponent("cobble")
        try files.copyItem(at: built, to: cobble)
        let warmReceipt = #"{"cacheRoot":"/models","compiledBundles":["embeddinggemma-2-coreml-70fcf18f"],"#
            + #""warmedFamilies":["embeddings","d3-mini"]}"#
        let pruneReceipt = #"{"freedBytes":4096,"removedDirectories":["/models/retired-model/0000"]}"#
        let script = """
        #!/bin/bash
        set -euo pipefail
        if [[ "$1" == "status" ]]; then
            printf '{"cachedModels":[],"commit":"%s","traits":["Diarizer"],"version":"%s"}\\n' \\
                "\(SmithCore.buildCommit)" "\(SmithCore.version)"
            exit 0
        fi
        printf '%s\\n' "$*" > "\(root.appendingPathComponent("arguments.txt").path)"
        if [[ "$1" == "warm" ]]; then
            printf '%s\\n' '\(warmReceipt)'
        else
            printf '%s\\n' '\(pruneReceipt)'
        fi
        """
        let stub = bin.appendingPathComponent(MLRuntimePaths.executableName)
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return cobble
    }

    @Test("The default Mail search schema excludes full-view fields")
    func mailSearchSummaryRejectsFullResponse() async throws {
        let violations = try await JSONSchemaChecker.violations(
            response: SchemaFixtures.mailResponse(view: .full), command: ["mail", "search"]
        )
        #expect(violations == ["$.results[0]: undeclared property internetMessageId"])
    }

    @Test("S-15: The default calls list summary schema rejects full-only Call fields")
    func callsListSummaryRejectsFullResponse() async throws {
        let violations = try await JSONSchemaChecker.violations(
            response: SchemaFixtures.callsResponse(view: .full), command: ["calls", "list"]
        )
        #expect(!violations.isEmpty)
        #expect(violations.contains { $0.contains("undeclared property") })
    }

    @Test("S-15: The default voicemail list summary schema rejects full-only Voicemail fields")
    func voicemailListSummaryRejectsFullResponse() async throws {
        let violations = try await JSONSchemaChecker.violations(
            response: SchemaFixtures.voicemailResponse(view: .full), command: ["voicemail", "list"]
        )
        #expect(!violations.isEmpty)
        #expect(violations.contains { $0.contains("undeclared property") })
    }

    @Test("The Calendar fixture reports the skipped Calendar and reads it only in full view")
    func calendarFixtureCoversReadAndSkipped() throws {
        let service = SchemaFixtures.calendarService()
        let summary = try service.today()
        #expect(summary.extras.calendarsRead == nil)
        #expect(summary.extras.calendarsSkipped?.isEmpty == false)
        #expect(try service.today(options: CalendarReadOptions(view: .full)).extras.calendarsRead?.isEmpty == false)
    }

    static func rendered<Page: SmithRenderablePage>(_ page: Page) throws -> String {
        try #require(String(bytes: page.renderOutcomePage().stdout, encoding: .utf8))
    }
}

extension SchemaContractTests {
    @Test func retiredRemindersCommandsAndFlagsAreAbsentFromHelpAndCatalog() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let help = try await TestProcess.run(
            executable: binary, arguments: ["reminders", "--help"], standardInput: .nullDevice
        )
        #expect(help.exitCode == 0 && !help.stdout.contains("reap-smoke"))
        #expect(SchemaCatalog.schema(for: "reminders.reap-smoke") == nil)
        let target = try await TestProcess.run(
            executable: binary, arguments: ["schema", "reminders", "reap-smoke"], standardInput: .nullDevice
        )
        #expect(target.exitCode == 3)
        let writes = [
            ["create"], ["update"], ["complete"], ["uncomplete"], ["delete"], ["move"], ["reorder"],
            ["list-create"], ["list-update"], ["list-delete"], ["list-pin"], ["list-unpin"],
            ["section-create"], ["section-rename"], ["section-delete"], ["section-reorder"],
            ["group-create"], ["group-update"], ["group-reorder"], ["group-delete"], ["restore"],
            ["smart-list", "create"], ["smart-list", "update"], ["smart-list", "delete"],
            ["smart-list", "pin"], ["smart-list", "unpin"], ["template", "create"], ["template", "apply"],
            ["template", "delete"]
        ]
        for path in writes {
            let result = try await TestProcess.run(
                executable: binary, arguments: ["reminders"] + path + ["--help"], standardInput: .nullDevice
            )
            #expect(result.exitCode == 0, "\(path)")
            #expect(!result.stdout.contains("--dry-run") && !result.stdout.contains("--allow-copy"), "\(path)")
            if path == ["list-delete"] || path == ["group-delete"] {
                #expect(result.stdout.contains("--force"))
            }
        }
    }

    @Test func reminderSchemasRejectRetiredFieldsAndValidateEarlyRemindersStrictly() throws {
        let readSchema = try JSONSchemaChecker.schemaObject(for: ["reminders", "get"], view: .full)
        let read: [String: Any] = [
            "results": [["id": "R", "title": "Task", "listId": "L", "listTitle": "List",
                         "earlyReminders": [["unit": "hour", "value": "1", "unexpected": true]]]]
        ]
        let violations = JSONSchemaChecker.violations(of: read, against: readSchema)
        #expect(violations.contains {
            $0.contains("earlyReminders[0]") && $0.contains("missing") && $0.contains("label")
        })
        #expect(violations.contains { $0.contains("earlyReminders[0].value") && $0.contains("integer") })
        #expect(violations.contains { $0.contains("earlyReminders[0]") && $0.contains("unexpected") })
        let retiredFidelity = JSONSchemaChecker.violations(
            of: ["results": [], "fidelity": "eventkit_limited"], against: readSchema
        )
        #expect(retiredFidelity.contains { $0.contains("fidelity") })

        let writeSchema = try JSONSchemaChecker.schemaObject(for: ["reminders", "move"])
        let dryRun = JSONSchemaChecker.violations(
            of: ["results": [["action": "move", "status": "dry_run"]]], against: writeSchema
        )
        #expect(dryRun.contains { $0.contains("status") })
        let old: [String: Any] = [
            "results": [["action": "move", "status": "verified", "previousId": "old", "moveMethod": "clone_delete",
                         "subtaskIdMap": ["old": "new"]]], "dryRun": true
        ]
        let retired = JSONSchemaChecker.violations(of: old, against: writeSchema)
        for field in ["previousId", "moveMethod", "subtaskIdMap", "dryRun"] {
            #expect(retired.contains { $0.contains("undeclared property \(field)") }, "\(field): \(retired)")
        }
    }
}
