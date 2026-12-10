import CobblePhone
import Foundation
import SmithCore
import Testing

@Suite("CobblePhone Foundation Models, Cursor, and Errors Unit Tests")
struct PhoneFoundationUnitTests {
    @Test("S-06: PhoneCursor encodes unpadded base64url v1 JSON and rejects malformed or wrong-version tokens")
    func phoneCursorRoundTripAndValidation() throws {
        let cursor = PhoneCursor(rawTimestamp: 818_265_600.0, rowPK: 42)
        let token = cursor.encode()
        #expect(!token.isEmpty)
        #expect(!token.contains("="))
        #expect(!token.contains("+"))
        #expect(!token.contains("/"))

        let decoded = try PhoneCursor.decode(token)
        #expect(decoded == cursor)

        // Spec example token: {"v":1,"ts":818265600.0,"pk":42}
        let specDecoded = try PhoneCursor.decode("eyJ2IjoxLCJ0cyI6ODE4MjY1NjAwLjAsInBrIjo0Mn0")
        #expect(specDecoded == cursor)

        let wrongVersion = Data(#"{"v":2,"ts":818265600.0,"pk":42}"#.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        for invalid in ["", "%%%not-base64%%%", wrongVersion, "e30"] {
            do {
                _ = try PhoneCursor.decode(invalid)
                Issue.record("Expected usage_error for cursor token \(invalid)")
            } catch let error as SmithError {
                #expect(error.code == "usage_error")
                #expect(error.exitCode == .usageError)
                #expect(error.retrySafe == false)
            }
        }
    }

    @Test("S-04: PhoneOutcomeExtras follows the missing-key rule for fresh stores and false stoppedEarly")
    func phoneOutcomeExtrasMissingKeyEncoding() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let fresh = PhoneOutcomeExtras(storeModifiedAt: nil, stoppedEarly: false)
        let freshJSON = try #require(
            try JSONSerialization.jsonObject(with: encoder.encode(fresh)) as? [String: Any]
        )
        #expect(freshJSON["storeModifiedAt"] == nil)
        #expect(freshJSON["stoppedEarly"] == nil)

        let staleDate = Date(timeIntervalSince1970: 1_796_378_400)
        let staleStopped = PhoneOutcomeExtras(storeModifiedAt: staleDate, stoppedEarly: true)
        let staleJSON = try #require(
            try JSONSerialization.jsonObject(with: encoder.encode(staleStopped)) as? [String: Any]
        )
        #expect(staleJSON["storeModifiedAt"] is String)
        #expect(staleJSON["stoppedEarly"] as? Bool == true)
    }

    @Test("PhoneErrors maps domain failures to specification codes, exit codes, and retrySafe flags")
    func phoneErrorContracts() {
        let usage = PhoneErrors.usageError("Invalid --limit")
        #expect(usage.code == "usage_error" && usage.exitCode == .usageError && !usage.retrySafe)

        let filter = PhoneErrors.unsupportedFilter("Missing column")
        #expect(filter.code == "unsupported_filter" && filter.exitCode == .usageError && !filter.retrySafe)

        let badUUID = PhoneErrors.invalidVoicemailID("bad")
        #expect(badUUID.code == "invalid_voicemail_id" && badUUID.exitCode == .usageError && !badUUID.retrySafe)

        let callMissing = PhoneErrors.callNotFound("123")
        #expect(callMissing.code == "call_not_found" && callMissing.exitCode == .notFound && !callMissing.retrySafe)

        let vmMissing = PhoneErrors.voicemailNotFound("123")
        #expect(vmMissing.code == "voicemail_not_found" && vmMissing.exitCode == .notFound && !vmMissing.retrySafe)

        let noTranscript = PhoneErrors.transcriptUnavailable(
            id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            hasAudio: true
        )
        #expect(noTranscript.code == "transcript_unavailable" && noTranscript.exitCode == .notFound)
        #expect((noTranscript.hint ?? noTranscript.remediation ?? "").contains("transcribe --voicemail"))

        let fda = PhoneErrors.fullDiskAccessRequired(domain: "calls", status: .unknown)
        #expect(fda.code == "full_disk_access_required")
        #expect(fda.exitCode == .permissionOrGuardBlocked)
        #expect(fda.missingPermission == "full_disk_access")

        let callsNotReady = PhoneErrors.callsStoreNotReady()
        #expect(callsNotReady.code == "calls_store_not_ready" && callsNotReady.retrySafe == true)
        #expect(callsNotReady.exitCode == .runtimeOrUncertainFailure)

        let vmNotReady = PhoneErrors.voicemailStoreNotReady()
        #expect(vmNotReady.code == "voicemail_store_not_ready" && vmNotReady.retrySafe == true)

        let callsBusy = PhoneErrors.callsStoreBusy()
        #expect(callsBusy.code == "calls_store_busy" && callsBusy.retrySafe == true)

        let vmBusy = PhoneErrors.voicemailStoreBusy()
        #expect(vmBusy.code == "voicemail_store_busy" && vmBusy.retrySafe == true)

        let callsSchema = PhoneErrors.callsSchemaUnsupported()
        #expect(callsSchema.code == "calls_schema_unsupported" && callsSchema.retrySafe == false)
        #expect(callsSchema.exitCode == .runtimeOrUncertainFailure)

        let vmSchema = PhoneErrors.voicemailSchemaUnsupported()
        #expect(vmSchema.code == "voicemail_schema_unsupported" && vmSchema.retrySafe == false)

        let decodeFailed = PhoneErrors.transcriptDecodeFailed(id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB")
        #expect(decodeFailed.code == "transcript_decode_failed" && decodeFailed.retrySafe == false)
        #expect(decodeFailed.exitCode == .runtimeOrUncertainFailure)

        let ambiguous = PhoneErrors.ambiguousContact()
        #expect(ambiguous.code == "ambiguous_contact" && ambiguous.exitCode == .ambiguousTarget)
        #expect(ambiguous.candidates == nil)
    }
}
