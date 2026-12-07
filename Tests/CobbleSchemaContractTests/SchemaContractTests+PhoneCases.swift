import CobblePhone
import Foundation
import SmithCore
import Testing

extension SchemaContractTests {
    static var callsCases: [Case] {
        [
            Case(schema: ["calls", "list"], view: .summary) { try SchemaFixtures.callsResponse(view: .summary) },
            Case(schema: ["calls", "list"], view: .full) { try SchemaFixtures.callsResponse(view: .full) },
            Case(schema: ["calls", "get"], view: .summary) { try SchemaFixtures.callsResponse(view: .summary) },
            Case(schema: ["calls", "get"], view: .full) { try SchemaFixtures.callsResponse(view: .full) },
            Case(schema: ["calls", "get"]) { try SchemaFixtures.callsResponse(view: .full) },
            Case(schema: ["error"]) {
                let err = PhoneErrors.callsStoreNotReady()
                let envelope = SmithErrorEnvelope(error: err.payload.withBuildInfo(version: "0.1.0", commit: "dev"))
                return try #require(String(bytes: try SmithRenderer.renderSingleton(envelope).stdout, encoding: .utf8))
            }
        ]
    }

    static var voicemailCases: [Case] {
        [
            Case(schema: ["voicemail", "list"], view: .summary) {
                try SchemaFixtures.voicemailResponse(view: .summary)
            },
            Case(schema: ["voicemail", "list"], view: .full) {
                try SchemaFixtures.voicemailResponse(view: .full)
            },
            Case(schema: ["voicemail", "search"], view: .summary) {
                try SchemaFixtures.voicemailResponse(view: .summary, includeSnippet: true)
            },
            Case(schema: ["voicemail", "search"], view: .full) {
                try SchemaFixtures.voicemailResponse(view: .full, includeSnippet: true)
            },
            Case(schema: ["voicemail", "get"], view: .summary) {
                try SchemaFixtures.voicemailResponse(view: .summary)
            },
            Case(schema: ["voicemail", "get"], view: .full) {
                try SchemaFixtures.voicemailResponse(view: .full, includeInlineTranscript: true)
            },
            Case(schema: ["voicemail", "get"]) {
                try SchemaFixtures.voicemailResponse(view: .full, includeInlineTranscript: true)
            },
            Case(schema: ["voicemail", "transcript"], view: .summary) {
                try SchemaFixtures.voicemailTranscriptResponse(view: .summary)
            },
            Case(schema: ["voicemail", "transcript"], view: .full) {
                try SchemaFixtures.voicemailTranscriptResponse(view: .full)
            },
            Case(schema: ["voicemail", "transcript"]) {
                try SchemaFixtures.voicemailTranscriptResponse(view: .full)
            },
            Case(schema: ["voicemail", "export"], view: .summary) {
                try SchemaFixtures.voicemailExportResponse()
            },
            Case(schema: ["voicemail", "export"], view: .full) {
                try SchemaFixtures.voicemailExportResponse()
            },
            Case(schema: ["voicemail", "export"]) {
                try SchemaFixtures.voicemailExportResponse()
            }
        ]
    }
}
