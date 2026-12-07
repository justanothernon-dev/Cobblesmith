import CobbleCalendar
import CobbleContacts
@testable import CobbleMail
import CobbleMessages
import CobblePhotos
import CobbleReminders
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

    @Test("No singleton schema declares a top-level error property")
    func singletonSchemasProhibitTopLevelError() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let platformTargets = [["doctor"], ["doctor", "--view", "full"], ["authorize"], ["stop-host"]]
        let mailTargets = ["status", "sync", "rebuild"].map { ["mail", "index", $0] }
        for target in platformTargets + mailTargets {
            let emitted = try await TestProcess.run(
                executable: binary, arguments: ["schema"] + target, standardInput: .nullDevice
            )
            #expect(emitted.exitCode == 0)
            let schema = try #require(
                try JSONSerialization.jsonObject(with: Data(emitted.stdout.utf8)) as? [String: Any]
            )
            let props = schema["properties"] as? [String: Any] ?? [:]
            #expect(props["error"] == nil, "Singleton schema \(target) must not declare top-level error")
            #expect(props["meta"] == nil && props["results"] == nil)
            if target.first == "mail" {
                let violations = JSONSchemaChecker.violations(of: ["present": false, "error": [:]], against: schema)
                #expect(violations == ["$: undeclared property error"])
            }
        }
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
