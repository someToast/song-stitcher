import Foundation

/// A track dragged out of the Music app.
///
/// A drag from Music carries a small library plist (pasteboard type
/// `com.apple.tv.metadata`) with each track's tags, and the library's media
/// folder. iCloud tracks have no file on this Mac, so `location` is nil;
/// `MusicDrop.locate` looks for a copy in the media folder instead, laid out
/// the way Music organizes it: Artist/Album/"D-NN Title.m4a".
public struct MusicDragTrack: Sendable, Equatable {
    public var name: String
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var compilation = false
    /// The file, when the track is downloaded or lives on disk.
    public var location: URL?
    /// Music's ID for the track, to drop repeats.
    public var persistentID: String?

    public init(name: String, artist: String? = nil, albumArtist: String? = nil, album: String? = nil,
                trackNumber: Int? = nil, discNumber: Int? = nil, compilation: Bool = false, location: URL? = nil,
                persistentID: String? = nil) {
        self.name = name
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.compilation = compilation
        self.location = location
        self.persistentID = persistentID
    }

    /// "Title" by Artist, for messages.
    public var displayName: String {
        if let artist, !artist.isEmpty { "“\(name)” by \(artist)" } else { "“\(name)”" }
    }
}

public enum MusicDrop {
    /// The pasteboard type Music puts the dragged tracks' library plist under.
    public static let pasteboardType = "com.apple.tv.metadata"

    /// Reads the dragged tracks, in the order they were dragged, and the
    /// library's media folder ("Music Folder").
    public static func parse(_ data: Data) -> (folder: URL?, tracks: [MusicDragTrack]) {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let byID = plist["Tracks"] as? [String: Any]
        else { return (nil, []) }
        let folder = (plist["Music Folder"] as? String).flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }

        // The playlist lists the tracks in the order they were dragged; the
        // Tracks dictionary has none.
        var order: [String] = []
        if let playlists = plist["Playlists"] as? [[String: Any]], let entries = playlists.first?["Playlist Items"] as? [[String: Any]] {
            order = entries.compactMap { ($0["Track ID"] as? Int).map(String.init) }
        }
        for key in byID.keys.sorted(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) where !order.contains(key) { order.append(key) }

