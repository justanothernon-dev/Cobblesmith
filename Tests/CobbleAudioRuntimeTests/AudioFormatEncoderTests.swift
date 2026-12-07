import AVFoundation
import CobbleAudioRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Native AudioToolbox WAV and CAF Opus Encoding")
struct AudioFormatEncoderTests {
    @Test("S-07: AudioFormatEncoder encodes valid RIFF WAV and CAF Opus and rejects mp3 and aac")
    func encodesValidRIFFWAVAndCAFOpusAndRejectsUnsupportedFormats() throws {
        let sampleRate = 24_000.0
        let sampleCount = 4_800
        let samples = (0..<sampleCount).map { idx in
            Float(sin(2.0 * .pi * 440.0 * Double(idx) / sampleRate) * 0.4)
        }
        let pcm = SynthesizedPCM(samples: samples, sampleRate: sampleRate)

        let wav = try AudioFormatEncoder.encode(pcm, format: "wav")
        #expect(wav.format == .wav)
        #expect(wav.data.prefix(4) == Data("RIFF".utf8))
        #expect(wav.data.dropFirst(8).prefix(4) == Data("WAVE".utf8))

        let caf = try AudioFormatEncoder.encode(pcm, format: "caf")
        #expect(caf.format == .caf)
        #expect(caf.data.prefix(4) == Data("caff".utf8))

        let opusAlias = try AudioFormatEncoder.encode(pcm, format: "opus")
        #expect(opusAlias.format == .caf)
        #expect(opusAlias.data.prefix(4) == Data("caff".utf8))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-enc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cafURL = tempDir.appendingPathComponent("sample.caf")
        try caf.data.write(to: cafURL)
        let cafFile = try AVAudioFile(forReading: cafURL)
        #expect(cafFile.length > 0)

        for unsupported in ["mp3", "aac"] {
            do {
                _ = try AudioFormatEncoder.encode(pcm, format: unsupported)
                Issue.record("Expected unsupported_audio_format for \(unsupported)")
            } catch let error as SmithError {
                #expect(error.code == "unsupported_audio_format")
                #expect(error.exitCode == .usageError)
            }
        }
    }
}
