import Foundation
import SongStitcherCore

// stitch: joins AAC (.m4a) tracks into one file. Successor to aac_join.

let usage = """
Usage: stitch [options] <in1.m4a> <in2.m4a> [more.m4a ...]
       stitch inspect <file.m4a> [...]

Joins tracks in the order given. By default each join is Bridge mode: about
0.14 s at the join is re-encoded so it plays seamlessly everywhere, including
Radiologik; everything else is copied untouched.

Options:
  -o, --output PATH        Output file (default: "<Title 1> - <Title 2>.m4a" here)
  --mode bridge|exact      exact = fully lossless edit list (Music/Quick Look only)
  --trim-silence [N]       Cut silence at every join, or only join N (1 = between tracks 1 and 2)
  --silence-threshold DB   Silence level (default -60)
  --silence-margin MS      Silence kept next to the sound (default 10)
  --trim-end [N=]MS        Remove MS milliseconds from the end of the first track at each join (or join N)
  --trim-start [N=]MS      Remove MS milliseconds from the start of the second track at each join (or join N)
  --title TEXT             Title (default: "Title 1 / Title 2")
  --artist TEXT            Artist (default: distinct artists joined with " & ")
  --no-cue                 Don't write the cue sheet into Lyrics
  --no-chapters            Don't write chapter markers
  --no-radiologik          Don't carry Radiologik track properties (overlap, trims, fades)
  --no-sound-check         Don't write Sound Check (the tracks' iTunNORM averaged by length)
  --overwrite              Replace the output file if it exists
  --report                 Show what each join will do, without writing anything
"""

struct Options {
    var inputs: [URL] = []
    var output: URL?
    var mode = JoinMode.bridge
    var silenceJoins: Set<Int>? = nil       // nil = none; empty = all
    var silence = SilenceTrim()
    var trimEnd: [Int?: Double] = [:]       // nil key = every join
    var trimStart: [Int?: Double] = [:]
    var title: String?
    var artist: String?
    var cue = true
    var chapters = true
    var radiologik = true
    var soundCheck = true
    var overwrite = false
    var reportOnly = false
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("stitch: \(message)\n".utf8))
    exit(2)
}

func parse(_ args: [String]) -> Options {
    var o = Options()
    var i = 0
    func value(_ flag: String) -> String {
        i += 1
        guard i < args.count else { fail("\(flag) needs a value") }
        return args[i]
    }
    func joinValue(_ flag: String) -> (Int?, Double) {
        let v = value(flag)
        let parts = v.split(separator: "=")
        if parts.count == 2, let n = Int(parts[0]), let ms = Double(parts[1]), n >= 1 { return (n - 1, ms) }
        if let ms = Double(v) { return (nil, ms) }
        fail("\(flag) expects MS or N=MS, got \(v)")
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "-o", "--output": o.output = URL(fileURLWithPath: value(a))
        case "--mode":
            guard let m = JoinMode(rawValue: value(a)) else { fail("--mode must be bridge or exact") }
            o.mode = m
        case "--trim-silence":
            if i + 1 < args.count, let n = Int(args[i + 1]), n >= 1 {
                i += 1
                o.silenceJoins = (o.silenceJoins ?? []).union([n - 1])
            } else {
                o.silenceJoins = []
            }
        case "--silence-threshold":
            guard let v = Double(value(a)) else { fail("--silence-threshold needs a number of dB") }
            o.silence.thresholdDB = v
        case "--silence-margin":
            guard let v = Double(value(a)) else { fail("--silence-margin needs a number of ms") }
            o.silence.marginMS = v
        case "--trim-end": let (n, ms) = joinValue(a); o.trimEnd[n] = ms
        case "--trim-start": let (n, ms) = joinValue(a); o.trimStart[n] = ms
        case "--title": o.title = value(a)
        case "--artist": o.artist = value(a)
        case "--no-cue": o.cue = false
        case "--no-chapters": o.chapters = false
        case "--no-radiologik": o.radiologik = false
        case "--no-sound-check": o.soundCheck = false
        case "--overwrite": o.overwrite = true
        case "--report": o.reportOnly = true
        case "-h", "--help": print(usage); exit(0)
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)\n\n\(usage)") }
            o.inputs.append(URL(fileURLWithPath: a))
        }
        i += 1
    }
    return o
}

func ms(_ frames: Int, _ sr: Double) -> String { String(format: "%.1f ms", Double(frames) / sr * 1000) }

func describe(_ w: JoinWarning) -> String {
    switch w {
    case let .loudnessStep(db): return String(format: "the second track is %.1f dB %@ than the end of the first", abs(db), db > 0 ? "louder" : "quieter")
    case .firstEndsAbruptly: return "the first track ends at full level (it probably runs on into the next track)"
    case let .secondStartsWithSilence(ms): return "the second track starts with \(Int(ms)) ms of silence (try --trim-silence)"
    }
}

