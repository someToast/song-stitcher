import AVFoundation
import CoreMedia

/// How joins are made.
public enum JoinMode: String, Sendable, Codable, CaseIterable {
    /// Copy every packet, except ~0.14 s at each join that is decoded,
    /// spliced exactly and re-encoded. Seamless in every player, including
    /// AVAudioFile-based ones such as Radiologik DJ. The default.
    case bridge
    /// Copy every packet and hide the junk at each join with an MP4 edit
    /// list. Fully lossless, but only AVFoundation players (Music, Quick
    /// Look) honor it; AVAudioFile players hear a gap at each join.
    case exact
}

/// The outcome of an export.
public struct StitchResult: Sendable {
    public var url: URL
    public var mode: JoinMode
    /// Audible length of the joined file, in frames.
    public var frames: Int
    public var sampleRate: Double
    public var songs: [SongMark]
    public var joins: [JoinReport]
    public var duration: Double { Double(frames) / sampleRate }
    /// Re-encoded share of the audio (Bridge mode).
    public var reencodedFraction: Double { Double(joins.reduce(0) { $0 + $1.reencodedFrames }) / Double(max(frames, 1)) }
}

/// A short decoded stretch around one join, exactly as the export will play
/// through AVAudioFile (Bridge mode) or AVFoundation (Exact mode).
public struct PreviewClip: Sendable {
    public var sampleRate: Double
    /// Non-interleaved float samples, one array per channel.
    public var channels: [[Float]]
    /// Where the second track starts within the clip.
    public var joinFrame: Int
    public var frameCount: Int { channels.first?.count ?? 0 }

    public init(sampleRate: Double, channels: [[Float]], joinFrame: Int) {
        self.sampleRate = sampleRate; self.channels = channels; self.joinFrame = joinFrame
    }

    /// The clip as it sounds with a gain in dB either side of the join.
    public func applyingGains(before: Double, after: Double) -> PreviewClip {
        guard before != 0 || after != 0 else { return self }
        let a = Float(pow(10, before / 20)), b = Float(pow(10, after / 20))
        var out = self
        for c in out.channels.indices {
            for i in out.channels[c].indices { out.channels[c][i] *= i < joinFrame ? a : b }
        }
        return out
    }
}

