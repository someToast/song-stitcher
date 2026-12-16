import AVFoundation
import CoreMedia

/// Where a bridge sits: it replaces track A's packets from `firstReplacedA`
/// on and track B's packets before `firstKeptB`.
struct BridgeGeometry: Equatable {
    var firstReplacedA: Int       // iA
    var firstKeptB: Int           // jB
    var startA: Int               // A audible frame where the bridge starts (sA)
    var endA: Int                 // A audible frame where A's audio ends (after trims)
    var startB: Int               // B audible frame where B's audio starts (after trims)
    var resumeB: Int              // B audible frame where copying resumes (sB)
    var crossfade: Int            // frames overlapped at the splice (< 1 packet)
    var packets: Int              // bridge length in packets

    var aFrames: Int { endA - startA }
    var bFrames: Int { resumeB - startB }

    /// Lays out a bridge for a join where A's audio ends at `endA` and B's
    /// audio starts at `startB` (audible frames, trims applied).
    static func layout(a: SourceTrack, b: SourceTrack, endA: Int, startB: Int) throws -> BridgeGeometry {
        let fpp = a.fpp
        // At least 2 packets of each side go into the bridge: the packets
        // next to the copied ones must be untouched audio, so the decoder's
        // frame overlap lines up on both edges, and the crossfade (< 1
        // packet) sits in between.
        let iA = (endA - 2 * fpp + a.priming) / fpp
        let startA = iA * fpp - a.priming
        let jB = (startB + 2 * fpp + b.priming + fpp - 1) / fpp
        let resumeB = jB * fpp - b.priming
        guard endA > 2 * fpp, iA >= 1, startA >= 0 else { throw StitchError.trackTooShort(file: a.info.fileName) }
        guard jB < b.packetCount - 1 else { throw StitchError.trackTooShort(file: b.info.fileName) }
        let length = (endA - startA) + (resumeB - startB)
        let crossfade = length % fpp
        return BridgeGeometry(firstReplacedA: iA, firstKeptB: jB, startA: startA, endA: endA, startB: startB,
                              resumeB: resumeB, crossfade: crossfade, packets: (length - crossfade) / fpp)
    }
}

enum BridgeEncoder {
    /// Apple's AAC encoder lead-in, in frames.
    static let encoderPriming = 2112

    /// Encodes the bridge packets: A's audio from `startA` to `endA`, an
    /// equal-power crossfade of `crossfade` frames, then B's audio from
    /// `startB` to `resumeB`. Raw levels; no gain is applied.
    static func encode(_ g: BridgeGeometry, a: SourceTrack, b: SourceTrack) throws -> [Data] {
        let fpp = a.fpp
        let channels = a.info.format.channels
        // The encoder sees some of A's audio first, so its packet q0 starts
        // exactly at startA and its state matches A's own encoding.
        let q0 = (encoderPriming + fpp - 1) / fpp + 1
        let warmUp = q0 * fpp - encoderPriming
        // And some of B's audio after, so the last bridge packet ends cleanly.
        let lookahead = 4 * fpp

        let aPCM = try a.readPCM(from: g.startA - warmUp, count: warmUp + g.aFrames)
        let bPCM = try b.readPCM(from: g.startB, count: g.bFrames + lookahead)
        let bridgeFrames = g.packets * fpp
        let total = warmUp + bridgeFrames + lookahead
        let aKeep = warmUp + g.aFrames - g.crossfade

        let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: a.sampleRate, channels: AVAudioChannelCount(channels), interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(total)) else {
            throw StitchError.encodingFailed("no buffer")
        }
        input.frameLength = AVAudioFrameCount(total)
        for c in 0 ..< channels {
            let dst = input.floatChannelData![c]
            for i in 0 ..< aKeep { dst[i] = aPCM[c][i] }
            for i in 0 ..< g.crossfade {
                let x = (Float(i) + 0.5) / Float(g.crossfade) * .pi / 2
                dst[aKeep + i] = aPCM[c][aKeep + i] * cos(x) + bPCM[c][i] * sin(x)
            }
            for i in g.crossfade ..< g.bFrames + lookahead { dst[aKeep + i] = bPCM[c][i] }
        }

        var outASBD = AudioStreamBasicDescription(mSampleRate: a.sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
                                                  mFramesPerPacket: UInt32(fpp), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
                                                  mBitsPerChannel: 0, mReserved: 0)
        guard let outFormat = AVAudioFormat(streamDescription: &outASBD),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw StitchError.encodingFailed("no AAC encoder for \(a.info.format)")
        }
        // The source's bitrate or 256 kbps, whichever is higher (max 320)
        converter.bitRate = min(320_000, max(256_000, Int(a.info.bitRate.rounded(.up))))

        let feed = FeedOnce(input)
        var packets: [Data] = []
        while true {
            let out = AVAudioCompressedBuffer(format: outFormat, packetCapacity: 64, maximumPacketSize: max(converter.maximumOutputPacketSize, 1536))
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inStatus in
                if let b = feed.take() { inStatus.pointee = .haveData; return b }
                inStatus.pointee = .endOfStream
                return nil
            }
            if status == .error { throw StitchError.encodingFailed(error?.localizedDescription ?? "AAC encoder error") }
            for p in 0 ..< Int(out.packetCount) {
                let d = out.packetDescriptions![p]
                packets.append(Data(bytes: out.data.advanced(by: Int(d.mStartOffset)), count: Int(d.mDataByteSize)))
            }
            if status == .endOfStream || (status == .inputRanDry && out.packetCount == 0) { break }
        }
        let leading = Int(converter.primeInfo.leadingFrames)
        guard leading == 0 || leading == encoderPriming else {
            throw StitchError.encodingFailed("unexpected encoder lead-in of \(leading) frames")
        }
        guard packets.count >= q0 + g.packets else {
            throw StitchError.encodingFailed("encoder returned \(packets.count) packets, needed \(q0 + g.packets)")
        }
        return Array(packets[q0 ..< q0 + g.packets])
    }
}

private final class FeedOnce: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ b: AVAudioPCMBuffer) { buffer = b }
    func take() -> AVAudioPCMBuffer? { defer { buffer = nil }; return buffer }
}