func printReports(_ reports: [JoinReport], tracks: [TrackInfo], sampleRate sr: Double) {
    for r in reports {
        print("Join \(r.index + 1): \(tracks[r.index].displayTitle) → \(tracks[r.index + 1].displayTitle)")
        if r.totalTrimEnd > 0 || r.totalTrimStart > 0 {
            print("  trimmed: \(ms(r.totalTrimEnd, sr)) from the end of the first (silence \(ms(r.silenceCutFromFirst, sr))), \(ms(r.totalTrimStart, sr)) from the start of the second (silence \(ms(r.silenceCutFromSecond, sr)))")
        }
        if r.reencodedFrames > 0 { print("  bridge: \(ms(r.reencodedFrames, sr)) re-encoded, \(ms(r.crossfadeFrames, sr)) crossfade") }
        print(String(format: "  level: %.1f dBFS before, %.1f dBFS after", r.levelBeforeDB, r.levelAfterDB))
        for w in r.warnings { print("  note: \(describe(w))") }
    }
}

func run() async throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.first == "inspect" {
        args.removeFirst()
        guard !args.isEmpty else { fail("inspect needs a file") }
        for path in args {
            let s = try await StitchSession(urls: [URL(fileURLWithPath: path), URL(fileURLWithPath: path)])
            let t = s.tracks[0]
            print("\(t.fileName): \(t.displayTitle) — \(t.metadata.artist ?? "?")")
            print(String(format: "  %@, %.0f kbps, %.3f s (%d frames + %d lead-in + %d padding), artwork: %@",
                         t.format.description, t.bitRate / 1000, t.duration, t.frames, t.priming, t.remainder, t.metadata.hasArtwork ? "yes" : "no"))
        }
        return
    }
    let o = parse(args)
    guard o.inputs.count >= 2 else { print(usage); exit(2) }

    let session = try await StitchSession(urls: o.inputs)
    await session.setMode(o.mode)
    let sr = session.sampleRate
    let joins = await session.joinSettings.count
    for t in 0 ..< joins {
        var s = JoinSettings()
        if let ms = o.trimEnd[t] ?? o.trimEnd[nil] { s.trimEndFrames = Int(ms / 1000 * sr) }
        if let ms = o.trimStart[t] ?? o.trimStart[nil] { s.trimStartFrames = Int(ms / 1000 * sr) }
        if let set = o.silenceJoins, set.isEmpty || set.contains(t) { s.silenceTrim = o.silence }
        await session.setJoinSettings(s, at: t)
    }
    var meta = await session.metadata
    if let title = o.title { meta.title = title }
    if let artist = o.artist { meta.artist = artist }
    meta.writeCueSheet = o.cue
    meta.writeChapters = o.chapters
    meta.writeRadiologikProperties = o.radiologik
    meta.writeSoundCheck = o.soundCheck
    if o.soundCheck, meta.soundCheck.combined != nil, !o.reportOnly {
        var measured: [Loudness] = []
        for t in session.tracks { measured.append(try await Loudness.measure(t.url)) }
        meta.soundCheck.refine(with: measured)
    }
    await session.setMetadata(meta)

    let tracks = session.tracks
    if o.reportOnly {
        printReports(try await session.reports(), tracks: tracks, sampleRate: sr)
        return
    }
    let defaultName = await session.defaultFileName
    let output = o.output ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(defaultName)
    let result = try await session.export(to: output, overwrite: o.overwrite)
    printReports(result.joins, tracks: tracks, sampleRate: sr)
    if o.radiologik, let r = meta.radiologik {
        let t = { (f: RadiologikProperties.Field) in String(format: "%.1f", r.seconds(f) ?? 0) }
        print("Radiologik properties: ramp \(t(.ramp)), start trim \(t(.startTrim)), fade in \(t(.fadeIn)) (from track 1); overlap \(t(.overlap)), end trim \(t(.endTrim)), fade out \(t(.fadeOut)) (from the last track).")
        if meta.dropsTrackPrep {
            print("Radiologik's Track Prep loudness isn't carried over. Run Track Prep on the exported file if you use it.")
        }
    }
    let sc = meta.soundCheck
    if o.soundCheck, sc.anyPresent {
        let each = sc.trackGains.map { $0.map { String(format: "%+.1f", $0) } ?? "none" }.joined(separator: ", ")
        if let c = sc.combined {
            print(String(format: "Sound Check: %+.1f dB%@ (tracks: %@ dB; spread %.1f dB)%@", c.gainDB, sc.measured ? " measured" : "", each, sc.spreadDB,
                         sc.needsCaution ? " ⚠ wide spread: the quieter song will play noticeably quieter than on its own" : ""))
        } else {
            print("Sound Check: not written, because a track has none (tracks: \(each)). Run iVolume on the joined file.")
        }
    }
    print(String(format: "Wrote %@ (%@ mode): %.3f s, %d songs, %.3f%% re-encoded",
                 result.url.lastPathComponent, result.mode.rawValue, result.duration, result.songs.count, result.reencodedFraction * 100))
}

do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("stitch: \((error as? LocalizedError)?.errorDescription ?? "\(error)")\n".utf8))
    exit(1)
}
