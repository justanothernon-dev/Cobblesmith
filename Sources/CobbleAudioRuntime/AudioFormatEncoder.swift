import AVFoundation
import Foundation
import SmithCore
import SmithMLContract

public struct SynthesizedPCM: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / sampleRate
    }
}

public struct EncodedAudioPayload: Sendable, Equatable {
    public let data: Data
    public let format: SpeechAudioContainerFormat
    public let contentType: String

    public init(data: Data, format: SpeechAudioContainerFormat, contentType: String) {
        self.data = data
        self.format = format
        self.contentType = contentType
    }
}

/// Encodes mono speech samples with Apple's own audio stack: 16-bit PCM WAV, or Opus in a CAF container.
public enum AudioFormatEncoder {
    /// The sample rates Opus encodes.
    private static let opusSampleRates: Set<Double> = [8_000, 12_000, 16_000, 24_000, 48_000]

    public static func encode(_ pcm: SynthesizedPCM, format rawFormat: String) throws -> EncodedAudioPayload {
        let format = try SpeechAudioContainerFormat.resolve(rawFormat)
        guard pcm.sampleRate >= 1, pcm.sampleRate <= Double(UInt32.max) else {
            throw encodingFailure("The sample rate \(pcm.sampleRate) is not a usable audio rate.")
        }
        let data = switch format {
        case .wav: wavData(pcm)
        case .caf: try opusCAFData(pcm)
        }
        return EncodedAudioPayload(data: data, format: format, contentType: format.contentType)
    }

    /// A canonical 44-byte RIFF header followed by little-endian 16-bit mono samples.
    private static func wavData(_ pcm: SynthesizedPCM) -> Data {
        let bytesPerSample = 2
        let sampleRate = UInt32(pcm.sampleRate.rounded())
        let dataBytes = UInt32(pcm.samples.count * bytesPerSample)
        var data = Data(capacity: 44 + Int(dataBytes))
        func append<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(Data("RIFF".utf8))
        append(36 + dataBytes)
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(sampleRate)
        append(sampleRate * UInt32(bytesPerSample))
        append(UInt16(bytesPerSample))
        append(UInt16(bytesPerSample * 8))
        data.append(Data("data".utf8))
        append(dataBytes)
        for sample in pcm.samples {
            let clamped = max(-1, min(1, sample.isFinite ? sample : 0))
            append(Int16((clamped * Float(Int16.max)).rounded()))
        }
        return data
    }

    /// `AVAudioFile` runs AudioToolbox's Opus encoder and writes the CAF container, so the file is staged
    /// in an owner-only temporary directory and read back.
    private static func opusCAFData(_ pcm: SynthesizedPCM) throws -> Data {
        guard opusSampleRates.contains(pcm.sampleRate) else {
            throw encodingFailure("Opus cannot encode audio sampled at \(Int(pcm.sampleRate)) Hz.")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-opus-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let url = directory.appendingPathComponent("speech.caf")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatOpus,
                AVSampleRateKey: pcm.sampleRate,
                AVNumberOfChannelsKey: 1
            ]
            let file = try AVAudioFile(
                forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
            )
            if !pcm.samples.isEmpty {
                try file.write(from: try buffer(of: pcm.samples, format: file.processingFormat))
            }
            file.close()
            return removingFreeChunks(from: try Data(contentsOf: url))
        } catch let error as SmithError {
            throw error
        } catch {
            throw encodingFailure("Could not encode Opus audio: \(error.localizedDescription)")
        }
    }

    /// Drops the CAF `free` chunks. The writer reserves a few hundred kilobytes of padding for a packet
    /// table that could still grow, which would dwarf a short reply; a finished file needs none of it.
    /// CAF chunks hold no absolute offsets, so the rest is copied unchanged.
    private static func removingFreeChunks(from caf: Data) -> Data {
        let bytes = [UInt8](caf)
        let headerLength = 8
        let chunkHeaderLength = 12
        guard bytes.count >= headerLength else { return caf }
        var output = Data(bytes[..<headerLength])
        var offset = headerLength
        while offset < bytes.count {
            guard offset + chunkHeaderLength <= bytes.count else { return caf }
            let type = bytes[offset..<offset + 4]
            let size = bytes[offset + 4..<offset + chunkHeaderLength].reduce(Int64(0)) { $0 << 8 | Int64($1) }
            // A size of -1 marks an audio data chunk that runs to the end of the file.
            let end = size < 0 ? bytes.count : offset + chunkHeaderLength + Int(size)
            guard end <= bytes.count else { return caf }
            if !type.elementsEqual("free".utf8) { output.append(contentsOf: bytes[offset..<end]) }
            offset = end
        }
        return output
    }

    private static func buffer(of samples: [Float], format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            throw encodingFailure("Could not allocate an audio buffer for \(samples.count) samples.")
        }
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    private static func encodingFailure(_ message: String) -> SmithError {
        SmithError(code: "audio_encoding_failed", message: message, exitCode: .runtimeOrUncertainFailure)
    }
}
