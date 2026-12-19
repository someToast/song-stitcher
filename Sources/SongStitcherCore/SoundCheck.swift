import Foundation

/// Apple's Sound Check value: the iTunNORM tag (a freeform iTunes item,
/// com.apple.iTunes / iTunNORM) holding ten hex numbers:
///  0-1  left/right adjustment, 1/1000 of a watt (gain = -10 log10(v / 1000))
///  2-3  the same on a 1/2500 scale
///  4-5, 8-9  statistics (undocumented; carried as the larger value)
///  6-7  left/right peaks
/// Players apply it at playback; the audio itself is never changed.
public struct SoundCheck: Sendable, Equatable {
    public var values: [UInt32]

    static let identifier = "itlk/com.apple.iTunes.iTunNORM"
    static let dataType = "com.apple.metadata.datatype.UTF-8"

    /// A spread between tracks' Sound Check gains at or beyond this is
    /// flagged: the quieter song will play clearly quieter in the joined
    /// file than it does on its own.
    public static let cautionSpreadDB = 6.0

    public init?(text: String) {
        let parts = text.split(whereSeparator: \.isWhitespace).compactMap { UInt32($0, radix: 16) }
        guard parts.count == 10, parts[0] > 0, parts[1] > 0 else { return nil }
        values = parts
    }

    init(values: [UInt32]) { self.values = values }

    /// The tag's text, as iTunes writes it.
    public var text: String { values.map { String(format: " %08X", $0) }.joined() }

    /// The playback gain in dB (negative turns it down), from the louder channel.
    public var gainDB: Double { -10 * log10(Double(max(values[0], values[1])) / 1000) }

    /// The value for tracks played back to back: loudness is averaged as
    /// power, weighted by each track's length, which is what a measurement
    /// of the joined audio would find. Peaks and statistics take the largest.
    public static func combined(_ parts: [(SoundCheck, frames: Int)]) -> SoundCheck? {
        let total = parts.reduce(0) { $0 + $1.frames }
        guard !parts.isEmpty, total > 0 else { return nil }
        var out = [UInt32](repeating: 0, count: 10)
        for i in 0 ..< 10 {
            if i < 4 {
                let mean = parts.reduce(0.0) { $0 + Double($1.0.values[i]) * Double($1.frames) } / Double(total)
                out[i] = UInt32(mean.rounded())
            } else {
                out[i] = parts.map { $0.0.values[i] }.max() ?? 0
            }
        }
        return SoundCheck(values: out)
    }
}

/// Sound Check across the tracks of a join.
public struct SoundCheckSummary: Sendable, Equatable {
    /// Each track's gain in dB, in join order (nil: the track has none).
    public var trackGains: [Double?]
    /// What the joined file gets (nil if any track has none).
    public var combined: SoundCheck?
    /// True once the estimate uses the songs' measured loudness, which
    /// matches what iVolume finds on the joined file within about 0.1 dB.
    /// Until then it's a length-weighted power average of the tags.
    public private(set) var measured = false

    var sources: [SoundCheck?]
    var frames: [Int]

    init(tracks: [TrackInfo]) {
        sources = tracks.map(\.soundCheck)
        frames = tracks.map(\.frames)
        trackGains = sources.map { $0?.gainDB }
        let parts = zip(sources, frames).compactMap { s, f in s.map { ($0, frames: f) } }
        combined = parts.count == sources.count ? SoundCheck.combined(parts) : nil
    }

    /// Refines the estimate with each track's measured loudness (in join
    /// order). The joined file's level is the 95th percentile of all its
    /// 50 ms blocks, the way ReplayGain-style meters (and iVolume) rate it.
    /// Each song's tag predicts the joined value as its own gain minus how
    /// much louder the joined file measures than it; the predictions are
    /// weighted by each song's share of the joined file's loudest blocks.
    public mutating func refine(with loudness: [Loudness]) {
        guard loudness.count == sources.count, let base = combined,
              let gain = Self.estimate(gains: trackGains.compactMap { $0 }, loudness: loudness) else { return }
        // Keep the tags' channel balance, peaks and statistics; scale the
        // adjustment fields to the estimated gain.
        let target = 1000 * pow(10, -gain / 10)
        let scale = target / Double(max(base.values[0], base.values[1]))
        var values = base.values
        for i in 0 ..< 4 { values[i] = UInt32(min(Double(UInt32.max), (Double(values[i]) * scale).rounded())) }
        combined = SoundCheck(values: values)
        measured = true
    }

    static func estimate(gains: [Double], loudness: [Loudness]) -> Double? {
        guard gains.count == loudness.count, !gains.isEmpty else { return nil }
        let threshold = Loudness.percentileValue(loudness.flatMap(\.blocks))
        let joinedLevel = Loudness.db(threshold)
        let counts = loudness.map { l in Double(l.blocks.reduce(0) { $1 >= threshold ? $0 + 1 : $0 }) }
        let total = counts.reduce(0, +)
        guard total > 0 else { return nil }
        var g = 0.0
        for i in gains.indices {
            g += counts[i] / total * (gains[i] - (joinedLevel - loudness[i].level))
        }
        return g
    }
    public var anyPresent: Bool { trackGains.contains { $0 != nil } }
    public var missing: Bool { anyPresent && trackGains.contains { $0 == nil } }

    /// Loudest minus quietest track gain, in dB.
    public var spreadDB: Double {
        let g = trackGains.compactMap { $0 }
        guard let lo = g.min(), let hi = g.max() else { return 0 }
        return hi - lo
    }

    /// How much louder (+) or quieter (-) each song plays in the joined file
    /// than on its own with Sound Check.
    public var shifts: [Double?] {
        guard let c = combined?.gainDB else { return trackGains.map { _ in nil } }
        return trackGains.map { $0.map { c - $0 } }
    }

    /// The gains in dB a player using Sound Check applies either side of a
    /// join: the joined file's single value, or with `original` each track's
    /// own. A missing value means no adjustment.
    public func playbackGains(join: Int, original: Bool) -> (before: Double, after: Double) {
        guard trackGains.indices.contains(join), trackGains.indices.contains(join + 1) else { return (0, 0) }
        if original { return (trackGains[join] ?? 0, trackGains[join + 1] ?? 0) }
        let gain = combined?.gainDB ?? 0
        return (gain, gain)
    }

    /// Worth a look: a track without Sound Check, or a wide spread.
    public var needsCaution: Bool { missing || spreadDB >= SoundCheck.cautionSpreadDB }
}