/// A set of tracks to join, with per-join settings and tags. Load once,
/// adjust, preview and export as often as needed.
public actor StitchSession {
    public nonisolated let tracks: [TrackInfo]
    public private(set) var joinSettings: [JoinSettings]
    public var mode: JoinMode = .bridge
    public var metadata: JoinedMetadata
    private nonisolated let sources: [SourceTrack]
    /// Encoded bridges, reused while a join's settings don't change.
    private var bridgeCache: [Int: (BridgeGeometry, [Data])] = [:]

    public init(urls: [URL]) async throws {
        var loaded: [LoadedTrack] = []
        for url in urls { loaded.append(try await LoadedTrack.load(url)) }
        try self.init(tracks: loaded)
    }

    /// A session from tracks already loaded: cheap, so an app can load each
    /// file once and make a new session whenever the order changes.
    public init(tracks loadedTracks: [LoadedTrack]) throws {
        guard loadedTracks.count >= 2 else { throw StitchError.notEnoughTracks }
        let loaded = loadedTracks.map(\.source)
        for s in loaded.dropFirst() { try checkCompatible(loaded[0], s) }
        sources = loaded
        tracks = loaded.map(\.info)
        joinSettings = Array(repeating: JoinSettings(), count: loaded.count - 1)
        metadata = JoinedMetadata(merging: loaded.map(\.info))
    }

    public nonisolated var sampleRate: Double { sources[0].sampleRate }

    public func setJoinSettings(_ settings: JoinSettings, at join: Int) {
        joinSettings[join] = settings
    }

    public func setAllJoinSettings(_ settings: JoinSettings) {
        joinSettings = Array(repeating: settings, count: joinSettings.count)
    }

    public func setMode(_ mode: JoinMode) { self.mode = mode }
    public func setMetadata(_ metadata: JoinedMetadata) { self.metadata = metadata }

    /// Music-style file name from the (possibly edited) title and track number.
    public var defaultFileName: String { metadata.fileName }

    /// Where each song will start in the joined file, with the current settings.
    public func songMarks() throws -> [SongMark] { try plan().marks }

    /// The cue sheet the current settings would generate.
    public func generatedCueSheet() throws -> String {
        CueSheet.text(try plan().marks, sampleRate: sampleRate)
    }

    // MARK: Planning

    private struct PlannedJoin {
        var endA: Int          // A's audio ends here (all trims applied)
        var startB: Int        // B's audio starts here
        var silenceA: Int
        var silenceB: Int
        var geometry: BridgeGeometry?
    }

    private struct Plan {
        var joins: [PlannedJoin]
        var keep: [Range<Int>]          // copied packets per track (Bridge)
        var marks: [SongMark]
        var totalFrames: Int
        var segments: [EditSegment]     // Exact
    }

    private func plan() throws -> Plan {
        let last = sources.count - 1
        var joins: [PlannedJoin] = []
        for t in 0 ..< last {
            let a = sources[t], b = sources[t + 1], s = joinSettings[t]
            let endA0 = a.frames - max(0, s.trimEndFrames)
            let startB0 = max(0, s.trimStartFrames)
            guard endA0 > 0 else { throw StitchError.trackTooShort(file: a.info.fileName) }
            guard startB0 < b.frames else { throw StitchError.trackTooShort(file: b.info.fileName) }
            var silenceA = 0, silenceB = 0
            if let trim = s.silenceTrim {
                silenceA = try Analysis.silence(in: a, atEnd: true, edge: endA0, trim: trim)
                silenceB = try Analysis.silence(in: b, atEnd: false, edge: startB0, trim: trim)
            }
            var join = PlannedJoin(endA: endA0 - silenceA, startB: startB0 + silenceB, silenceA: silenceA, silenceB: silenceB)
            if mode == .bridge { join.geometry = try BridgeGeometry.layout(a: a, b: b, endA: join.endA, startB: join.startB) }
            joins.append(join)
        }

        var marks: [SongMark] = []
        var pos = 0
        var keep: [Range<Int>] = []
        var segments: [EditSegment] = []
        var packetOffset = 0
        for t in 0 ... last {
            let s = sources[t]
            let mark = { SongMark(title: s.info.displayTitle, artist: s.info.displayArtist, startFrame: $0) }
            switch mode {
            case .bridge:
                let from = t == 0 ? 0 : joins[t - 1].geometry!.firstKeptB
                let to = t == last ? s.packetCount : joins[t].geometry!.firstReplacedA
                guard from < to else { throw StitchError.trackTooShort(file: s.info.fileName) }
                keep.append(from ..< to)
                if t == 0 { marks.append(mark(0)) }
                let audioFrom = t == 0 ? 0 : joins[t - 1].geometry!.resumeB
                let audioTo = t == last ? s.frames : joins[t].geometry!.startA
                pos += audioTo - audioFrom
                if t < last {
                    let g = joins[t].geometry!
                    marks.append(SongMark(title: sources[t + 1].info.displayTitle, artist: sources[t + 1].info.displayArtist,
                                          startFrame: pos + g.aFrames - g.crossfade))
                    pos += g.packets * s.fpp
                }
            case .exact:
                let audioFrom = t == 0 ? 0 : joins[t - 1].startB
                let audioTo = t == last ? s.frames : joins[t].endA
                guard audioFrom < audioTo else { throw StitchError.trackTooShort(file: s.info.fileName) }
                marks.append(mark(pos))
                segments.append(EditSegment(mediaStart: Int64(packetOffset * s.fpp + s.priming + audioFrom), duration: Int64(audioTo - audioFrom)))
                pos += audioTo - audioFrom
                packetOffset += s.packetCount
            }
        }
        return Plan(joins: joins, keep: keep, marks: marks, totalFrames: pos, segments: segments)
    }

    /// The bridge for join `t`, encoded once per geometry.
    private func bridge(_ t: Int, _ g: BridgeGeometry) throws -> [Data] {
        if let (cachedG, packets) = bridgeCache[t], cachedG == g { return packets }
        let packets = try BridgeEncoder.encode(g, a: sources[t], b: sources[t + 1])
        bridgeCache[t] = (g, packets)
        return packets
    }

    // MARK: Reports

    /// What each join will do, with levels and warnings.
    public func reports() throws -> [JoinReport] {
        let p = try plan()
        return try p.joins.enumerated().map { t, j in try report(t, j) }
    }

    private func report(_ t: Int, _ j: PlannedJoin) throws -> JoinReport {
        let a = sources[t], b = sources[t + 1]
        let window = Int(2 * a.sampleRate)
        let before = try Analysis.level(of: a, from: j.endA - window, count: min(window, j.endA))
        let after = try Analysis.level(of: b, from: j.startB, count: min(window, b.frames - j.startB))
        let warnings = try Analysis.warnings(first: a, second: b, endFirst: j.endA, startSecond: j.startB, levelBefore: before, levelAfter: after)
        return JoinReport(index: t, settings: joinSettings[t], silenceCutFromFirst: j.silenceA, silenceCutFromSecond: j.silenceB,
                          totalTrimEnd: a.frames - j.endA, totalTrimStart: j.startB,
                          crossfadeFrames: j.geometry?.crossfade ?? 0, reencodedFrames: (j.geometry?.packets ?? 0) * a.fpp,
                          levelBeforeDB: before, levelAfterDB: after, warnings: warnings)
    }

    // MARK: Export

    /// Writes the joined file. Refuses to replace an existing file unless
    /// `overwrite` is true. Writes to a temporary file first, so a failed
    /// export never leaves a half-written file at `url`.
    @discardableResult
    public func export(to url: URL, overwrite: Bool = false) async throws -> StitchResult {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path), !overwrite { throw StitchError.outputExists(path: url.path) }
        let p = try plan()
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).\(UUID().uuidString).m4a")
        defer { try? fm.removeItem(at: temp) }

        let first = sources[0], lastSource = sources[sources.count - 1]
        let lyrics = metadata.writeCueSheet ? (metadata.cueSheet ?? CueSheet.text(p.marks, sampleRate: first.sampleRate)) : nil
        let chapters = metadata.writeChapters ? p.marks.enumerated().map { i, m in
            Chapter(title: m.title, start: m.startFrame, duration: (i + 1 < p.marks.count ? p.marks[i + 1].startFrame : p.totalFrames) - m.startFrame)
        } : []

        var buffers: [CMSampleBuffer] = []
        switch mode {
        case .bridge:
            for (t, s) in sources.enumerated() {
                buffers += try s.packets(p.keep[t])
                if t < p.joins.count, let g = p.joins[t].geometry {
                    buffers.append(try makeCompressedBuffer(packets: try bridge(t, g), format: first.formatDescription))
                }
            }
            try await M4AWriter.write(to: temp, buffers: buffers, format: first.formatDescription, sampleRate: first.sampleRate,
                                      framesPerPacket: first.fpp, priming: first.priming, remainder: lastSource.remainder,
                                      metadata: metadata.items(lyrics: lyrics), chapters: chapters)
        case .exact:
            for s in sources { buffers += s.buffers }
            try await M4AWriter.write(to: temp, buffers: buffers, format: first.formatDescription, sampleRate: first.sampleRate,
                                      framesPerPacket: first.fpp, priming: 0, remainder: 0,
                                      metadata: metadata.items(lyrics: lyrics), chapters: chapters)
            try writeEditList(temp, p.segments)
        }

        if metadata.writeRadiologikProperties, let rltp = metadata.radiologik {
            do { try rltp.append(to: temp) } catch { throw StitchError.writingFailed(error.localizedDescription) }
        }
        do {
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: temp) } else { try fm.moveItem(at: temp, to: url) }
        } catch {
            throw StitchError.writingFailed(error.localizedDescription)
        }
        let reports = try p.joins.enumerated().map { t, j in try report(t, j) }
        return StitchResult(url: url, mode: mode, frames: p.totalFrames, sampleRate: first.sampleRate, songs: p.marks, joins: reports)
    }

    // MARK: Preview

    /// Decodes about `before` seconds before join `index` and `after`
    /// seconds after it, with the current settings, exactly as exported.
    /// - Parameter ideal: instead, the untouched tracks played back to back
    ///   gaplessly (each decoded on its own, no trims), for A/B comparison.
    public func preview(join index: Int, before: Double, after: Double, ideal: Bool = false) async throws -> PreviewClip {
        let p = try plan()
        let a = sources[index], b = sources[index + 1], j = p.joins[index]
        let sr = a.sampleRate
        if ideal {
            let nA = min(Int(before * sr), a.frames), nB = min(Int(after * sr), b.frames)
            let pa = try a.readPCM(from: a.frames - nA, count: nA)
            let pb = try b.readPCM(from: 0, count: nB)
            return PreviewClip(sampleRate: sr, channels: zip(pa, pb).map { $0 + $1 }, joinFrame: nA)
        }
        switch mode {
        case .exact:
            // Exact mode plays each track's audio back to back
            let nA = min(Int(before * sr), j.endA), nB = min(Int(after * sr), b.frames - j.startB)
            let pa = try a.readPCM(from: j.endA - nA, count: nA)
            let pb = try b.readPCM(from: j.startB, count: nB)
            return PreviewClip(sampleRate: sr, channels: zip(pa, pb).map { $0 + $1 }, joinFrame: nA)
        case .bridge:
            let g = j.geometry!
            let fpp = a.fpp
            // Two extra packets in front warm the decoder up; their output is trimmed.
            let warm = 2
            let wantA = (Int(before * sr) + fpp - 1) / fpp
            let firstA = max(p.keep[index].lowerBound, g.firstReplacedA - wantA - warm)
            let lastB = min(p.keep[index + 1].upperBound, g.firstKeptB + (Int(after * sr) + fpp - 1) / fpp)
            var buffers = try a.packets(firstA ..< g.firstReplacedA)
            buffers.append(try makeCompressedBuffer(packets: try bridge(index, g), format: a.formatDescription))
            buffers += try b.packets(g.firstKeptB ..< lastB)
            let lead = firstA == 0 ? a.priming : min(warm, g.firstReplacedA - firstA) * fpp
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("songstitcher-preview-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await M4AWriter.write(to: temp, buffers: buffers, format: a.formatDescription, sampleRate: sr, framesPerPacket: fpp,
                                      priming: lead, remainder: 0, metadata: [], chapters: [])
            let file = try AVAudioFile(forReading: temp, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
                throw StitchError.writingFailed("preview buffer")
            }
            try file.read(into: pcm)
            let channels = (0 ..< Int(pcm.format.channelCount)).map { Array(UnsafeBufferPointer(start: pcm.floatChannelData![$0], count: Int(pcm.frameLength))) }
            let joinFrame = (g.firstReplacedA - firstA) * fpp - lead + g.aFrames - g.crossfade
            return PreviewClip(sampleRate: sr, channels: channels, joinFrame: joinFrame)
        }
    }
}
