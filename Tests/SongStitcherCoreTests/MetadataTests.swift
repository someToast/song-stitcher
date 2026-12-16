import AVFoundation
import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Tags, cue sheet and chapters")
struct MetadataTests {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    func taggedAlbum(in dir: URL) async throws -> [URL] {
        let album = try Fixture.album(in: dir)
        func common(_ title: String, _ artist: String, _ composer: String, track: Int) -> [AVMetadataItem] {
            [
                Fixture.item(Tag.title, title as NSString),
                Fixture.item(Tag.artist, artist as NSString),
                Fixture.item(Tag.composer, composer as NSString),
                Fixture.item(Tag.album, "Test Album" as NSString),
                Fixture.item(Tag.albumArtist, "The Band" as NSString),
                Fixture.item("itsk/%A9day", "1981" as NSString),
                Fixture.item("itsk/%A9cmt", "Adjusted by iVolume" as NSString),
                Fixture.item("itsk/%A9lyr", "la la la" as NSString),
                Fixture.item("itlk/com.apple.iTunes.iTunNORM", " 00000869 00000869 00001506 00001506" as NSString),
                Fixture.item("itlk/com.apple.iTunes.initialkey", "10B" as NSString),
                Fixture.item(Tag.coverArt, Self.png as NSData, dataType: kCMMetadataBaseDataType_PNG as String),
            ]
        }
        return [
            try await Fixture.tag(album.urls[0], common("First Song", "Artist A", "Writer 1", track: 1)),
            try await Fixture.tag(album.urls[1], common("Second Song", "Artist A", "Writer 2", track: 2)),
            try await Fixture.tag(album.urls[2], common("Third: Song/Part", "Artist B", "Writer 2", track: 3)),
        ]
    }

    func tags(_ url: URL) async throws -> [String: AVMetadataItem] {
        var out: [String: AVMetadataItem] = [:]
        for item in try await AVURLAsset(url: url).load(.metadata) {
            if let id = item.identifier?.rawValue { out[id] = item }
        }
        return out
    }

    /// Chapters in whatever language the file declares (ours: undetermined).
    func chapterGroups(_ url: URL) async throws -> [AVTimedMetadataGroup] {
        let asset = AVURLAsset(url: url)
        guard let locale = try await asset.load(.availableChapterLocales).first else { return [] }
        return try await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [])
    }

    @Test("Titles, artists and composers merge; album tags come from track 1")
    func merging() async throws {
        let dir = try Fixture.folder()
        let urls = try await taggedAlbum(in: dir)
        let session = try await StitchSession(urls: urls)
        let meta = await session.metadata
        #expect(meta.title == "First Song / Second Song / Third: Song/Part")
        #expect(meta.artist == "Artist A & Artist B")
        #expect(meta.composer == "Writer 1 & Writer 2")
        #expect(meta.album == "Test Album")
        #expect(meta.hasArtwork)
        #expect(await session.defaultFileName == "First Song _ Second Song _ Third_ Song_Part.m4a")
    }

    @Test("Per-song and leveling tags are not copied; the cue sheet replaces lyrics")
    func writtenTags() async throws {
        let dir = try Fixture.folder()
        let urls = try await taggedAlbum(in: dir)
        let session = try await StitchSession(urls: urls)
        let out = dir.appendingPathComponent("joined.m4a")
        let result = try await session.export(to: out)
        let t = try await tags(out)

        #expect(try await t[Tag.title]?.load(.stringValue) == "First Song / Second Song / Third: Song/Part")
        #expect(try await t[Tag.album]?.load(.stringValue) == "Test Album")
        #expect(try await t[Tag.albumArtist]?.load(.stringValue) == "The Band")
        #expect(try await t[Tag.coverArt]?.load(.dataValue) == Self.png)
        #expect(t["itsk/%A9cmt"] == nil)
        #expect(t["itlk/com.apple.iTunes.iTunNORM"] == nil)
        #expect(t["itlk/com.apple.iTunes.initialkey"] == nil)

        let lyrics = try await t[Tag.lyrics]?.load(.stringValue)
        let s2 = Int((Double(result.songs[1].startFrame) / 44100).rounded())
        let s3 = Int((Double(result.songs[2].startFrame) / 44100).rounded())
        #expect(lyrics == String(format: "00:00 Artist A - First Song\r00:%02d Artist A - Second Song\r00:%02d Artist B - Third: Song/Part", s2, s3))
    }

    @Test("Chapters mark each song, and AVAudioFile still reads the file")
    func chapters() async throws {
        let dir = try Fixture.folder()
        let urls = try await taggedAlbum(in: dir)
        let out = dir.appendingPathComponent("joined.m4a")
        let result = try await StitchSession(urls: urls).export(to: out)
        let groups = try await chapterGroups(out)
        #expect(groups.count == 3)
        for (g, song) in zip(groups, result.songs) {
            #expect(abs(g.timeRange.start.seconds - Double(song.startFrame) / 44100) < 0.01)
            let title = try await g.items.first?.load(.stringValue)
            #expect(title == song.title)
        }
        #expect(try Decode.audioFile(out)[0].count == result.frames)
    }

    @Test("Cue sheet and chapters can be turned off")
    func optional() async throws {
        let dir = try Fixture.folder()
        let urls = try await taggedAlbum(in: dir)
        let session = try await StitchSession(urls: urls)
        var meta = await session.metadata
        meta.writeCueSheet = false
        meta.writeChapters = false
        meta.title = "Custom"
        await session.setMetadata(meta)
        let out = dir.appendingPathComponent("joined.m4a")
        try await session.export(to: out)
        let t = try await tags(out)
        #expect(t[Tag.lyrics] == nil)
        #expect(try await t[Tag.title]?.load(.stringValue) == "Custom")
        #expect(try await chapterGroups(out).isEmpty)
    }

    @Test("Cue sheet format matches aac_join's, rounded to the second")
    func cueSheet() {
        let marks = [SongMark(title: "A", artist: "X", startFrame: 0), SongMark(title: "B", artist: "X", startFrame: Int(112.6 * 44100)),
                     SongMark(title: "C", artist: "Y", startFrame: Int(3725.2 * 44100))]
        #expect(CueSheet.text(marks, sampleRate: 44100) == "00:00 X - A\r01:53 X - B\r62:05 Y - C")
    }

    @Test("Default names follow Music: track number first, / and : become _")
    func musicNames() {
        #expect(FileNaming.musicName(title: "Sirius (instrumental) / Eye in the Sky", trackNumber: 11, discNumber: nil)
                == "11 Sirius (instrumental) _ Eye in the Sky.m4a")
        #expect(FileNaming.musicName(title: "A: B", trackNumber: 3, discNumber: 2) == "2-03 A_ B.m4a")
        #expect(FileNaming.musicName(title: "A", trackNumber: nil, discNumber: 1) == "A.m4a")
    }

    @Test("Track number is the album's count + 1, written without a count")
    func trackNumber() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let first = try await Fixture.tag(album.urls[0], [
            Fixture.item(Tag.title, "One" as NSString),
            Fixture.item("itsk/trkn", numberPair(1, 10) as NSData),
            Fixture.item("itsk/disk", numberPair(1, 2) as NSData),
        ])
        let session = try await StitchSession(urls: [first, album.urls[1]])
        let meta = await session.metadata
        #expect(meta.trackNumber == 11)
        #expect(meta.fileName == "1-11 One _ part2.m4a")
        let out = dir.appendingPathComponent("joined.m4a")
        try await session.export(to: out)
        let joined = try await LoadedTrack.load(out)
        #expect(joined.info.metadata.trackNumber == 11)
        #expect(joined.info.metadata.trackCount == 0)
        #expect(joined.info.metadata.discNumber == 1)
    }

    @Test("An edited cue sheet is written as is")
    func editedCue() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        #expect(try await session.generatedCueSheet().hasPrefix("00:00 "))
        var meta = await session.metadata
        meta.cueSheet = "00:00 Mine\r00:04 Yours"
        await session.setMetadata(meta)
        let out = dir.appendingPathComponent("joined.m4a")
        try await session.export(to: out)
        let lyrics = try await tags(out)[Tag.lyrics]?.load(.stringValue)
        #expect(lyrics == "00:00 Mine\r00:04 Yours")
    }

    @Test("File names are made safe")
    func naming() {
        #expect(FileNaming.safe("AC/DC: Live\n  at  Donington") == "AC-DC- Live at Donington")
        #expect(FileNaming.safe(".hidden") == "_hidden")
        #expect(FileNaming.safe("  ") == "Joined")
        #expect(FileNaming.safe(String(repeating: "é", count: 200)).utf8.count <= 240)
    }

    @Test("Names merge without duplicates")
    func mergeNames() {
        #expect(JoinedMetadata.mergeNames(["A", "A ", nil, "B", ""]) == "A & B")
        #expect(JoinedMetadata.mergeNames([nil, nil]) == nil)
    }
}

