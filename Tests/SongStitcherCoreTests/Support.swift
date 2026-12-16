import AVFoundation
import Foundation
@testable import SongStitcherCore

/// Synthetic test audio and decoding helpers.
enum Fixture {
    static let sampleRate = 44100.0

    /// A temporary folder for one test.
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SongStitcherTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A continuous stereo chirp: no repeating period, so any misalignment
    /// shows up as a large error.
    static func chirp(frames: Int) -> [[Float]] {
        let sr = sampleRate
        return [
            (0 ..< frames).map { i in let t = Double(i) / sr; return Float(0.5 * sin(2 * .pi * (220 * t + 40 * t * t))) },
            (0 ..< frames).map { i in let t = Double(i) / sr; return Float(0.5 * sin(2 * .pi * (330 * t + 25 * t * t))) },
        ]
    }

    static func slice(_ pcm: [[Float]], _ range: Range<Int>) -> [[Float]] { pcm.map { Array($0[range]) } }

    /// Encodes `pcm` to AAC-LC in an .m4a with Apple's encoder (with gapless info).
    static func encode(_ pcm: [[Float]], to url: URL, sampleRate: Double = sampleRate) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: pcm.count, AVEncoderBitRateKey: 256_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(pcm.count), interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm[0].count))!
        buffer.frameLength = AVAudioFrameCount(pcm[0].count)
        for c in 0 ..< pcm.count { pcm[c].withUnsafeBufferPointer { buffer.floatChannelData![c].update(from: $0.baseAddress!, count: pcm[c].count) } }
        try file.write(from: buffer)
        file.close()
    }

    /// Re-writes an .m4a with tags (packets and gapless info unchanged).
    static func tag(_ url: URL, _ items: [AVMetadataItem]) async throws -> URL {
        let source = try await SourceTrack.load(url)
        let out = url.deletingPathExtension().appendingPathExtension("tagged.m4a")
        try await M4AWriter.write(to: out, buffers: source.buffers, format: source.formatDescription, sampleRate: source.sampleRate,
                                  framesPerPacket: source.fpp, priming: source.priming, remainder: source.remainder, metadata: items, chapters: [])
        return out
    }

    static func item(_ identifier: String, _ value: Any, dataType: String? = nil) -> AVMetadataItem {
        let i = AVMutableMetadataItem()
        i.identifier = AVMetadataIdentifier(rawValue: identifier)
        i.value = value as? NSCopying & NSObjectProtocol
        if let dataType { i.dataType = dataType }
        return i
    }

    /// Three tracks cut from one chirp at non-frame-aligned points.
    struct Album {
        var reference: [[Float]]
        var cuts: [Int]
        var urls: [URL]
    }

    static func album(in folder: URL, cuts: [Int] = [190_556, 370_001], total: Int = 529_200) throws -> Album {
        let ref = chirp(frames: total)
        let bounds = [0] + cuts + [total]
        var urls: [URL] = []
        for i in 0 ..< bounds.count - 1 {
            let url = folder.appendingPathComponent("part\(i + 1).m4a")
            try encode(slice(ref, bounds[i] ..< bounds[i + 1]), to: url)
            urls.append(url)
        }
        return Album(reference: ref, cuts: cuts, urls: urls)
    }
}

enum Decode {
    /// As Radiologik DJ plays it: AVAudioFile (honors iTunSMPB, ignores edit lists).
    static func audioFile(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: pcm)
        return (0 ..< Int(pcm.format.channelCount)).map { Array(UnsafeBufferPointer(start: pcm.floatChannelData![$0], count: Int(pcm.frameLength))) }
    }

    /// As Music and Quick Look play it: AVFoundation (honors edit lists).
    static func avFoundation(_ url: URL) async throws -> [[Float]] {
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .audio).first!
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.startReading()
        var interleaved: [Float] = []
        while let b = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(b) else { continue }
            let n = CMBlockBufferGetDataLength(block) / 4
            var chunk = [Float](repeating: 0, count: n)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
            interleaved += chunk
        }
        return [stride(from: 0, to: interleaved.count, by: 2).map { interleaved[$0] }, stride(from: 1, to: interleaved.count, by: 2).map { interleaved[$0] }]
    }
}

enum Measure {
    /// RMS difference between decoded[dStart...] and reference[rStart...] (channel 0).
    static func rmsError(_ decoded: [[Float]], from dStart: Int, _ reference: [[Float]], from rStart: Int, count: Int) -> Double {
        var sum = 0.0
        for i in 0 ..< count {
            let d = Double(decoded[0][dStart + i] - reference[0][rStart + i])
            sum += d * d
        }
        return sqrt(sum / Double(count))
    }

    /// Largest second difference within ±`radius` of `center`, divided by
    /// the 99.9th percentile of the whole signal's second difference. A
    /// click or gap gives a large ratio; a clean join stays near 1.
    static func discontinuity(_ x: [[Float]], at center: Int, radius: Int = 2048) -> Double {
        let s = x[0]
        let d2 = (2 ..< s.count).map { abs(Double(s[$0] - 2 * s[$0 - 1] + s[$0 - 2])) }
        let sorted = d2.sorted()
        let p999 = sorted[Int(Double(sorted.count - 1) * 0.999)]
        let lo = max(0, center - radius - 2), hi = min(d2.count, center + radius - 2)
        return d2[lo ..< hi].max()! / p999
    }
}
