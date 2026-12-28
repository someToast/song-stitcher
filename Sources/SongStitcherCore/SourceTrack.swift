@preconcurrency import AVFoundation
import CoreMedia

/// The stream properties that must match for tracks to share one AAC stream.
public struct AudioFormatInfo: Sendable, Equatable, CustomStringConvertible {
    public var sampleRate: Double
    public var channels: Int
    public var framesPerPacket: Int
    public var formatID: AudioFormatID
    /// MPEG-4 audio object type (2 = AAC-LC).
    public var objectType: UInt32

    init(_ asbd: AudioStreamBasicDescription) {
        sampleRate = asbd.mSampleRate
        channels = Int(asbd.mChannelsPerFrame)
        framesPerPacket = Int(asbd.mFramesPerPacket)
        formatID = asbd.mFormatID
        objectType = asbd.mFormatFlags
    }

    public var description: String {
        "\(sampleRate.formatted(.number.grouping(.never))) Hz, \(channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) ch")"
    }
}

/// What the app shows about a source track.
public struct TrackInfo: Sendable, Identifiable {
    public var id: URL { url }
    public var url: URL
    public var format: AudioFormatInfo
    public var packetCount: Int
    /// Encoder lead-in and end padding, in frames (from the file's gapless info).
    public var priming: Int
    public var remainder: Int
    /// Audible length in frames.
    public var frames: Int
    public var bitRate: Double
    public var metadata: TrackMetadata
    /// Radiologik's track properties (overlap, trims, fades…), if the file has them.
    public var radiologik: RadiologikProperties?
    /// Sound Check (iTunNORM), if the track has it.
    public var soundCheck: SoundCheck? { metadata.soundCheck }

    public var duration: Double { Double(frames) / format.sampleRate }
    public var fileName: String { url.lastPathComponent }
}

/// A source file loaded for joining: its info and all of its AAC packets.
final class SourceTrack: @unchecked Sendable {
    let info: TrackInfo
    let formatDescription: CMFormatDescription
    /// Packets as read, with trims removed. Read-only after loading.
    let buffers: [CMSampleBuffer]
    /// Packet index at which each buffer starts.
    private let bufferStarts: [Int]

    var url: URL { info.url }
    var fpp: Int { info.format.framesPerPacket }
    var priming: Int { info.priming }
    var remainder: Int { info.remainder }
    var frames: Int { info.frames }
    var packetCount: Int { info.packetCount }
    var sampleRate: Double { info.format.sampleRate }

    private init(info: TrackInfo, formatDescription: CMFormatDescription, buffers: [CMSampleBuffer]) {
        self.info = info
        self.formatDescription = formatDescription
        self.buffers = buffers
        var starts: [Int] = []
        var n = 0
        for b in buffers { starts.append(n); n += CMSampleBufferGetNumSamples(b) }
        bufferStarts = starts
    }

    /// Where blocking AVAssetReader calls run (concurrent: files load in parallel).
    private static let readQueue = DispatchQueue(label: "SongStitcher.read", qos: .userInitiated, attributes: .concurrent)

    static func load(_ url: URL) async throws -> SourceTrack {
        let name = url.lastPathComponent
        let asset = AVURLAsset(url: url)
        let track: AVAssetTrack
        let format: CMFormatDescription
        do {
            guard let t = try await asset.loadTracks(withMediaType: .audio).first else { throw StitchError.unreadable(file: name, reason: "no audio track") }
            guard let f = try await t.load(.formatDescriptions).first else { throw StitchError.unreadable(file: name, reason: "no audio format") }
            track = t; format = try plainFormat(f)
        } catch let e as StitchError { throw e } catch {
            throw StitchError.unreadable(file: name, reason: error.localizedDescription)
        }
        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
            throw StitchError.unreadable(file: name, reason: "not an audio format")
        }
        let info = AudioFormatInfo(asbd)
        guard info.formatID == kAudioFormatMPEG4AAC else {
            let reason = info.formatID == kAudioFormatMPEG4AAC_HE || info.formatID == kAudioFormatMPEG4AAC_HE_V2
                ? "HE-AAC isn't supported yet, only AAC-LC" : "only AAC (.m4a) files can be joined"
            throw StitchError.unsupportedFormat(file: name, reason: reason)
        }
        guard info.framesPerPacket == 1024 else {
            throw StitchError.unsupportedFormat(file: name, reason: "\(info.framesPerPacket)-frame AAC packets")
        }

