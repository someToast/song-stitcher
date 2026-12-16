import AVFoundation

/// One iTunes-style tag, held as plain values so it can cross threads.
struct MetadataValue: Sendable, Equatable {
    enum Value: Sendable, Equatable {
        case string(String)
        case data(Data)
        case number(Double)
    }
    var identifier: String           // e.g. "itsk/%A9alb"
    var value: Value
    var dataType: String?

    func makeItem() -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = AVMetadataIdentifier(rawValue: identifier)
        switch value {
        case let .string(s): item.value = s as NSString
        case let .data(d): item.value = d as NSData
        case let .number(n): item.value = NSNumber(value: n)
        }
        if let dataType { item.dataType = dataType }
        return item
    }
}

/// iTunes tag identifiers used by Song Stitcher.
enum Tag {
    static let title = "itsk/%A9nam"
    static let artist = "itsk/%A9ART"
    static let composer = "itsk/%A9wrt"
    static let lyrics = "itsk/%A9lyr"
    static let albumArtist = "itsk/aART"
    static let album = "itsk/%A9alb"
    static let coverArt = "itsk/covr"
    static let sortArtist = "itsk/soar"
    static let sortAlbumArtist = "itsk/soaa"

    /// Album-level tags carried over from track 1, unchanged, besides the
    /// fields in `TagField`. Everything else is left out on purpose: gapless
    /// info (written fresh), lyrics (replaced by the cue sheet),
    /// purchase/account details and per-song analysis such as Mixed In
    /// Key's key, energy and beat grid.
    static let carried: [String] = [
        albumArtist, album,
        "itsk/%A9gen",   // genre (text)
        "itsk/gnre",     // genre (ID3 number)
        "itsk/%A9day",   // year / release date
        "itsk/trkn",     // track number / count
        "itsk/disk",     // disc number / count
        "itsk/cpil",     // compilation
        coverArt,
        "itsk/soaa",     // sort album artist
        "itsk/soal",     // sort album
        "itsk/%A9grp",   // grouping
        "itsk/cprt",     // copyright
        "itsk/stik",     // media kind
    ]
}

/// The tags of a source track that matter for joining.
public struct TrackMetadata: Sendable {
    public var title: String?
    public var artist: String?
    public var composer: String?
    public var albumArtist: String?
    public var album: String?
    public var sortArtist: String?
    /// Sound Check (iTunNORM), if present.
    public var soundCheck: SoundCheck?
    /// Track and disc numbers ("3 of 10"); 0 when not set.
    public var trackNumber: Int { carried.pair(Tag.trackNumber).number }
    public var trackCount: Int { carried.pair(Tag.trackNumber).count }
    public var discNumber: Int { carried.pair(Tag.discNumber).number }
    public var discCount: Int { carried.pair(Tag.discNumber).count }
    public var hasArtwork: Bool { carried.contains { $0.identifier == Tag.coverArt } }
    /// The cover image's bytes (JPEG or PNG), if any.
    public var artwork: Data? { carried.artwork }
    /// The track's tags that Song Stitcher knows (`Tag.known`): album-level
    /// ones carried from track 1, and the fields that can be shown.
    var carried: [MetadataValue] = []

    /// The value of a field's tag in this track.
    public func value(_ field: TagField) -> TagValue? {
        switch field {
        case .trackNumber: trackNumber > 0 ? .number(trackNumber) : nil
        default: carried.value(field)
        }
    }

    static func load(from asset: AVAsset) async throws -> TrackMetadata {
        var meta = TrackMetadata()
        let items = (try? await asset.load(.metadata)) ?? []
        for item in items {
            guard let id = item.identifier?.rawValue else { continue }
            let value: MetadataValue.Value
            if let s = try? await item.load(.stringValue), let v = try? await item.load(.value), v is NSString {
                value = .string(s)
            } else if let d = try? await item.load(.dataValue) {
                value = .data(d)
            } else if let n = try? await item.load(.numberValue) {
                value = .number(n.doubleValue)
            } else if let s = try? await item.load(.stringValue) {
                value = .string(s)
            } else {
                continue
            }
            let string: String? = if case let .string(s) = value { s } else { nil }
            switch id {
            case Tag.title: meta.title = string
            case Tag.artist: meta.artist = string
            case Tag.composer: meta.composer = string
            case Tag.sortArtist: meta.sortArtist = string
            case SoundCheck.identifier: meta.soundCheck = string.flatMap(SoundCheck.init(text:))
            default: break
            }
            if id == Tag.albumArtist { meta.albumArtist = string }
            if id == Tag.album { meta.album = string }
            if Tag.known.contains(id), !meta.carried.contains(where: { $0.identifier == id }) {
                meta.carried.append(MetadataValue(identifier: id, value: value, dataType: item.dataType))
            }
        }
        return meta
    }
}

