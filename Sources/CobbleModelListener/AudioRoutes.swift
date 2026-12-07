import CobbleAudioRuntime
import Foundation
import HTTPTypes
import Hummingbird
import MultipartKit
import NIOCore
import SmithCore
import SmithMLContract

/// The body of `POST /v1/audio/speech`: text and how to speak it. Any key outside the fields the listener
/// understands is refused, so a request can never name a file for the listener to read or write.
enum SpeechRequestBody {
    static let allowedKeys: Set<String> = ["input", "model", "voice", "response_format", "kokoro_folded"]

    static func parse(_ data: Data) throws(ListenerFailure) -> ListenerSpeechInput {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw invalid("invalid_json", "Send a JSON object with an input string.")
        }
        let unknown = Set(object.keys).subtracting(allowedKeys).sorted()
        guard unknown.isEmpty else {
            throw invalid(
                "unknown_field",
                "Unsupported field(s): \(unknown.joined(separator: ", ")). Send text in input; "
                    + "the Model Listener reads and writes no files."
            )
        }
        guard let input = object["input"] as? String,
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("invalid_input", "input must be a nonempty string.")
        }
        let model = try string("model", in: object) ?? SpeechModelID.standard.rawValue
        guard SpeechModelID(rawValue: model) != nil else {
            let known = SpeechModelID.allCases.map(\.rawValue).joined(separator: ", ")
            throw ListenerFailure(
                status: .notFound, code: "model_not_found",
                message: "Unknown speech model '\(model)'. This listener serves \(known)."
            )
        }
        let format = try string("response_format", in: object) ?? SpeechAudioContainerFormat.wav.rawValue
        do {
            _ = try SpeechAudioContainerFormat.resolve(format)
        } catch {
            throw invalid("unsupported_audio_format", "response_format must be wav, caf, or opus (Opus in CAF).")
        }
        let folded: Bool
        switch object["kokoro_folded"] {
        case nil, is NSNull: folded = false
        case let flag as Bool: folded = flag
        default: throw invalid("invalid_kokoro_folded", "kokoro_folded must be true or false.")
        }
        return ListenerSpeechInput(
            input: input, model: model, voice: try string("voice", in: object),
            responseFormat: format, kokoroFolded: folded
        )
    }

    private static func string(_ key: String, in object: [String: Any]) throws(ListenerFailure) -> String? {
        switch object[key] {
        case nil, is NSNull: return nil
        case let value as String: return value
        default: throw invalid("invalid_\(key)", "\(key) must be a string.")
        }
    }

    private static func invalid(_ code: String, _ message: String) -> ListenerFailure {
        ListenerFailure(status: .badRequest, code: code, message: message)
    }
}

/// The `multipart/form-data` body of `POST /v1/audio/transcriptions`: the audio bytes and how to
/// transcribe them. A form field the listener does not understand is refused.
enum TranscriptionForm {
    static let allowedFields: Set<String> = ["file", "model", "language", "response_format"]
    static let responseFormats: Set<String> = ["json", "verbose_json"]

    static func parse(_ body: ByteBuffer, contentType: String?) throws(ListenerFailure) -> ListenerTranscribeInput {
        guard let boundary = boundary(in: contentType) else {
            throw invalid("invalid_multipart", "Send multipart/form-data with a boundary and a file part.")
        }
        var fields: [String: MultipartPart] = [:]
        for part in try parts(of: body, boundary: boundary) {
            guard let name = part.name, allowedFields.contains(name) else {
                throw invalid(
                    "unknown_field",
                    "Unsupported form field '\(part.name ?? "")'. Send audio bytes in file; "
                        + "the Model Listener reads no files."
                )
            }
            fields[name] = part
        }
        guard let file = fields["file"], file.body.readableBytes > 0 else {
            throw invalid("missing_file", "The file part with the audio bytes is required.")
        }
        let model = text(fields["model"])
        if let model, model != ModelListenerEndpoint.transcriptionModelID {
            throw ListenerFailure(
                status: .notFound, code: "model_not_found",
                message: "Unknown transcription model '\(model)'. This listener serves "
                    + "\(ModelListenerEndpoint.transcriptionModelID)."
            )
        }
        let responseFormat = text(fields["response_format"]) ?? "json"
        guard responseFormats.contains(responseFormat) else {
            throw invalid("unsupported_response_format", "response_format must be json or verbose_json.")
        }
        return ListenerTranscribeInput(
            audioBytes: Data(file.body.readableBytesView),
            filename: filename(of: file) ?? "audio.wav",
            model: model,
            language: text(fields["language"]),
            responseFormat: responseFormat
        )
    }