        // copyNextSampleBuffer blocks. Run it on a queue of its own, never on
        // Swift's shared concurrency threads: with several files loading at
        // once they would all block, and AVFoundation needs one of them to
        // deliver the data.
        let buffers: [CMSampleBuffer] = try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do {
                    let reader = try AVAssetReader(asset: asset)
                    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)  // compressed packets, no decoding
                    reader.add(output)
                    guard reader.startReading() else {
                        throw StitchError.unreadable(file: name, reason: reader.error?.localizedDescription ?? "can't start reading")
                    }
                    var buffers: [CMSampleBuffer] = []
                    while let b = output.copyNextSampleBuffer() {
                        if CMSampleBufferGetNumSamples(b) > 0 { buffers.append(b) }
                    }
                    guard reader.status == .completed, !buffers.isEmpty else {
                        throw StitchError.unreadable(file: name, reason: reader.error?.localizedDescription ?? "no audio packets")
                    }
                    nonisolated(unsafe) let result = buffers
                    continuation.resume(returning: result)
                } catch let e as StitchError {
                    continuation.resume(throwing: e)
                } catch {
                    continuation.resume(throwing: StitchError.unreadable(file: name, reason: error.localizedDescription))
                }
            }
        }

        // The reader reports the file's gapless info as trims on the first
        // and last buffers. Keep the numbers, then clear the trims: the joined
        // file gets its own.
        let rate = CMTimeScale(info.sampleRate)
        func frames(_ t: CMTime?) -> Int { Int((t ?? .zero).convertScale(rate, method: .roundHalfAwayFromZero).value) }
        let priming = frames(trimDuration(buffers.first!, kCMSampleBufferAttachmentKey_TrimDurationAtStart))
        let remainder = frames(trimDuration(buffers.last!, kCMSampleBufferAttachmentKey_TrimDurationAtEnd))
        buffers.forEach(clearTrims)

        let packetCount = buffers.reduce(0) { $0 + CMSampleBufferGetNumSamples($1) }
        let bytes = buffers.reduce(0) { $0 + CMSampleBufferGetTotalSampleSize($1) }
        let totalFrames = packetCount * info.framesPerPacket
        let audible = totalFrames - priming - remainder
        guard audible > 0 else { throw StitchError.unreadable(file: name, reason: "no audible frames") }

        let metadata = try await TrackMetadata.load(from: asset)
        let trackInfo = TrackInfo(url: url, format: info, packetCount: packetCount, priming: priming, remainder: remainder,
                                  frames: audible, bitRate: Double(bytes * 8) / (Double(totalFrames) / info.sampleRate), metadata: metadata,
                                  radiologik: try? RadiologikProperties.read(from: url))
        return SourceTrack(info: trackInfo, formatDescription: format, buffers: buffers)
    }

    /// Sample buffers holding packets `range`.
    func packets(_ range: Range<Int>) throws -> [CMSampleBuffer] {
        guard !range.isEmpty else { return [] }
        var out: [CMSampleBuffer] = []
        for (i, b) in buffers.enumerated() {
            let base = bufferStarts[i], n = CMSampleBufferGetNumSamples(b)
            let lo = max(range.lowerBound, base), hi = min(range.upperBound, base + n)
            if lo < hi { out.append(lo == base && hi == base + n ? b : try slice(b, from: lo - base, to: hi - base)) }
            if base >= range.upperBound { break }
        }
        return out
    }

    /// Reads `count` audible frames from `start` as non-interleaved float,
    /// zero-filled outside the track. Raw levels: Sound Check is never applied to the audio.
    func readPCM(from start: Int, count: Int) throws -> [[Float]] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) } catch {
            throw StitchError.unreadable(file: info.fileName, reason: error.localizedDescription)
        }
        let channels = Int(file.processingFormat.channelCount)
        var out = [[Float]](repeating: [Float](repeating: 0, count: count), count: channels)
        let lo = max(0, start), hi = min(Int(file.length), start + count)
        guard lo < hi else { return out }
        file.framePosition = AVAudioFramePosition(lo)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(hi - lo)) else { return out }
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(hi - lo)) } catch {
            throw StitchError.unreadable(file: info.fileName, reason: error.localizedDescription)
        }
        for c in 0 ..< channels {
            let src = buffer.floatChannelData![c]
            out[c].withUnsafeMutableBufferPointer { dst in
                for i in 0 ..< Int(buffer.frameLength) { dst[lo - start + i] = src[i] }
            }
        }
        return out
    }
}

/// Checks that `other` can share one AAC stream with `first`.
func checkCompatible(_ first: SourceTrack, _ other: SourceTrack) throws {
    let a = first.info.format, b = other.info.format
    var problems: [String] = []
    if a.sampleRate != b.sampleRate { problems.append("sample rate \(b.sampleRate.formatted(.number.grouping(.never))) Hz vs \(a.sampleRate.formatted(.number.grouping(.never))) Hz") }
    if a.channels != b.channels { problems.append("\(b.channels) channels vs \(a.channels)") }
    if a.objectType != b.objectType { problems.append("a different AAC type") }
    if !problems.isEmpty {
        throw StitchError.incompatible(file: other.info.fileName, reason: problems.joined(separator: ", "))
    }
}

/// A file read and checked once, ready to join in any order.
public struct LoadedTrack: Sendable, Identifiable {
    public let info: TrackInfo
    let source: SourceTrack
    public var id: URL { info.url }

    public static func load(_ url: URL) async throws -> LoadedTrack {
        let s = try await SourceTrack.load(url)
        return LoadedTrack(info: s.info, source: s)
    }

    /// Why this track can't follow `first` in a join, or nil if it can.
    public func incompatibility(with first: LoadedTrack) -> String? {
        do { try checkCompatible(first.source, source); return nil } catch {
            return (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }
}