/// Tags for the joined file. Title, artist and composer are merged from all
/// tracks and can be edited; album-level tags come from track 1.
public struct JoinedMetadata: Sendable {
    public var title: String
    public var artist: String?
    public var composer: String?
    /// Write a cue sheet ("MM:SS Artist - Title" per song) into Lyrics.
    public var writeCueSheet = true
    /// Write a chapter marker for each song.
    public var writeChapters = true
    /// The joined file's track number. Defaults to the album's track count
    /// + 1 (so it sorts after the album's own tracks), or track 1's number
    /// when the album has no count. Nil writes none.
    public var trackNumber: Int?
    /// The cue sheet to write instead of the generated one (nil: generate
    /// it from the song start times).
    public var cueSheet: String?
    /// Write Radiologik track properties: the start of the first song
    /// (ramp, start trim, fade in) and the end of the last (overlap, end
    /// trim, fade out, hint). Only when a source track has them.
    public var writeRadiologikProperties = true
    /// What would be written (nil if no source track has properties).
    public var radiologik: RadiologikProperties?
    /// A source track has Track Prep results, which aren't carried over.
    public private(set) var dropsTrackPrep = false
    /// Write Sound Check: the source tracks' values averaged by length
    /// (only when every track has one).
    public var writeSoundCheck = true
    /// The tracks' Sound Check values and what the joined file gets.
    public var soundCheck: SoundCheckSummary
    /// Album-level tags from track 1, and song-level ones every song shares
    /// (not the merged title, artist, composer and sort artist).
    var carried: [MetadataValue]
    /// Fields shown in the tags section. Fields that weren't written
    /// before tags could be chosen (comments, BPM, work and others) are
    /// written only when shown.
    public var shownFields: Set<TagField> = []
    /// Track 1's sort artist, the default while the artist is unchanged.
    var trackSortArtist: String?
    var firstArtist: String?
    private var sortArtistOverride: String??

    /// Album artist, from track 1 unless changed. Nil or empty removes it.
    public var albumArtist: String? {
        get { carried.string(Tag.albumArtist) }
        set { carried.setString(Tag.albumArtist, newValue) }
    }

    /// Sort album artist, from track 1 unless changed. Nil or empty removes it.
    public var sortAlbumArtist: String? {
        get { carried.string(Tag.sortAlbumArtist) }
        set { carried.setString(Tag.sortAlbumArtist, newValue) }
    }

    /// Sort artist. Defaults to track 1's while the artist is track 1's
    /// (a merged "A & B" artist gets none); setting it overrides that.
    public var sortArtist: String? {
        get {
            if let sortArtistOverride { return sortArtistOverride }
            return artist == firstArtist ? trackSortArtist : nil
        }
        set { sortArtistOverride = .some(newValue) }
    }

    public var album: String? { carried.first { $0.identifier == Tag.album }.flatMap { if case let .string(s) = $0.value { s } else { nil } } }
    public var hasArtwork: Bool { carried.contains { $0.identifier == Tag.coverArt } }
    /// The cover image's bytes (from track 1 unless replaced), if any.
    /// Setting it replaces the cover; nil removes it.
    public var artwork: Data? {
        get { carried.artwork }
        set {
            carried.removeAll { $0.identifier == Tag.coverArt }
            guard let newValue, !newValue.isEmpty else { return }
            let png = newValue.starts(with: [0x89, 0x50, 0x4E, 0x47])
            carried.append(MetadataValue(identifier: Tag.coverArt, value: .data(newValue),
                                         dataType: png ? "com.apple.metadata.datatype.PNG" : "com.apple.metadata.datatype.JPEG"))
        }
    }

