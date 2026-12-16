import AVFoundation
import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Speech synthesis service, speak contract, and audio file output")
struct SpeechSynthesisTests {
    private static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-speak-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    #if MLAudioTTS
    @Test("With MLAudioTTS, an offline request speaks from the cache or reports model_not_cached")
    func offlineSpeechNeverDownloads() async throws {
        #expect(AudioRuntimeCapabilities.traits.contains("MLAudioTTS"))
        let service = SpeechSynthesisService()
        do {
            let speech = try await service.synthesize(SpeechSynthesisRequest(text: "Hello.", offline: true))
            #expect(speech.model == .phonon31m)
            #expect(speech.pcm.sampleRate == 24_000)
            #expect(!speech.pcm.samples.isEmpty)
            #expect(await service.loadedModelIDs == ["phonon31m"])
        } catch let error as SmithError {
            #expect(error.code == "model_not_cached")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(await service.loadedModelIDs.isEmpty)
        }
    }
    #else
    @Test("Without MLAudioTTS, speech and tts warming report capability_not_built and name the trait")
    func absentTraitIsReported() async throws {
        #expect(!AudioRuntimeCapabilities.traits.contains("MLAudioTTS"))
        let service = SpeechSynthesisService()
        await #expect { try await service.synthesize(SpeechSynthesisRequest(text: "Hello.")) } throws: { error in
            let failure = error as? SmithError
            return failure?.code == "capability_not_built" && failure?.exitCode == .usageError
                && failure?.payload.remediation?.hasSuffix("--traits MLAudioTTS") == true
        }
        await #expect { try await AudioModelWarmer.warm(.tts, offline: true) } throws: { error in
            (error as? SmithError)?.code == "capability_not_built"
        }
        #expect(await service.loadedModelIDs.isEmpty)
    }
    #endif

    @Test("WAV output carries the sample rate and length, and Opus resamples a rate it cannot encode")
    func encoderHeaderAndRates() throws {
        let pcm = SynthesizedPCM(samples: [0, 2, -2, .nan], sampleRate: 22_050)
        let wav = try AudioFormatEncoder.encode(pcm, format: " WAV ")
        let bytes = [UInt8](wav.data)
        #expect(wav.contentType == "audio/wav")
        #expect(bytes.count == 44 + 8)
        #expect(bytes[24..<28] == [0x22, 0x56, 0x00, 0x00])
        #expect(bytes[40..<44] == [8, 0, 0, 0])
        #expect(bytes[44...] == [0x00, 0x00, 0xFF, 0x7F, 0x01, 0x80, 0x00, 0x00])
        #expect(try AudioFormatEncoder.encode(pcm, format: "opus").data.prefix(4) == Data("caff".utf8))
    }

    @Test("Opus CAF output carries no padding and still reads back with every frame")
    func opusOutputIsCompact() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let samples = (0..<24_000).map { Float(sin(2.0 * .pi * 220.0 * Double($0) / 24_000.0) * 0.3) }
        let caf = try AudioFormatEncoder.encode(SynthesizedPCM(samples: samples, sampleRate: 24_000), format: "caf")
        #expect(caf.contentType == "audio/x-caf")
        #expect(caf.data.count < 32_000)
        #expect(caf.data.range(of: Data("free".utf8)) == nil)

        let url = directory.appendingPathComponent("tone.caf")
        try caf.data.write(to: url)
        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == 24_000)
        #expect(file.length == 24_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24_000))
        try file.read(into: buffer)
        #expect(buffer.frameLength == 24_000)
    }

    @Test("Speak flags resolve to one request and forward unchanged to cobble-ml speak")
    func speakContractResolvesAndForwards() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolve: (String) -> String = { SmithPaths.resolvePath($0, relativeTo: directory.path) }

        let inline = try SpeakContractOptions.parse([
            "--out", "reply.caf", "--voice", "en_us_Easton", "--temperature", "0.6", "--", "--hi there"
        ])
        let request = try inline.request(resolvePath: resolve)
        #expect(request.text == "--hi there")
        #expect(request.format == .caf)
        #expect(request.model == .phonon31m)
        #expect(request.voice == "en_us_Easton")
        #expect(request.temperature == 0.6)
        #expect(request.outputURL.path.hasSuffix("/reply.caf"))
        let forwarded = inline.forwardedArguments(resolvePath: resolve)
        #expect(!forwarded.contains("--model"))
        #expect(try SpeakContractOptions.parse(forwarded).request(resolvePath: resolve) == request)

        let script = directory.appendingPathComponent("script.txt")
        try Data("From a file.".utf8).write(to: script)
        let fromFile = try SpeakContractOptions.parse([
            "--text-file", "script.txt", "--out", "reply.caf", "--format", "wav", "--offline"
        ])
        let fileRequest = try fromFile.request(resolvePath: resolve)
        #expect(fileRequest.text == "From a file.")
        #expect(fileRequest.format == .wav && fileRequest.model == .phonon31m)
        #expect(fileRequest.temperature == nil)
        #expect(fileRequest.offline)
        #expect(fromFile.forwardedArguments(resolvePath: resolve).contains(script.path))

        #expect(throws: (any Error).self) { try SpeakContractOptions.parse(["--out", "reply.wav"]) }
        #expect(throws: (any Error).self) {
            try SpeakContractOptions.parse(["--out", "reply.wav", "--text-file", "script.txt", "hi"])
        }
        #expect(throws: (any Error).self) {
            try SpeakContractOptions.parse(["--out", "r.mp3", "--format", "mp3", "hi"])
        }
        #expect(throws: (any Error).self) {
            try SpeakContractOptions.parse(["--model", "kokoro-v3", "--out", "r.wav", "hi"])
        }
        #expect(throws: (any Error).self) {
            try SpeakContractOptions.parse(["--model", "phonon31m", "--out", "r.wav", "hi"])
        }
        #expect(throws: (any Error).self) {
            try SpeakContractOptions.parse(["--temperature", "0", "--out", "r.wav", "hi"])
        }
        #expect(throws: (any Error).self) {
            try SpeakContractOptions.parse(["--temperature", "-0.5", "--out", "r.wav", "hi"])
        }
        let blank = try SpeakContractOptions.parse(["--out", "reply.wav", "  "])
        #expect { try blank.request(resolvePath: resolve) } throws: { ($0 as? SmithError)?.code == "empty_input" }
    }

    @Test("Omitting --out uses $TMPDIR/cobble-speak without creating dir before validation or write")
    func speakOmittingOutDefersDirectoryCreationUntilWrite() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolve: (String) -> String = { SmithPaths.resolvePath($0, relativeTo: directory.path) }

        let noOut = try SpeakContractOptions.parse(["--format", "caf", "Default temp output"])
        let noOutRequest = try noOut.request(resolvePath: resolve)
        #expect(noOutRequest.format == .caf)
        #expect(noOutRequest.outputURL.deletingLastPathComponent().lastPathComponent == "cobble-speak")
        #expect(noOutRequest.outputURL.lastPathComponent.hasPrefix("speech-"))
        #expect(noOutRequest.outputURL.pathExtension == "caf")

        // Pure defaultOutputURL must not create cobble-speak/ on disk.
        let isolatedRoot = directory.appendingPathComponent("fresh-tmp", isDirectory: true)
        let deferredURL = SpeakOutput.defaultOutputURL(format: .wav, temporaryRoot: isolatedRoot)
        let speakDir = isolatedRoot.appendingPathComponent("cobble-speak", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: speakDir.path))

        // Protected TMPDIR fails checkDestination without creating cobble-speak/.
        let protectedRoot = SmithPaths.homeDirectoryURL()
            .appendingPathComponent("Library/Group Containers/group.example.invented", isDirectory: true)
        let protectedURL = SpeakOutput.defaultOutputURL(format: .wav, temporaryRoot: protectedRoot)
        #expect { try SpeakOutput.checkDestination(protectedURL) } throws: { error in
            (error as? SmithError)?.code == "overwrite_refused"
        }
        #expect(!FileManager.default.fileExists(atPath: protectedURL.deletingLastPathComponent().path))

        // Writing audio creates cobble-speak/ with 0700 permissions.
        let pcm = SynthesizedPCM(samples: [Float](repeating: 0.1, count: 2_400), sampleRate: 24_000)
        let wav = try AudioFormatEncoder.encode(pcm, format: "wav")
        _ = try SpeakOutput.write(wav.data, for: SpeakRequest(text: "hi", outputURL: deferredURL))
        let speakPerms = try FileManager.default.attributesOfItem(atPath: speakDir.path)[.posixPermissions] as? Int
        #expect(speakPerms == 0o700)
    }

    @Test("A config file that still sets the retired ml.kokoroFoldedGenerator key loads without error")
    func retiredKokoroSettingIsIgnored() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        try Data(#"{"ml":{"kokoroFoldedGenerator":true,"listenerIdleTimeout":"1m"}}"#.utf8).write(to: url)
        let config = try SmithConfigLoader.load(from: url)
        struct Settings: Decodable { let listenerIdleTimeout: String }
        #expect(config.domainConfig(Settings.self, for: "ml")?.listenerIdleTimeout == "1m")
    }

    @Test("Spoken audio is written to --out with a receipt, and protected containers are refused")
    func speakOutputWritesAndRefuses() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pcm = SynthesizedPCM(samples: [Float](repeating: 0.2, count: 12_000), sampleRate: 24_000)
        let wav = try AudioFormatEncoder.encode(pcm, format: "wav")
        let request = SpeakRequest(text: "hi", outputURL: directory.appendingPathComponent("made/reply.wav"))

        let receipt = try SpeakOutput.write(wav.data, for: request, durationSeconds: 1.26)
        #expect(try Data(contentsOf: request.outputURL) == wav.data)
        #expect(receipt == SpeakReceipt(
            path: request.outputURL.path, format: "wav", model: "phonon31m", voice: "en_us_Miles",
            durationSeconds: 1.3, bytes: wav.data.count
        ))

        let protected = SpeakRequest(text: "hi", outputURL: SmithPaths.homeDirectoryURL()
            .appendingPathComponent("Library/Group Containers/group.example.invented/reply.wav"))
        #expect { try SpeakOutput.write(wav.data, for: protected) } throws: { error in
            (error as? SmithError)?.code == "overwrite_refused"
        }
        let overDirectory = SpeakRequest(text: "hi", outputURL: directory)
        #expect { try SpeakOutput.write(wav.data, for: overDirectory) } throws: { error in
            (error as? SmithError)?.code == "speak_write_failed"
        }
    }
}
