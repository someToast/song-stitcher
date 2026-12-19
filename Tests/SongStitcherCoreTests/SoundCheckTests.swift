import AVFoundation
import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Sound Check")
struct SoundCheckTests {
    // The two test songs' real values (iVolume).
    let sirius = SoundCheck(text: " 00000869 00000869 00001506 00001506 00006B64 0000F3CF 00000000 00000000 0001198B 0000D0FB")!
    let eye = SoundCheck(text: " 0000191B 0000191B 00003EC3 00003EC3 00015F34 00033568 00000000 00000000 000042C2 000042C2")!

    @Test("Parses iTunNORM and gives the gain")
    func parses() {
        #expect(abs(sirius.gainDB - -3.33) < 0.01)
        #expect(abs(eye.gainDB - -8.08) < 0.01)
        #expect(SoundCheck(text: sirius.text) == sirius)
        #expect(SoundCheck(text: "00000869 00000869") == nil)
        #expect(SoundCheck(text: "") == nil)
    }

    @Test("Combines as power weighted by length; peaks and statistics take the largest")
    func combines() throws {
        let c = try #require(SoundCheck.combined([(sirius, frames: 113), (eye, frames: 267)]))
        #expect(c.values[0] == UInt32((Double(0x869) * 113 + Double(0x191B) * 267) / 380 + 0.5))
        #expect(c.values[2] == UInt32((Double(0x1506) * 113 + Double(0x3EC3) * 267) / 380 + 0.5))
        #expect(c.values[5] == 0x33568 && c.values[8] == 0x1198B)
        #expect(abs(c.gainDB - -7.12) < 0.01)
        // Equal values stay put
        #expect(SoundCheck.combined([(eye, frames: 5), (eye, frames: 9)]) == eye)
    }

    @Test("Summary: shifts, spread, and caution for wide spreads or a missing value")
    func summary() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        var tracks = try await StitchSession(urls: Array(album.urls.prefix(2))).tracks
        #expect(!SoundCheckSummary(tracks: tracks).anyPresent)

        tracks[0].metadata.soundCheck = sirius
        var s = SoundCheckSummary(tracks: tracks)
        #expect(s.missing && s.needsCaution && s.combined == nil)

        tracks[1].metadata.soundCheck = eye
        s = SoundCheckSummary(tracks: tracks)
        #expect(abs(s.spreadDB - 4.75) < 0.01)
        #expect(!s.needsCaution)
        let shifts = s.shifts.map { $0! }
        #expect(shifts[0] < 0 && shifts[1] > 0)   // the quiet song comes down, the loud one up

        tracks[1].metadata.soundCheck = SoundCheck(text: " 00003E80 00003E80 00009C40 00009C40 0 0 0 0 0 0")!   // -12 dB
        #expect(SoundCheckSummary(tracks: tracks).needsCaution)
    }

    @Test("Loop gains: one value for the joined file, each track's own for the originals")
    func loopGains() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let urls = Array(album.urls.prefix(2))
        let session = try await StitchSession(urls: urls)
        var tracks = session.tracks
        tracks[0].metadata.soundCheck = sirius
        let partial = SoundCheckSummary(tracks: tracks)
        #expect(partial.playbackGains(join: 0, original: false) == (0, 0))
        #expect(partial.playbackGains(join: 0, original: true) == (sirius.gainDB, 0))

        tracks[1].metadata.soundCheck = eye
        let s = SoundCheckSummary(tracks: tracks)
        let written = try #require(s.combined).gainDB
        #expect(s.playbackGains(join: 0, original: false) == (written, written))
        #expect(s.playbackGains(join: 0, original: true) == (sirius.gainDB, eye.gainDB))
        #expect(s.playbackGains(join: 1, original: true) == (0, 0))   // no such join

        // The change falls exactly at the join.
        let clip = PreviewClip(sampleRate: 44100, channels: [[1, 1, 1, 1], [-1, -1, -1, -1]], joinFrame: 2)
        let out = clip.applyingGains(before: -20, after: -40)
        #expect(zip(out.channels[0], [0.1, 0.1, 0.01, 0.01] as [Float]).allSatisfy { abs($0 - $1) < 1e-6 })
        #expect(zip(out.channels[1], [-0.1, -0.1, -0.01, -0.01] as [Float]).allSatisfy { abs($0 - $1) < 1e-6 })
        #expect(clip.applyingGains(before: 0, after: 0).channels == clip.channels)
    }

    @Test("Export writes the combined value, and the option turns it off")
    func export() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        var meta = await session.metadata
        #expect(meta.soundCheck.combined == nil)
        meta.soundCheck.combined = eye
        await session.setMetadata(meta)
        let out = dir.appendingPathComponent("sc.m4a")
        try await session.export(to: out)
        let back = try await StitchSession(urls: [out, album.urls[0]]).tracks[0].soundCheck
        #expect(back == eye)

        meta.writeSoundCheck = false
        await session.setMetadata(meta)
        let off = dir.appendingPathComponent("off.m4a")
        try await session.export(to: off)
        #expect(try await StitchSession(urls: [off, album.urls[0]]).tracks[0].soundCheck == nil)
    }
}

