import AVFoundation
import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Radiologik track properties")
struct RadiologikTests {
    func appendBlock(_ text: String, to url: URL) throws {
        let props = try #require(RadiologikProperties(text: text))
        try props.append(to: url)
    }

    @Test("Parses the block DJ wrote")
    func parses() throws {
        let p = try #require(RadiologikProperties(text: "RLTP=12|23|34|11|22|17|test|/0|||"))
        #expect(p.seconds(.ramp) == 1.2)
        #expect(p.seconds(.startTrim) == 2.3)
        #expect(p.seconds(.endTrim) == 3.4)
        #expect(p.seconds(.fadeOut) == 1.1)
        #expect(p.seconds(.overlap) == 2.2)
        #expect(p.seconds(.fadeIn) == 1.7)
        #expect(p[.hint] == "test")
        #expect(p.text == "RLTP=12|23|34|11|22|17|test|/0|||")
        #expect(RadiologikProperties(text: "nope") == nil)
    }

    @Test("Joined: start of the first song, end of the last, no Track Prep data")
    func joins() throws {
        let a = RadiologikProperties(text: "RLTP=5|10|0|0|3|5|abrupt|/0|180:10:60:36:20:-24||")
        let b = RadiologikProperties(text: "RLTP=20|30|40|50|60|70|fades|/1|180:10:60:36:20:-12||")
        let j = try #require(RadiologikProperties.joined(first: a, last: b))
        #expect(j.text == "RLTP=5|10|40|50|60|5|fades|/0|||")
        #expect(RadiologikProperties.joined(first: nil, last: nil) == nil)
        #expect(try #require(RadiologikProperties.joined(first: nil, last: b)).text == "RLTP=||40|50|60||fades||||")
    }

    @Test("Track Prep results are told apart from its settings alone")
    func trackPrepResults() throws {
        func has(_ text: String) throws -> Bool { try #require(RadiologikProperties(text: text)).hasTrackPrepResults }
        #expect(try has("RLTP=|11|||29|5|||180:10:60:36:20::0:-2:-2:[-2]:-2:-2:-2:-2:-24:[-2]||"))
        #expect(try !has("RLTP=||||50||||180:10:60:36:20|"))
        #expect(try !has("RLTP=0|10|0|0|3|5||/0||"))
    }

    @Test("A long hint is shortened to fit 256 bytes")
    func longHint() {
        var p = RadiologikProperties(fields: Array(repeating: "", count: 11))
        p[.hint] = String(repeating: "x", count: 400)
        let block = p.block()
        #expect(block.count == 256)
        #expect(block.last == 0)
    }

    @Test("Export appends the block; audio and tags still read normally")
    func export() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        try appendBlock("RLTP=5|10|0|0|3|5||/0|180:10:60:36:20:-24||", to: album.urls[0])
        try appendBlock("RLTP=||||50||||180:10:60:36:20|", to: album.urls[2])
        let session = try await StitchSession(urls: album.urls)
        #expect(session.tracks[0].radiologik?.seconds(.ramp) == 0.5)
        #expect(session.tracks[1].radiologik == nil)
        #expect(await session.metadata.dropsTrackPrep)

        let out = dir.appendingPathComponent("joined.m4a")
        let result = try await session.export(to: out)
        let written = try #require(try RadiologikProperties.read(from: out))
        #expect(written.text == "RLTP=5|10|||50|5||/0|||")
        #expect(try Decode.audioFile(out)[0].count == result.frames)
        // Tags end with padding, so readers that run the last tag to the end
        // of the file don't pick up the block; tags still read correctly
        let bytes = try Data(contentsOf: out)
        let freeAt = bytes.count - 256 - RadiologikProperties.paddingSize
        #expect(bytes[freeAt + 4 ..< freeAt + 8] == Data("free".utf8))
        let tags = try await AVURLAsset(url: out).load(.metadata)
        #expect(tags.count > 0)
        for item in tags { #expect((try? await item.load(.stringValue))?.contains("RLTP") != true) }

        // The joined file can itself be joined again
        let again = try await StitchSession(urls: [out, album.urls[2]])
        #expect(again.tracks[0].radiologik == written)
    }

    @Test("The option turns it off, and files without properties get none")
    func optional() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let plain = dir.appendingPathComponent("plain.m4a")
        try await StitchSession(urls: album.urls).export(to: plain)
        #expect(try RadiologikProperties.read(from: plain) == nil)

        try appendBlock("RLTP=||||50||||", to: album.urls[2])
        let session = try await StitchSession(urls: album.urls)
        var meta = await session.metadata
        meta.writeRadiologikProperties = false
        await session.setMetadata(meta)
        let off = dir.appendingPathComponent("off.m4a")
        try await session.export(to: off)
        #expect(try RadiologikProperties.read(from: off) == nil)
    }
}
