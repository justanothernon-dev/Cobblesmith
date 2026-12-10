import AVFoundation
import Foundation
import SmithCore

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
        case .wav: try wavData(pcm)
        case .caf: try opusCAFData(opusSampleRates.contains(pcm.sampleRate) ? pcm : resampled(pcm, to: 24_000))
        }
        return EncodedAudioPayload(data: data, format: format, contentType: format.contentType)
    }

    /// A canonical 44-byte RIFF header followed by little-endian 16-bit mono samples.
    private static func wavData(_ pcm: SynthesizedPCM) throws -> Data {
        let bytesPerSample = 2
        let sampleRate = UInt32(pcm.sampleRate.rounded())
        let sizes = try wavSizes(sampleRate: sampleRate, sampleCount: pcm.samples.count)
        var data = Data(capacity: 44 + Int(sizes.dataBytes))
        func append<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(Data("RIFF".utf8))
        append(sizes.riffBytes)
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(sampleRate)
        append(sizes.byteRate)
        append(UInt16(bytesPerSample))
        append(UInt16(bytesPerSample * 8))
        data.append(Data("data".utf8))
        append(sizes.dataBytes)
        for sample in pcm.samples {
            let clamped = max(-1, min(1, sample.isFinite ? sample : 0))
            append(Int16((clamped * Float(Int16.max)).rounded()))
        }
        return data
    }

    struct WAVSizes: Equatable {
        let byteRate: UInt32
        let dataBytes: UInt32
        let riffBytes: UInt32
    }

    /// The three 32-bit header sizes of a 16-bit mono WAV, refusing audio too large to describe.
    static func wavSizes(sampleRate: UInt32, sampleCount: Int) throws -> WAVSizes {
        let (byteRate, rateOverflow) = sampleRate.multipliedReportingOverflow(by: 2)
        let (byteCount, countOverflow) = sampleCount.multipliedReportingOverflow(by: 2)
        guard !rateOverflow, !countOverflow, let dataBytes = UInt32(exactly: byteCount),
              dataBytes <= UInt32.max - 36 else {
            throw encodingFailure("The audio is too large for a WAV file.")
        }
        return WAVSizes(byteRate: byteRate, dataBytes: dataBytes, riffBytes: 36 + dataBytes)
    }

    private static func resampled(_ pcm: SynthesizedPCM, to rate: Double) throws -> SynthesizedPCM {
        guard !pcm.samples.isEmpty else { return SynthesizedPCM(samples: [], sampleRate: rate) }
        let failure = encodingFailure("Could not resample audio from \(Int(pcm.sampleRate)) Hz.")
        guard let source = AVAudioFormat(standardFormatWithSampleRate: pcm.sampleRate, channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let converter = AVAudioConverter(from: source, to: target) else { throw failure }
        let capacity = (Double(pcm.samples.count) * rate / pcm.sampleRate).rounded(.up) + 1_024
        guard capacity <= Double(AVAudioFrameCount.max),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity)) else {
            throw failure
        }
        // The converter calls the input block synchronously, on this thread.
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = try buffer(of: pcm.samples, format: source)
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            defer { pending = nil }
            inputStatus.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        guard status != .error, conversionError == nil, let channel = output.floatChannelData?[0] else {
            throw failure
        }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        return SynthesizedPCM(samples: samples, sampleRate: rate)
    }

    /// `AVAudioFile` runs AudioToolbox's Opus encoder and writes the CAF container, so the file is staged
    /// in an owner-only temporary directory and read back.
    private static func opusCAFData(_ pcm: SynthesizedPCM) throws -> Data {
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
