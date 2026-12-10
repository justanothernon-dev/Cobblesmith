import AVFoundation
import Foundation
import SmithCore
@testable import SmithMLContract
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

    @Test("Opus keeps its native sample rates and resamples others to 24 kHz", arguments: [
        (8_000.0, 8_000.0), (12_000.0, 12_000.0), (16_000.0, 16_000.0), (24_000.0, 24_000.0),
        (48_000.0, 48_000.0), (22_050.0, 24_000.0), (44_100.0, 24_000.0)
    ])
    func opusSampleRates(input: Double, encoded: Double) throws {
        let samples = (0..<Int(input)).map { Float(sin(2.0 * .pi * 440.0 * Double($0) / input) * 0.4) }
        let caf = try AudioFormatEncoder.encode(SynthesizedPCM(samples: samples, sampleRate: input), format: "caf")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cbl-rate-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try caf.data.write(to: url)
        let file = try AVAudioFile(forReading: url)
        // AudioToolbox may report an Opus file at its 48 kHz decode rate, so compare the stored duration.
        let description = file.fileFormat.streamDescription.pointee
        #expect(description.mSampleRate == encoded)
        #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 1) < 0.05)
    }

    @Test("WAV refuses audio whose sizes overflow its 32-bit header fields", arguments: [
        (UInt32.max / 2 + 1, 1), // byte rate
        (UInt32(24_000), Int(UInt32.max / 2) + 1), // data size
        (UInt32(24_000), Int(UInt32.max / 2) - 10) // RIFF size
    ] as [(UInt32, Int)])
    func wavHeaderOverflow(sampleRate: UInt32, sampleCount: Int) {
        let error = #expect(throws: SmithError.self) {
            try AudioFormatEncoder.wavSizes(sampleRate: sampleRate, sampleCount: sampleCount)
        }
        #expect(error?.code == "audio_encoding_failed")
    }
}