/// Checks the estimate against iVolume on real joins in Spike/SoundCheckPairs
/// (local files; skipped when absent).
@Suite("Sound Check vs iVolume")
struct SoundCheckIVolumeTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Spike")
    // first, second, the iVolume-processed join (or iVolume's gain in dB)
    static let pairs: [(String, String, String?, Double?)] = [
        ("SoundCheckPairs/05 Cinema.m4a", "SoundCheckPairs/06 Leave It.m4a", "SoundCheckPairs/10 Cinema _ Leave It.m4a", nil),
        ("SoundCheckPairs/01 Intro.m4a", "SoundCheckPairs/02 3 Strange Days.m4a", "SoundCheckPairs/12 Intro _ 3 Strange Days.m4a", nil),
        ("SoundCheckPairs/01 Some Nights (Intro).m4a", "SoundCheckPairs/02 Some Nights.m4a", "SoundCheckPairs/12 Some Nights (Intro) _ Some Nights.m4a", nil),
        ("SoundCheckPairs/01 Intro 2.m4a", "SoundCheckPairs/1-02 Noisewater Overture.m4a", "SoundCheckPairs/13 Intro _ Noisewater Overture.m4a", nil),
        ("SoundCheckPairs/08 Moonlight On Mt. Hood.m4a", "SoundCheckPairs/09 Goodnight.m4a", "SoundCheckPairs/14 Moonlight On Mt. Hood _ Goodnight.m4a", nil),
        ("SoundCheckPairs/13 I Should Go.m4a", "SoundCheckPairs/14 Thinking of You.m4a", "SoundCheckPairs/18 I Should Go _ Thinking of You.m4a", nil),
        ("SoundCheckPairs/05 Ballet For A Rainy Day.m4a", "SoundCheckPairs/06 1000 Umbrellas.m4a", "SoundCheckPairs/15 Ballet For A Rainy Day _ 1000 Umbrellas.m4a", nil),
        ("MusicTestFiles/01 Sirius (instrumental).m4a", "MusicTestFiles/02 Eye in the Sky.m4a", nil, -7.7),
    ]

    @Test("Within 0.15 dB of iVolume on every pair", .enabled(if: FileManager.default.fileExists(atPath: root.appendingPathComponent("SoundCheckPairs").path)))
    func matchesIVolume() async throws {
        try await withThrowingTaskGroup(of: (String, Double, Double, Double).self) { group in
            for (a, b, joined, given) in Self.pairs {
                group.addTask {
                    let urls = [a, b].map { Self.root.appendingPathComponent($0) }
                    var tracks: [TrackInfo] = []
                    for u in urls { tracks.append(try await LoadedTrack.load(u).info) }
                    var loudness: [Loudness] = []
                    for u in urls { loudness.append(try await Loudness.measure(u)) }
                    var summary = SoundCheckSummary(tracks: tracks)
                    let before = try #require(summary.combined).gainDB
                    summary.refine(with: loudness)
                    #expect(summary.measured)
                    var expected = given ?? 0
                    if let joined {
                        let sc = try await LoadedTrack.load(Self.root.appendingPathComponent(joined)).info.soundCheck
                        expected = try #require(sc).gainDB
                    }
                    return (b, expected, before, try #require(summary.combined).gainDB)
                }
            }
            for try await (name, expected, before, after) in group {
                print(String(format: "SC %@: iVolume %.2f, tag average %.2f (%+.2f), measured %.2f (%+.2f)", name, expected, before, before - expected, after, after - expected))
                #expect(abs(after - expected) < 0.15, "\(name)")
            }
        }
    }
}
