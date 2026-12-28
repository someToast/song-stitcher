import AVFoundation
import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Joining")
struct JoinTests {
    @Test("Loading reads the gapless info Apple's encoder wrote")
    func loadsGaplessInfo() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        #expect(session.tracks.map(\.frames) == [190_556, 179_445, 159_199])
        #expect(session.tracks.allSatisfy { $0.priming == 2112 })
    }

    @Test("Bridge mode: exact length and alignment through AVAudioFile, no clicks")
    func bridgeIsSeamless() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        let out = dir.appendingPathComponent("joined.m4a")
        let result = try await session.export(to: out)
        let decoded = try Decode.audioFile(out)

        let crossfades = result.joins.map(\.crossfadeFrames)
        #expect(decoded[0].count == result.frames)
        #expect(result.frames == 529_200 - crossfades.reduce(0, +))

        // Each part sits exactly where expected: shifted by the crossfades before it
        let bounds = [0] + album.cuts + [529_200]
        var shift = 0
        for part in 0 ..< 3 {
            if part > 0 { shift += crossfades[part - 1] }
            let mid = (bounds[part] + bounds[part + 1]) / 2
            let err = Measure.rmsError(decoded, from: mid - shift - 2000, album.reference, from: mid - 2000, count: 4000)
            #expect(err < 0.002, "part \(part + 1) misaligned (rms \(err))")
        }
        // Song marks fall on the joins, and the joins are smooth
        #expect(result.songs.map(\.startFrame) == [0, 190_556 - crossfades[0], 370_001 - crossfades[0] - crossfades[1]])
        for mark in result.songs.dropFirst() {
            let d = Measure.discontinuity(decoded, at: mark.startFrame)
            #expect(d < 3, "join at \(mark.startFrame) isn't smooth (ratio \(d))")
        }
        // Only the bridges are re-encoded
        #expect(result.joins.allSatisfy { $0.reencodedFrames <= 8 * 1024 })
    }

    @Test("An iTunes purchase record isn't copied into the joined file", arguments: [JoinMode.bridge, .exact])
    func dropsPurchaseRecord(mode: JoinMode) async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        // Give the first song a "pinf" atom, as iTunes Store files have
        let source = try await SourceTrack.load(album.urls[0])
        var size = 0
        let cookie = CMAudioFormatDescriptionGetMagicCookie(source.formatDescription, sizeOut: &size)
        let atoms = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["pinf": Data(repeating: 7, count: 64)]] as CFDictionary
        var purchased: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: CMAudioFormatDescriptionGetStreamBasicDescription(source.formatDescription)!,
                                       layoutSize: 0, layout: nil, magicCookieSize: size, magicCookie: cookie, extensions: atoms,
                                       formatDescriptionOut: &purchased)
        let bought = dir.appendingPathComponent("bought.m4a")
        try await M4AWriter.write(to: bought, buffers: source.buffers, format: try #require(purchased), sampleRate: source.sampleRate,
                                  framesPerPacket: source.fpp, priming: source.priming, remainder: source.remainder, metadata: [])
        #expect(try Data(contentsOf: bought).range(of: Data("pinf".utf8)) != nil)

        let out = dir.appendingPathComponent("joined.m4a")
        let session = try await StitchSession(urls: [bought, album.urls[1]])
        await session.setMode(mode)
        try await session.export(to: out)
        #expect(try Data(contentsOf: out).range(of: Data("pinf".utf8)) == nil)
    }

    @Test("Bridge mode copies every other packet byte for byte")
    func bridgeCopiesPackets() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let out = dir.appendingPathComponent("joined.m4a")
        try await StitchSession(urls: album.urls).export(to: out)

        let joined = try await SourceTrack.load(out)
        let first = try await SourceTrack.load(album.urls[0])
        let last = try await SourceTrack.load(album.urls[2])
        let outPackets = try joined.packets(0 ..< joined.packetCount).flatMap(packetBytes)
        let headCount = first.packetCount - 4
        let tailCount = last.packetCount - 8
        #expect(Array(outPackets.prefix(headCount)) == (try first.packets(0 ..< headCount).flatMap(packetBytes)))
        #expect(Array(outPackets.suffix(tailCount)) == (try last.packets(last.packetCount - tailCount ..< last.packetCount).flatMap(packetBytes)))
    }

    @Test("Bridge mode plays the same through AVFoundation and AVAudioFile")
    func bridgeDecodersAgree() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let out = dir.appendingPathComponent("joined.m4a")
        try await StitchSession(urls: album.urls).export(to: out)
        let a = try Decode.audioFile(out)
        let b = try await Decode.avFoundation(out)
        #expect(a[0].count == b[0].count)
        let maxDiff = zip(a[0], b[0]).map { abs($0 - $1) }.max() ?? 1
        #expect(maxDiff < 1e-4)
    }

    @Test("Exact mode is sample-accurate in AVFoundation and fully lossless")
    func exactMode() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        await session.setMode(.exact)
        let out = dir.appendingPathComponent("exact.m4a")
        let result = try await session.export(to: out)
        let decoded = try await Decode.avFoundation(out)
        #expect(result.frames == 529_200)
        #expect(decoded[0].count == 529_200)
        // Mid-track: plain coding error. At the joins: the separately encoded
        // tracks' own edges (the same as playing them gaplessly).
        for (c, limit) in [(95_000, 0.001), (190_556, 0.006), (280_000, 0.001), (370_001, 0.006), (450_000, 0.001)] {
            let err = Measure.rmsError(decoded, from: c - 1000, album.reference, from: c - 1000, count: 2000)
            #expect(err < limit, "misaligned at \(c) (rms \(err))")
        }
        #expect(result.songs.map(\.startFrame) == [0, 190_556, 370_001])
    }

    @Test("Manual trims remove exactly the requested frames")
    func manualTrims() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        await session.setJoinSettings(JoinSettings(trimEndFrames: 1000, trimStartFrames: 500), at: 0)
        let out = dir.appendingPathComponent("trimmed.m4a")
        let result = try await session.export(to: out)
        let decoded = try Decode.audioFile(out)
        let xf = result.joins.map(\.crossfadeFrames)
        #expect(result.joins[0].totalTrimEnd == 1000 && result.joins[0].totalTrimStart == 500)
        #expect(decoded[0].count == 529_200 - 1500 - xf.reduce(0, +))
        // Part 2 now starts 1500 + crossfade frames earlier
        let shift = 1500 + xf[0]
        let err = Measure.rmsError(decoded, from: 280_000 - shift, album.reference, from: 280_000, count: 2000)
        #expect(err < 0.002)
    }

    @Test("A track too short to bridge is reported, not mangled")
    func tooShort() async throws {
        let dir = try Fixture.folder()
        let ref = Fixture.chirp(frames: 200_000)
        let a = dir.appendingPathComponent("a.m4a"), b = dir.appendingPathComponent("b.m4a")
        try Fixture.encode(Fixture.slice(ref, 0 ..< 3000), to: a)
        try Fixture.encode(Fixture.slice(ref, 3000 ..< 200_000), to: b)
        let session = try await StitchSession(urls: [a, b])
        await #expect(throws: StitchError.trackTooShort(file: "a.m4a")) {
            try await session.export(to: dir.appendingPathComponent("x.m4a"))
        }
    }

    @Test("Tracks with different sample rates are rejected")
    func incompatible() async throws {
        let dir = try Fixture.folder()
        let a = dir.appendingPathComponent("a.m4a"), b = dir.appendingPathComponent("b.m4a")
        try Fixture.encode(Fixture.chirp(frames: 50_000), to: a)
        try Fixture.encode(Fixture.chirp(frames: 50_000), to: b, sampleRate: 48_000)
        await #expect(throws: StitchError.self) { _ = try await StitchSession(urls: [a, b]) }
        do { _ = try await StitchSession(urls: [a, b]) } catch let e as StitchError {
            guard case let .incompatible(file, reason) = e else { Issue.record("wrong error \(e)"); return }
            #expect(file == "b.m4a")
            #expect(reason.contains("48000 Hz"))
        }
    }

    @Test("Existing files are only replaced when asked")
    func overwrite() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        let out = dir.appendingPathComponent("joined.m4a")
        try await session.export(to: out)
        await #expect(throws: StitchError.outputExists(path: out.path)) { try await session.export(to: out) }
        try await session.export(to: out, overwrite: true)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty)
    }

    @Test("Ideal preview is the untouched tracks back to back")
    func idealPreview() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        await session.setJoinSettings(JoinSettings(trimEndFrames: 3000), at: 0)
        let clip = try await session.preview(join: 0, before: 0.5, after: 0.5, ideal: true)
        #expect(clip.joinFrame == 22050)
        let err = Measure.rmsError([clip.channels[0]], from: 0, album.reference, from: 190_556 - 22050, count: 44100)
        #expect(err < 0.006)
    }

    @Test("Preview plays exactly what the export contains")
    func previewMatchesExport() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        await session.setJoinSettings(JoinSettings(trimEndFrames: 2000), at: 1)
        let out = dir.appendingPathComponent("joined.m4a")
        let result = try await session.export(to: out)
        let decoded = try Decode.audioFile(out)
        for join in 0 ..< 2 {
            let clip = try await session.preview(join: join, before: 1, after: 1)
            #expect(clip.frameCount > 80_000)
            let offset = result.songs[join + 1].startFrame - clip.joinFrame
            let maxDiff = (0 ..< clip.frameCount).map { abs(clip.channels[0][$0] - decoded[0][offset + $0]) }.max() ?? 1
            #expect(maxDiff < 1e-4, "preview of join \(join + 1) differs from the export (\(maxDiff))")
        }
    }
}