    /// Merges the tags of `tracks` (in join order).
    public init(merging tracks: [TrackInfo]) {
        title = tracks.map(\.displayTitle).joined(separator: " / ")
        artist = Self.mergeNames(tracks.map { $0.metadata.artist })
        composer = Self.mergeNames(tracks.map { $0.metadata.composer })
        let merged = Set([TagField.title, .artist, .composer, .sortArtist].flatMap(\.identifiers))
        carried = (tracks.first?.metadata.carried ?? []).filter { v in
            guard !merged.contains(v.identifier) else { return false }
            // Song-level tags are kept only when every song has the same value.
            guard let field = TagField.field(for: v.identifier), field.source == .song else { return true }
            let first = tracks.first?.metadata.value(field)
            return tracks.allSatisfy { $0.metadata.value(field) == first }
        }
        carried.set(.bpm, Self.mergeBPM(tracks).map(TagValue.number))
        trackSortArtist = tracks.first?.metadata.sortArtist
        firstArtist = tracks.first?.metadata.artist
        radiologik = RadiologikProperties.joined(first: tracks.first?.radiologik, last: tracks.last?.radiologik)
        dropsTrackPrep = tracks.contains { $0.radiologik?.hasTrackPrepResults == true }
        soundCheck = SoundCheckSummary(tracks: tracks)
        if let m = tracks.first?.metadata {
            trackNumber = m.trackCount > 0 ? m.trackCount + 1 : (m.trackNumber > 0 ? m.trackNumber : nil)
        }
    }

    /// A field's value in the joined file.
    public func value(_ field: TagField) -> TagValue? {
        switch field {
        case .title: title.isEmpty ? nil : .text(title)
        case .artist: artist.map(TagValue.text)
        case .composer: composer.map(TagValue.text)
        case .sortArtist: sortArtist.map(TagValue.text)
        case .trackNumber: trackNumber.map(TagValue.number)
        default: carried.value(field)
        }
    }

    /// Sets a field; nil, empty text or 0 removes the tag.
    public mutating func setValue(_ field: TagField, _ value: TagValue?) {
        var text: String? {
            guard case let .text(s)? = value else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : s
        }
        switch field {
        case .title: title = text ?? ""
        case .artist: artist = text
        case .composer: composer = text
        case .sortArtist: sortArtist = text
        case .trackNumber: if case let .number(n)? = value, n > 0 { trackNumber = n } else { trackNumber = nil }
        default: carried.set(field, value)
        }
    }

    /// Disc number and count, from track 1 (0 when not set).
    public var discNumber: Int { carried.pair(Tag.discNumber).number }
    public var discCount: Int { carried.pair(Tag.discNumber).count }

    /// The file name Music would give this track: "11 Title.m4a", with the
    /// disc first on multi-disc albums ("1-11 Title.m4a"), and / and :
    /// replaced with _.
    public var fileName: String {
        FileNaming.musicName(title: title, trackNumber: trackNumber, discNumber: discCount > 1 ? discNumber : nil)
    }

    /// The longest song's BPM when every song has one and they're all within
    /// 1 of each other (analyzers round differently); otherwise none, since
    /// one number can't describe two tempos.
    static func mergeBPM(_ tracks: [TrackInfo]) -> Int? {
        let songs = tracks.compactMap { t -> (bpm: Int, duration: Double)? in
            guard case let .number(n)? = t.metadata.value(.bpm), n > 0 else { return nil }
            return (n, t.duration)
        }
        guard songs.count == tracks.count,
              let low = songs.map(\.bpm).min(), let high = songs.map(\.bpm).max(), high - low <= 1 else { return nil }
        return songs.max { $0.duration < $1.duration }?.bpm
    }

    /// Distinct non-empty names in order, joined with " & ".
    static func mergeNames(_ names: [String?]) -> String? {
        var seen: [String] = []
        for case let n? in names {
            let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !seen.contains(t) { seen.append(t) }
        }
        return seen.isEmpty ? nil : seen.joined(separator: " & ")
    }

    func items(lyrics: String?) -> [AVMetadataItem] {
        var values = carried.filter { v in
            guard v.identifier != Tag.trackNumber else { return false }
            guard let field = TagField.field(for: v.identifier) else { return true }
            return field.writtenWhenHidden || shownFields.contains(field)
        }
        if let trackNumber, trackNumber > 0 {
            // Number only, no count: "12 of 11" would look wrong.
            let old = carried.first { $0.identifier == Tag.trackNumber }
            values.append(MetadataValue(identifier: Tag.trackNumber, value: .data(numberPair(trackNumber, 0)),
                                        dataType: old?.dataType))
        }
        if !title.isEmpty { values.append(MetadataValue(identifier: Tag.title, value: .string(title), dataType: nil)) }
        if let artist { values.append(MetadataValue(identifier: Tag.artist, value: .string(artist), dataType: nil)) }
        if let composer { values.append(MetadataValue(identifier: Tag.composer, value: .string(composer), dataType: nil)) }
        if let sortArtist, !sortArtist.isEmpty { values.append(MetadataValue(identifier: Tag.sortArtist, value: .string(sortArtist), dataType: nil)) }
        if writeSoundCheck, let sc = soundCheck.combined {
            values.append(MetadataValue(identifier: SoundCheck.identifier, value: .string(sc.text), dataType: SoundCheck.dataType))
        }
        if let lyrics { values.append(MetadataValue(identifier: Tag.lyrics, value: .string(lyrics), dataType: nil)) }
        return values.map { $0.makeItem() }
    }
}