    private static func parts(
        of body: ByteBuffer, boundary: String
    ) throws(ListenerFailure) -> [MultipartPart] {
        var parts: [MultipartPart] = []
        var headers = HTTPHeaders()
        var partBody = ByteBuffer()
        let parser = MultipartParser(boundary: boundary)
        parser.onHeader = { headers.add(name: $0, value: $1) }
        parser.onBody = { partBody.writeBuffer(&$0) }
        parser.onPartComplete = {
            parts.append(MultipartPart(headers: headers, body: partBody))
            headers = HTTPHeaders()
            partBody = ByteBuffer()
        }
        do {
            try parser.execute(body)
        } catch {
            throw invalid("invalid_multipart", "The multipart/form-data body could not be parsed.")
        }
        return parts
    }

    private static func boundary(in contentType: String?) -> String? {
        guard let contentType else { return nil }
        let pieces = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard pieces.first?.lowercased() == "multipart/form-data" else { return nil }
        let prefix = "boundary="
        guard let parameter = pieces.dropFirst().first(where: { $0.lowercased().hasPrefix(prefix) }) else {
            return nil
        }
        let value = parameter.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return value.isEmpty ? nil : value
    }

    /// The upload's own name. Only its extension is ever used, to tell the decoder the container.
    private static func filename(of part: MultipartPart) -> String? {
        let prefix = "filename="
        return part.headers["Content-Disposition"].first?
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.lowercased().hasPrefix(prefix) }
            .map { $0.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
    }

    private static func text(_ part: MultipartPart?) -> String? {
        guard let part else { return nil }
        let value = String(buffer: part.body).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func invalid(_ code: String, _ message: String) -> ListenerFailure {
        ListenerFailure(status: .badRequest, code: code, message: message)
    }
}

/// The listener's audio routes. Both are compute-only: text in and audio out, or audio bytes in and
/// transcript JSON out. They sit behind the same loopback `Host` and `Origin` checks as every other route.
struct AudioRoutes: Sendable {
    let speech: ModelListenerServer.SpeechHandler
    let transcribe: ModelListenerServer.TranscribeHandler
    let activity: ListenerActivity

    func register(on router: Router<BasicRequestContext>) {
        router.post("/v1/audio/speech") { request, _ in try await speak(request) }
        router.post("/v1/audio/transcriptions") { request, _ in try await transcribe(request) }
    }

    private func speak(_ request: Request) async throws -> Response {
        var request = request
        let input: ListenerSpeechInput
        do {
            let body = try await request.collectBody(upTo: ListenerRoutes.maxBodyBytes)
            input = try SpeechRequestBody.parse(Data(body.readableBytesView))
        } catch let failure as ListenerFailure {
            return failure.response
        } catch is NIOTooManyBytesError {
            return Self.tooLarge(limit: ListenerRoutes.maxBodyBytes)
        }
        let audio: EncodedAudioPayload
        do {
            audio = try await speech(input)
        } catch let error as SmithError {
            return ListenerRoutes.failure(for: error).response
        }
        activity.recordAudio(modelID: input.model ?? SpeechModelID.standard.rawValue)
        return Response(
            status: .ok,
            headers: [.contentType: audio.contentType, .contentLength: "\(audio.data.count)"],
            body: ResponseBody(byteBuffer: ByteBuffer(bytes: audio.data))
        )
    }

    private func transcribe(_ request: Request) async throws -> Response {
        var request = request
        let limit = ModelListenerEndpoint.maxAudioUploadBytes
        // A declared length over the cap is refused before a byte of the body is read.
        if let declared = request.headers[.contentLength].flatMap({ Int($0) }), declared > limit {
            return Self.tooLarge(limit: limit)
        }
        let input: ListenerTranscribeInput
        do {
            let body = try await request.collectBody(upTo: limit)
            input = try TranscriptionForm.parse(body, contentType: request.headers[.contentType])
        } catch let failure as ListenerFailure {
            return failure.response
        } catch is NIOTooManyBytesError {
            return Self.tooLarge(limit: limit)
        }
        let transcript: Data
        do {
            transcript = try await transcribe(input)
        } catch let error as SmithError {
            return ListenerRoutes.failure(for: error).response
        }
        activity.recordAudio(modelID: ModelListenerEndpoint.transcriptionModelID)
        return Response(
            status: .ok,
            headers: [.contentType: "application/json; charset=utf-8", .contentLength: "\(transcript.count)"],
            body: ResponseBody(byteBuffer: ByteBuffer(bytes: transcript))
        )
    }

    /// `413`, asking the client to close the connection rather than send the rest of the body.
    private static func tooLarge(limit: Int) -> Response {
        var response = ListenerFailure(
            status: .contentTooLarge, code: "payload_too_large",
            message: "The request body is larger than the \(limit / 1_048_576) MB this route accepts."
        ).response
        response.headers[.connection] = "close"
        return response
    }
}
