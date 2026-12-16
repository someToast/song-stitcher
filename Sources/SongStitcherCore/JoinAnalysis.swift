import Foundation

/// Settings for silence trimming at one join.
public struct SilenceTrim: Sendable, Equatable, Codable {
    /// Audio quieter than this counts as silence.
    public var thresholdDB: Double = -60
    /// How much of the silence to keep next to the sound, in milliseconds.
    public var marginMS: Double = 10
    /// Silence shorter than this is left alone, in milliseconds.
    public var minimumMS: Double = 20
    public init(thresholdDB: Double = -60, marginMS: Double = 10, minimumMS: Double = 20) {
        self.thresholdDB = thresholdDB; self.marginMS = marginMS; self.minimumMS = minimumMS
    }
}

/// Everything adjustable about one join (between track N and N+1).
public struct JoinSettings: Sendable, Equatable, Codable {
    /// Frames removed from the end of the first track.
    public var trimEndFrames = 0
    /// Frames removed from the start of the second track.
    public var trimStartFrames = 0
    /// Cut silence at the join (after the manual trims). Off when nil.
    public var silenceTrim: SilenceTrim?
    public init(trimEndFrames: Int = 0, trimStartFrames: Int = 0, silenceTrim: SilenceTrim? = nil) {
        self.trimEndFrames = trimEndFrames; self.trimStartFrames = trimStartFrames; self.silenceTrim = silenceTrim
    }
}

/// Something about a join worth pointing out before export.
public enum JoinWarning: Sendable, Equatable {
    /// The second track is this many dB louder (or quieter, if negative)
    /// than the end of the first, measured over 2 s each side.
    case loudnessStep(dB: Double)
    /// The first track ends at full level: it probably continues into the
    /// next track on the album, so silence at the join will be heard as a gap.
    case firstEndsAbruptly
    /// The second track starts with this much silence (milliseconds).
    case secondStartsWithSilence(ms: Double)
}

/// What a join will do, for display. Frame counts at the source sample rate.
public struct JoinReport: Sendable, Equatable {
    public var index: Int
    public var settings: JoinSettings
    /// Silence found and cut (0 if silence trimming is off or none found).
    public var silenceCutFromFirst: Int
    public var silenceCutFromSecond: Int
    /// Total frames removed from each side (manual + silence).
    public var totalTrimEnd: Int
    public var totalTrimStart: Int
    /// Frames overlapped by the micro-crossfade at the splice.
    public var crossfadeFrames: Int
    /// Re-encoded frames in the output (Bridge mode; 0 for Exact).
    public var reencodedFrames: Int
    /// RMS level in dBFS over 2 s before the join (first track) and after it (second).
    public var levelBeforeDB: Double
    public var levelAfterDB: Double
    public var warnings: [JoinWarning]
}

enum Analysis {
    static func linear(_ db: Double) -> Float { Float(pow(10, db / 20)) }
    static func db(_ linear: Double) -> Double { 20 * log10(max(linear, 1e-9)) }

    /// Silent frames at the end of `track`'s audio up to `end` (or at the
    /// start from `start`), minus the margin. 0 if shorter than the minimum.
    /// Looks at most 2 s in.
    static func silence(in track: SourceTrack, atEnd: Bool, edge: Int, trim: SilenceTrim) throws -> Int {
        let raw = try silentRun(in: track, atEnd: atEnd, edge: edge, thresholdDB: trim.thresholdDB)
        let sr = track.sampleRate
        guard Double(raw) >= trim.minimumMS / 1000 * sr else { return 0 }
        return max(0, raw - Int(trim.marginMS / 1000 * sr))
    }

    /// Length of the run of samples below the threshold at an edge.
    static func silentRun(in track: SourceTrack, atEnd: Bool, edge: Int, thresholdDB: Double) throws -> Int {
        let window = min(Int(2 * track.sampleRate), atEnd ? edge : track.frames - edge)
        guard window > 0 else { return 0 }
        let pcm = try track.readPCM(from: atEnd ? edge - window : edge, count: window)
        let threshold = linear(thresholdDB)
        var count = 0
        for k in 0 ..< window {
            let i = atEnd ? window - 1 - k : k
            if pcm.contains(where: { abs($0[i]) > threshold }) { break }
            count += 1
        }
        return count
    }

    /// RMS in dBFS of `count` frames from `start`, all channels.
    static func level(of track: SourceTrack, from start: Int, count: Int) throws -> Double {
        let pcm = try track.readPCM(from: start, count: count)
        var sum = 0.0
        var n = 0
        for ch in pcm { for v in ch { sum += Double(v * v) }; n += ch.count }
        return db(sqrt(sum / Double(max(n, 1))))
    }

    static func warnings(first: SourceTrack, second: SourceTrack, endFirst: Int, startSecond: Int,
                         levelBefore: Double, levelAfter: Double) throws -> [JoinWarning] {
        var w: [JoinWarning] = []
        let sr = first.sampleRate
        let step = levelAfter - levelBefore
        if abs(step) >= 2, levelBefore > -50, levelAfter > -50 { w.append(.loudnessStep(dB: (step * 10).rounded() / 10)) }
        let tail = try level(of: first, from: endFirst - Int(0.05 * sr), count: Int(0.05 * sr))
        if tail > -40 { w.append(.firstEndsAbruptly) }
        let lead = try silentRun(in: second, atEnd: false, edge: startSecond, thresholdDB: -60)
        if Double(lead) >= 0.05 * sr { w.append(.secondStartsWithSilence(ms: (Double(lead) / sr * 1000).rounded())) }
        return w
    }
}
