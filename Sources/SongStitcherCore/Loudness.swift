@preconcurrency import AVFoundation
import Accelerate

/// A track's loudness over time: the K-weighted (ITU-R BS.1770) mean square
/// of every 50 ms block, summed over channels. Used to work out how much
/// each song counts towards the joined file's Sound Check.
public struct Loudness: Sendable, Equatable {
    /// Mean square per 50 ms block.
    public var blocks: [Float]

    static let blockSeconds = 0.05
    static let percentile = 0.95

    public init(blocks: [Float]) { self.blocks = blocks }

    /// The level of the loud passages: the 95th percentile block, in dB.
    public var level: Double { Self.db(Self.percentileValue(blocks)) }

    static func percentileValue(_ v: [Float]) -> Float {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[Int(Double(s.count - 1) * percentile)]
    }

    static func db(_ p: Float) -> Double { 10 * log10(max(Double(p), 1e-20)) }

    private static let queue = DispatchQueue(label: "SongStitcher.loudness", qos: .utility, attributes: .concurrent)

    /// Decodes the whole file and measures it (about a second per song).
    public static func measure(_ url: URL) async throws -> Loudness {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try measureNow(url)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func measureNow(_ url: URL) throws -> Loudness {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let fs = format.sampleRate
        let channels = Int(format.channelCount)
        let blockFrames = max(1, Int((blockSeconds * fs).rounded()))
        let chunk = AVAudioFrameCount(blockFrames * 200)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw StitchError.writingFailed("No memory to measure loudness") }
        var filters = (0 ..< channels).map { _ in kWeighting(fs) }
        var blocks: [Float] = []
        var filtered = [[Float]](repeating: [], count: channels)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            let n = Int(buffer.frameLength)
            guard n > 0 else { break }
            for c in 0 ..< channels {
                let input = Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: n))
                filtered[c] = filters[c]?.apply(input: input) ?? input
            }
            var i = 0
            while i + blockFrames <= n {
                var sum: Float = 0
                for c in 0 ..< channels {
                    filtered[c].withUnsafeBufferPointer { p in
                        var ms: Float = 0
                        vDSP_measqv(p.baseAddress! + i, 1, &ms, vDSP_Length(blockFrames))
                        sum += ms
                    }
                }
                blocks.append(sum)
                i += blockFrames
            }
        }
        return Loudness(blocks: blocks)
    }

    /// The BS.1770 pre-filter: a high shelf (+4 dB above ~1.7 kHz) and a
    /// high-pass (~38 Hz), for any sample rate.
    static func kWeighting(_ fs: Double) -> vDSP.Biquad<Float>? {
        var k = tan(.pi * 1681.9744509555319 / fs)
        let q = 0.7071752369554193, vh = pow(10, 3.99984385397 / 20), vb = pow(vh, 0.499666774155)
        var a0 = 1 + k / q + k * k
        let shelf = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0,
                     2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
        k = tan(.pi * 38.13547087613982 / fs)
        let q2 = 0.5003270373253953
        a0 = 1 + k / q2 + k * k
        let highPass = [1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q2 + k * k) / a0]
        return vDSP.Biquad(coefficients: shelf + highPass, channelCount: 1, sectionCount: 2, ofType: Float.self)
    }
}
