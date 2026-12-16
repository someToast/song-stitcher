import AVFoundation
import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Tag fields")
struct TagFieldTests {
    /// Two tracks tagged with `common` on both and `first` / `second` on each.
    func tracks(common: [AVMetadataItem], first: [AVMetadataItem] = [], second: [AVMetadataItem] = []) async throws -> (URL, [URL]) {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let a = try await Fixture.tag(album.urls[0], common + first)
        let b = try await Fixture.tag(album.urls[1], common + second)
        return (dir, [a, b])
    }

    func written(_ meta: JoinedMetadata, urls: [URL], in dir: URL) async throws -> TrackMetadata {
        let session = try await StitchSession(urls: urls)
        await session.setMetadata(meta)
        let out = dir.appendingPathComponent("out-\(UUID().uuidString).m4a")
        try await session.export(to: out)
        return try await StitchSession(urls: [out, urls[0]]).tracks[0].metadata
    }

    @Test("Album tags come from track 1; song tags only when every song agrees")
    func sources() async throws {
        let (_, urls) = try await tracks(
            common: [Fixture.item("itsk/tmpo", NSNumber(value: 120), dataType: Tag.int16),
                     Fixture.item(Tag.genreNumber, NSNumber(value: 18), dataType: Tag.int16)],
            first: [Fixture.item("itsk/%A9day", "1992" as NSString), Fixture.item("itsk/%A9cmt", "one" as NSString)],
            second: [Fixture.item("itsk/%A9day", "2001" as NSString), Fixture.item("itsk/%A9cmt", "two" as NSString)])
        let meta = await (try StitchSession(urls: urls)).metadata
        #expect(meta.value(.year) == .text("1992"))
        #expect(meta.value(.bpm) == .number(120))
        #expect(meta.value(.comments) == nil)
        #expect(meta.value(.genre) == .text("Rock"))   // gnre 18 = index 17
    }

    @Test("BPM is kept when the songs are within 1 of each other, from the longest")
    func bpm() async throws {
        let dir = try Fixture.folder()
        let infos = await (try StitchSession(urls: Fixture.album(in: dir).urls)).tracks
        func merged(_ songs: [(bpm: Int?, frames: Int)]) -> TagValue? {
            JoinedMetadata(merging: songs.enumerated().map { i, s in
                var t = infos[i]
                t.frames = s.frames
                t.metadata.carried.set(.bpm, s.bpm.map(TagValue.number))
                return t
            }).value(.bpm)
        }
        #expect(merged([(120, 10), (120, 20)]) == .number(120))
        #expect(merged([(120, 10), (121, 20)]) == .number(121))
        #expect(merged([(120, 20), (121, 10)]) == .number(120))
        #expect(merged([(120, 10), (122, 20)]) == nil)
        #expect(merged([(120, 10), (121, 20), (122, 30)]) == nil)   // 2 apart overall
        #expect(merged([(120, 10), (nil, 20)]) == nil)
        #expect(merged([(nil, 10), (120, 20)]) == nil)
        #expect(merged([(70, 10), (140, 20)]) == nil)
    }

    @Test("Every kind of field is written and read back")
    func roundTrip() async throws {
        let (dir, urls) = try await tracks(common: [])
        var meta = await (try StitchSession(urls: urls)).metadata
        let values: [TagField: TagValue] = [
            .album: .text("Album X"), .year: .text("1999-05-01"), .genre: .text("Jazz"), .grouping: .text("G"),
            .comments: .text("Hello"), .bpm: .number(98), .discNumber: .pair(2, 3), .movement: .pair(4, 5),
            .compilation: .flag(true), .gaplessAlbum: .flag(true), .showWorkMovement: .flag(true),
            .work: .text("Symphony"), .movementName: .text("Allegro"), .sortTitle: .text("Title, A"),
            .sortAlbum: .text("Album, X"), .sortComposer: .text("Composer, A"), .sortShow: .text("Show"),
            .description: .text("Desc"), .composer: .text("Writer"), .title: .text("Joined"), .trackNumber: .number(12),
        ]
        for (f, v) in values { meta.setValue(f, v) }
        meta.shownFields = Set(values.keys)
        let back = try await written(meta, urls: urls, in: dir)
        for (f, v) in values {
            #expect(back.value(f) == (f == .trackNumber ? .number(12) : v), "\(f)")
        }
    }

    @Test("Added fields are written only when shown; the earlier ones always")
    func shown() async throws {
        let (dir, urls) = try await tracks(common: [])
        var meta = await (try StitchSession(urls: urls)).metadata
        meta.setValue(.comments, .text("Hidden"))
        meta.setValue(.year, .text("1980"))
        meta.shownFields = []
        let back = try await written(meta, urls: urls, in: dir)
        #expect(back.value(.comments) == nil)
        #expect(back.value(.year) == .text("1980"))
    }

    @Test("Empty values remove tags")
    func removes() async throws {
        var tags: [MetadataValue] = []
        tags.set(.compilation, .flag(true))
        tags.set(.bpm, .number(100))
        tags.set(.discNumber, .pair(1, 2))
        #expect(tags.count == 3)
        tags.set(.compilation, .flag(false))
        tags.set(.bpm, .number(0))
        tags.set(.discNumber, .pair(0, 0))
        tags.set(.grouping, .text("  "))
        #expect(tags.isEmpty)
    }
}