        let tracks: [MusicDragTrack] = order.compactMap { key in
            guard let t = byID[key] as? [String: Any], let name = t["Name"] as? String else { return nil }
            let location = (t["Location"] as? String).flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }
            return MusicDragTrack(
                name: name,
                artist: t["Artist"] as? String,
                albumArtist: t["Album Artist"] as? String,
                album: t["Album"] as? String,
                trackNumber: t["Track Number"] as? Int,
                discNumber: t["Disc Number"] as? Int,
                compilation: t["Compilation"] as? Bool ?? false,
                location: location,
                persistentID: t["Persistent ID"] as? String)
        }
        return (folder, tracks)
    }

    public static func resolve(_ data: Data, preferring folders: [URL] = [], dragFolder: Bool = true) -> (found: [URL], missing: [MusicDragTrack]) {
        resolve([data], preferring: folders, dragFolder: dragFolder)
    }

    /// Finds each dragged track's file: a copy in one of `folders`, then its
    /// own location when it has one, then (with `dragFolder`) the media
    /// folder the drag names.
    /// Tracks with no file are returned as `missing`.
    /// Music puts each dragged song on its own pasteboard item, each with
    /// its own plist: pass them all, in order.
    public static func resolve(_ data: [Data], preferring folders: [URL] = [], dragFolder: Bool = true) -> (found: [URL], missing: [MusicDragTrack]) {
        var dragFolders: [URL] = []
        var tracks: [MusicDragTrack] = []
        for d in data {
            let (folder, list) = parse(d)
            if let folder { dragFolders.append(folder) }
            for t in list where !tracks.contains(where: { $0.persistentID != nil && $0.persistentID == t.persistentID }) {
                tracks.append(t)
            }
        }
        var others: [URL] = []
        for root in dragFolder ? dragFolders : [] where !(folders + others).contains(where: { $0.standardizedFileURL == root.standardizedFileURL }) {
            others.append(root)
        }
        var lister = Lister()
        var found: [URL] = []
        var missing: [MusicDragTrack] = []
        for track in tracks {
            if let url = locate(track, preferring: folders, in: others, lister: &lister) { found.append(url) } else { missing.append(track) }
        }
        return (found, missing)
    }

    /// The file for `track`, or nil when there's none on disk: a copy in
    /// `folders`, then the track's own file, then a copy in `roots`.
    public static func locate(_ track: MusicDragTrack, preferring folders: [URL] = [], in roots: [URL]) -> URL? {
        var lister = Lister()
        return locate(track, preferring: folders, in: roots, lister: &lister)
    }

    private static func locate(_ track: MusicDragTrack, preferring folders: [URL], in roots: [URL], lister: inout Lister) -> URL? {
        let own = track.location.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if let own {
            // Already in a preferred folder: no need to match by name.
            let path = own.standardizedFileURL.path
            if folders.contains(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }) { return own }
        }
        return search(track, in: folders, lister: &lister) ?? own ?? search(track, in: roots, lister: &lister)
    }

    /// Looks for `track` in `roots` by Music's folder layout.
    private static func search(_ track: MusicDragTrack, in roots: [URL], lister: inout Lister) -> URL? {
        guard let album = track.album, !album.isEmpty else { return nil }

        var artists: [String] = []
        if track.compilation { artists.append("Compilations") }
        for a in [track.albumArtist, track.artist].compactMap({ $0 }) where !a.isEmpty && !artists.contains(a) { artists.append(a) }
        if !track.compilation { artists.append("Compilations") }

        for root in roots {
            // Music keeps media either right in the folder or in a "Music" folder inside it.
            for base in [root, root.appending(path: "Music", directoryHint: .isDirectory)] {
                for artist in artists {
                    guard let artistDir = lister.child(of: base, named: artist, directory: true),
                          let albumDir = lister.child(of: artistDir, named: album, directory: true),
                          let file = matchFile(track, in: albumDir, lister: &lister)
                    else { continue }
                    return file
                }
            }
        }
        return nil
    }

    /// The song's file in its album folder: the title must match, and the
    /// track and disc numbers too when both sides have them.
    private static func matchFile(_ track: MusicDragTrack, in dir: URL, lister: inout Lister) -> URL? {
        let title = key(track.name)
        guard !title.isEmpty else { return nil }
        let candidates = lister.entries(of: dir).filter { !$0.isDirectory }.compactMap { entry -> (URL, FileName)? in
            let parsed = FileName(entry.url.deletingPathExtension().lastPathComponent)
            return matches(parsed.titleKey, title) ? (entry.url, parsed) : nil
        }
        let numbered = candidates.filter { _, f in
            (f.track == nil || track.trackNumber == nil || f.track == track.trackNumber)
                && (f.disc == nil || track.discNumber == nil || track.discNumber == 0 || f.disc == track.discNumber)
        }
        // Prefer a full title match, then AAC when an album has the same
        // song in two formats.
        let exact = numbered.filter { $0.1.titleKey == title }
        let pool = exact.isEmpty ? numbered : exact
        return (pool.first { $0.0.pathExtension.lowercased() == "m4a" } ?? pool.first)?.0
    }

    /// A file name's track and disc numbers and title: "2-05 Title" or "05 Title".
    struct FileName {
        var disc: Int?
        var track: Int?
        var titleKey: String

        init(_ name: String) {
            if let m = name.wholeMatch(of: /(?:(\d{1,3})-)?(\d{1,3}) (.+)/) {
                disc = m.1.flatMap { Int($0) }
                track = Int(m.2)
                titleKey = key(String(m.3))
            } else {
                titleKey = key(name)
            }
        }
    }

    /// Names are compared by letters and digits only, ignoring case and
    /// accents: Music swaps characters a file name can't hold (/ : ? and
    /// others) for "_" and may shorten long names.
    static func key(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// True when `found` (a name on disk) is `wanted`, or a shortened copy of it.
    static func matches(_ found: String, _ wanted: String) -> Bool {
        guard !found.isEmpty else { return false }
        return found == wanted || (found.count >= 12 && wanted.hasPrefix(found))
    }

    /// Directory listings, read once per folder: the media folder is often
    /// on a network volume.
    private struct Lister {
        struct Entry { var url: URL; var isDirectory: Bool; var key: String }
        private var cache: [URL: [Entry]] = [:]

        mutating func entries(of dir: URL) -> [Entry] {
            if let cached = cache[dir] { return cached }
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            let entries = urls.map { url in
                Entry(url: url,
                      isDirectory: (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false,
                      key: MusicDrop.key(url.lastPathComponent))
            }
            cache[dir] = entries
            return entries
        }

        mutating func child(of dir: URL, named name: String, directory: Bool) -> URL? {
            let wanted = MusicDrop.key(name)
            guard !wanted.isEmpty else { return nil }
            let list = entries(of: dir).filter { $0.isDirectory == directory }
            return (list.first { $0.key == wanted } ?? list.first { MusicDrop.matches($0.key, wanted) })?.url
        }
    }
}
