import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Drops from Music")
struct MusicDropTests {
    /// A drag of two iCloud tracks, as Music writes it (trimmed), listing
    /// track 2 first in the Tracks dictionary but dragged in order 1, 2.
    static func plist(folder: URL) -> Data {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Music Folder</key><string>\(folder.absoluteString)</string>
        <key>Tracks</key><dict>
          <key>200</key><dict><key>Track ID</key><integer>200</integer><key>Name</key><string>Don't Look Down</string>
            <key>Artist</key><string>Lindsey Buckingham</string><key>Album</key><string>Out Of The Cradle</string>
            <key>Track Number</key><integer>2</integer><key>Track Type</key><string>Remote</string></dict>
          <key>100</key><dict><key>Track ID</key><integer>100</integer><key>Name</key><string>Instrumental Introduction To: Don't Look Down (Album Version)</string>
            <key>Artist</key><string>Lindsey Buckingham</string><key>Album</key><string>Out Of The Cradle</string>
            <key>Track Number</key><integer>1</integer><key>Track Type</key><string>Remote</string></dict>
        </dict>
        <key>Playlists</key><array><dict><key>Playlist Items</key><array>
          <dict><key>Track ID</key><integer>100</integer></dict><dict><key>Track ID</key><integer>200</integer></dict>
        </array></dict></array>
        </dict></plist>
        """.data(using: .utf8)!
    }

    func touch(_ root: URL, _ path: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        return url
    }

    @Test("Reads the tracks in drag order and the media folder")
    func parses() throws {
        let root = URL(filePath: "/Volumes/Music Drive/Music Library/", directoryHint: .isDirectory)
        let (folder, tracks) = MusicDrop.parse(Self.plist(folder: root))
        #expect(folder?.path == root.path)
        #expect(tracks.map(\.trackNumber) == [1, 2])
        #expect(tracks[0].name.hasPrefix("Instrumental"))
        #expect(tracks[0].location == nil)
        #expect(MusicDrop.parse(Data("junk".utf8)).tracks.isEmpty)
    }

    @Test("Finds iCloud tracks in the media folder by Music's layout")
    func finds() throws {
        let root = try Fixture.folder()
        let one = try touch(root, "Lindsey Buckingham/Out Of The Cradle/01 Instrumental Introduction To_ Don't Look Down (Album Version).m4a")
        let two = try touch(root, "Lindsey Buckingham/Out Of The Cradle/02 Don't Look Down.m4a")
        _ = try touch(root, "Lindsey Buckingham/Out Of The Cradle/03 Wrong.m4a")
        let result = MusicDrop.resolve(Self.plist(folder: root))
        #expect(result.found.map(\.standardizedFileURL) == [one, two].map(\.standardizedFileURL))
        #expect(result.missing.isEmpty)
    }

    @Test("Searches the extra folders when the drag's folder doesn't have the song")
    func fallback() throws {
        let empty = try Fixture.folder()
        let other = try Fixture.folder()
        let one = try touch(other, "Lindsey Buckingham/Out Of The Cradle/01 Instrumental Introduction To_ Don't Look Down (Album Version).m4a")
        let result = MusicDrop.resolve(Self.plist(folder: empty), preferring: [other])
        #expect(result.found.map(\.standardizedFileURL) == [one.standardizedFileURL])
        #expect(result.missing.map(\.trackNumber) == [2])
    }

    @Test("Without the drag's folder, only the given folders are searched")
    func noDragFolder() throws {
        let root = try Fixture.folder()
        _ = try touch(root, "Lindsey Buckingham/Out Of The Cradle/02 Don't Look Down.m4a")
        let result = MusicDrop.resolve(Self.plist(folder: root), dragFolder: false)
        #expect(result.found.isEmpty && result.missing.count == 2)
    }

    @Test("Matches album artist, compilations, discs and shortened names")
    func layouts() throws {
        let root = try Fixture.folder()
        let comp = try touch(root, "Compilations/The Motown Box/2-05 Going To A Go-Go (extended stereo mix).m4a")
        _ = try touch(root, "Compilations/The Motown Box/1-05 Going To A Go-Go (extended stereo mix).m4a")
        let short = try touch(root, "Some Band/Ünïcode: Album/07 A Very Long Song Title That Mus.m4a")
        let byAlbumArtist = try touch(root, "Various/Mix/03 Song.m4a")

        var t = MusicDragTrack(name: "Going To A Go-Go (Extended Stereo Mix)", artist: "The Miracles", album: "The Motown Box",
                               trackNumber: 5, discNumber: 2, compilation: true)
        #expect(MusicDrop.locate(t, in: [root])?.standardizedFileURL == comp.standardizedFileURL)
        t.trackNumber = 6
        #expect(MusicDrop.locate(t, in: [root]) == nil)

        let s = MusicDragTrack(name: "A Very Long Song Title That Music Shortened", artist: "Some Band", album: "Unicode/ Album", trackNumber: 7)
        #expect(MusicDrop.locate(s, in: [root])?.standardizedFileURL == short.standardizedFileURL)

        let v = MusicDragTrack(name: "Song", artist: "Someone", albumArtist: "Various", album: "Mix", trackNumber: 3)
        #expect(MusicDrop.locate(v, in: [root])?.standardizedFileURL == byAlbumArtist.standardizedFileURL)

        let wrongTitle = MusicDragTrack(name: "Other Song", artist: "Someone", albumArtist: "Various", album: "Mix", trackNumber: 3)
        #expect(MusicDrop.locate(wrongTitle, in: [root]) == nil)
    }

    @Test("Uses a downloaded track's own file")
    func ownFile() throws {
        let root = try Fixture.folder()
        let file = try touch(root, "elsewhere/song.m4a")
        let t = MusicDragTrack(name: "x", album: "y", location: file)
        #expect(MusicDrop.locate(t, in: []) == file)
    }

    @Test("A copy in a preferred folder comes before the track's own file")
    func preferred() throws {
        let alternate = try Fixture.folder(), library = try Fixture.folder()
        let copy = try touch(alternate, "Band/Album/03 Song.m4a")
        let own = try touch(library, "Band/Album/03 Song.m4a")
        var t = MusicDragTrack(name: "Song", artist: "Band", album: "Album", trackNumber: 3, location: own)
        #expect(MusicDrop.locate(t, preferring: [alternate], in: [library])?.standardizedFileURL == copy.standardizedFileURL)
        // No match there: the song's own file
        t.name = "Another"
        #expect(MusicDrop.locate(t, preferring: [alternate], in: []) == own)
        // Its own file is already in the preferred folder
        let odd = try touch(alternate, "odd name.m4a")
        t.location = odd
        #expect(MusicDrop.locate(t, preferring: [alternate], in: []) == odd)
    }

    /// One song's plist, as Music puts on each dragged item.
    static func single(folder: URL, id: Int, pid: String, name: String, number: Int) -> Data {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>Music Folder</key><string>\(folder.absoluteString)</string>
        <key>Tracks</key><dict><key>\(id)</key><dict><key>Track ID</key><integer>\(id)</integer>
          <key>Name</key><string>\(name)</string><key>Artist</key><string>Lindsey Buckingham</string>
          <key>Album</key><string>Out Of The Cradle</string><key>Track Number</key><integer>\(number)</integer>
          <key>Persistent ID</key><string>\(pid)</string></dict></dict>
        </dict></plist>
        """.data(using: .utf8)!
    }

    @Test("Reads every dragged item, in order, without repeats")
    func severalItems() throws {
        let root = try Fixture.folder()
        let one = try touch(root, "Lindsey Buckingham/Out Of The Cradle/01 Intro.m4a")
        let two = try touch(root, "Lindsey Buckingham/Out Of The Cradle/02 Don't Look Down.m4a")
        let a = Self.single(folder: root, id: 1, pid: "AAAA", name: "Intro", number: 1)
        let b = Self.single(folder: root, id: 2, pid: "BBBB", name: "Don't Look Down", number: 2)
        let result = MusicDrop.resolve([a, b, a])
        #expect(result.found.map(\.standardizedFileURL) == [one, two].map(\.standardizedFileURL))
    }
}