@Suite("Artwork")
struct ArtworkTests {
    @Test("Substitute artwork is written, as JPEG or PNG, and can be removed")
    func substitute() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        var meta = await session.metadata
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: 64)
        meta.artwork = png
        #expect(meta.artwork == png && meta.hasArtwork)
        await session.setMetadata(meta)
        let out = dir.appendingPathComponent("art.m4a")
        try await session.export(to: out)
        let back = try await StitchSession(urls: [out, album.urls[0]]).tracks[0].metadata.artwork
        #expect(back == png)
        meta.artwork = nil
        #expect(!meta.hasArtwork)
    }
}

@Suite("Artist tags")
struct ArtistTagTests {
    @Test("Album artist, sort artist and sort album artist can be set and are written")
    func editable() async throws {
        let dir = try Fixture.folder()
        let album = try Fixture.album(in: dir)
        let session = try await StitchSession(urls: album.urls)
        var meta = await session.metadata
        meta.albumArtist = "Album Person"
        meta.sortAlbumArtist = "Person, Album"
        meta.sortArtist = "Artist, The"
        await session.setMetadata(meta)
        let out = dir.appendingPathComponent("tags.m4a")
        try await session.export(to: out)
        let back = try await StitchSession(urls: [out, album.urls[0]]).tracks[0].metadata
        #expect(back.albumArtist == "Album Person")
        #expect(back.sortArtist == "Artist, The")
        #expect(back.carried.string(Tag.sortAlbumArtist) == "Person, Album")

        // Empty removes them
        meta.albumArtist = ""
        meta.sortArtist = ""
        meta.sortAlbumArtist = nil
        #expect(meta.albumArtist == nil && meta.sortAlbumArtist == nil)
        await session.setMetadata(meta)
        let out2 = dir.appendingPathComponent("tags2.m4a")
        try await session.export(to: out2)
        let back2 = try await StitchSession(urls: [out2, album.urls[0]]).tracks[0].metadata
        #expect(back2.albumArtist == nil && back2.sortArtist == nil)
    }
}