extension TrackInfo {
    /// The track's title, or its file name without extension.
    public var displayTitle: String {
        if let t = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return url.deletingPathExtension().lastPathComponent
    }

    public var displayArtist: String {
        for name in [metadata.artist, metadata.albumArtist] {
            if let t = name?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return "Unknown Artist"
    }
}

/// Where each song starts in the joined file.
public struct SongMark: Sendable, Equatable {
    public var title: String
    public var artist: String
    /// Start, in frames of the joined file's audible timeline.
    public var startFrame: Int
}

enum CueSheet {
    /// "MM:SS Artist - Title" lines separated by carriage returns, the way
    /// Music stores lyrics. Times are rounded to the nearest second.
    static func text(_ marks: [SongMark], sampleRate: Double) -> String {
        marks.map { mark in
            let seconds = Int((Double(mark.startFrame) / sampleRate).rounded())
            return String(format: "%02d:%02d %@ - %@", seconds / 60, seconds % 60, mark.artist, mark.title)
        }.joined(separator: "\r")
    }
}

public enum FileNaming {
    /// A file name for the joined track: "Title 1 - Title 2.m4a", made safe.
    public static func defaultName(for tracks: [TrackInfo]) -> String {
        safe(tracks.map(\.displayTitle).joined(separator: " - ")) + ".m4a"
    }

    /// Music's naming: "NN Title.m4a" (two-digit track number, "D-NN" on
    /// multi-disc albums), with / and : in the title replaced by _.
    public static func musicName(title: String, trackNumber: Int?, discNumber: Int?) -> String {
        var prefix = ""
        if let trackNumber, trackNumber > 0 {
            prefix = String(format: "%02d ", trackNumber)
            if let discNumber, discNumber > 0 { prefix = "\(discNumber)-" + prefix }
        }
        let clean = title.map { $0 == "/" || $0 == ":" ? "_" : $0 }
        return safe(prefix + String(clean)) + ".m4a"
    }

    /// Replaces / and : with -, drops control characters, collapses spaces
    /// and keeps the name within file-system limits.
    public static func safe(_ name: String) -> String {
        var s = String(name.map { $0 == "/" || $0 == ":" ? "-" : $0 }.filter { !$0.isASCII || !$0.asciiValue!.isControl })
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if s.hasPrefix(".") { s = "_" + s.dropFirst() }
        while s.utf8.count > 240 { s.removeLast() }
        return s.isEmpty ? "Joined" : s
    }
}

private extension UInt8 {
    var isControl: Bool { self < 0x20 || self == 0x7F }
}

extension [MetadataValue] {
    func string(_ identifier: String) -> String? {
        for v in self where v.identifier == identifier { if case let .string(s) = v.value { return s } }
        return nil
    }

    /// Replaces a text tag; nil or empty (after trimming) removes it.
    mutating func setString(_ identifier: String, _ value: String?) {
        removeAll { $0.identifier == identifier }
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        append(MetadataValue(identifier: identifier, value: .string(value), dataType: nil))
    }

    var artwork: Data? {
        for v in self where v.identifier == Tag.coverArt { if case let .data(d) = v.value { return d } }
        return nil
    }
}

extension Tag {
    static let trackNumber = "itsk/trkn"
    static let discNumber = "itsk/disk"
}

/// iTunes number pairs (trkn, disk): 2 reserved bytes, number, count, (2 reserved).
func numberPair(_ number: Int, _ count: Int) -> Data {
    var d = Data(count: 2)
    for v in [number, count] { d.append(UInt8(v >> 8 & 0xFF)); d.append(UInt8(v & 0xFF)) }
    d.append(contentsOf: [0, 0])
    return d
}

extension [MetadataValue] {
    func pair(_ identifier: String) -> (number: Int, count: Int) {
        guard let v = first(where: { $0.identifier == identifier }), case let .data(d) = v.value, d.count >= 6 else { return (0, 0) }
        let b = [UInt8](d)
        return (Int(b[2]) << 8 | Int(b[3]), Int(b[4]) << 8 | Int(b[5]))
    }
}
