import Foundation

/// A tag the joined file's tags section can show and edit. The app keeps the
/// user's own ordered list of them (Settings → Tags).
public enum TagField: String, CaseIterable, Codable, Sendable, Identifiable {
    // The default set
    case title, album, year, trackNumber, artist, sortArtist, albumArtist, sortAlbumArtist
    // Available to add
    case composer, genre, discNumber, compilation, grouping, comments, bpm
    case sortTitle, sortAlbum, sortComposer, sortShow
    case work, movementName, movement, showWorkMovement, gaplessAlbum, description

    public var id: String { rawValue }

    /// How a value is edited.
    public enum Kind: Sendable { case text, number, pair, flag }

    /// The fields a new user starts with, in order.
    public static let defaults: [TagField] = [.title, .album, .year, .trackNumber, .artist, .sortArtist, .albumArtist, .sortAlbumArtist]

    public var label: String {
        switch self {
        case .title: "Title"
        case .album: "Album"
        case .year: "Year"
        case .trackNumber: "Track number"
        case .artist: "Artist"
        case .sortArtist: "Sort Artist"
        case .albumArtist: "Album Artist"
        case .sortAlbumArtist: "Sort Album Artist"
        case .composer: "Composer"
        case .genre: "Genre"
        case .discNumber: "Disc number"
        case .compilation: "Compilation"
        case .grouping: "Grouping"
        case .comments: "Comments"
        case .bpm: "BPM"
        case .sortTitle: "Sort Title"
        case .sortAlbum: "Sort Album"
        case .sortComposer: "Sort Composer"
        case .sortShow: "Sort Show"
        case .work: "Work"
        case .movementName: "Movement Name"
        case .movement: "Movement Number / Count"
        case .showWorkMovement: "Show Work & Movement"
        case .gaplessAlbum: "Gapless Album"
        case .description: "Description"
        }
    }

    /// One line on what the tag is for.
    public var summary: String {
        switch self {
        case .title: "Song name"
        case .album: "Album name"
        case .year: "Release year or full date"
        case .trackNumber: "Track number. Defaults to the album's count + 1, so the joined track sorts after the album's own tracks"
        case .artist: "Performing artist"
        case .sortArtist: "Artist as sorted, e.g. \"Beatles, The\""
        case .albumArtist: "Artist for the whole album; groups compilations and featured-artist tracks"
        case .sortAlbumArtist: "Album artist as sorted"
        case .composer: "Songwriter or composer"
        case .genre: "Genre name"
        case .discNumber: "Disc n of total"
        case .compilation: "Album is a compilation of songs by various artists"
        case .grouping: "Free-text grouping"
        case .comments: "Free-text comment"
        case .bpm: "Beats per minute"
        case .sortTitle: "Title as sorted, e.g. without a leading \"The\""
        case .sortAlbum: "Album as sorted"
        case .sortComposer: "Composer as sorted"
        case .sortShow: "TV show as sorted (video)"
        case .work: "Classical work name"
        case .movementName: "Classical movement name"
        case .movement: "Movement n of total"
        case .showWorkMovement: "Shows Work and Movement in place of the title"
        case .gaplessAlbum: "Part of a gapless album"
        case .description: "Short description (video, podcasts)"
        }
    }

    public var kind: Kind {
        switch self {
        case .trackNumber, .bpm: .number
        case .discNumber, .movement: .pair
        case .compilation, .showWorkMovement, .gaplessAlbum: .flag
        default: .text
        }
    }

    /// The iTunes atoms behind the field (as AVFoundation identifiers).
    var identifiers: [String] {
        switch self {
        case .title: [Tag.title]
        case .album: [Tag.album]
        case .year: ["itsk/%A9day"]
        case .trackNumber: [Tag.trackNumber]
        case .artist: [Tag.artist]
        case .sortArtist: [Tag.sortArtist]
        case .albumArtist: [Tag.albumArtist]
        case .sortAlbumArtist: [Tag.sortAlbumArtist]
        case .composer: [Tag.composer]
        case .genre: [Tag.genre, Tag.genreNumber]
        case .discNumber: [Tag.discNumber]
        case .compilation: ["itsk/cpil"]
        case .grouping: ["itsk/%A9grp"]
        case .comments: ["itsk/%A9cmt"]
        case .bpm: ["itsk/tmpo"]
        case .sortTitle: ["itsk/sonm"]
        case .sortAlbum: ["itsk/soal"]
        case .sortComposer: ["itsk/soco"]
        case .sortShow: ["itsk/sosn"]
        case .work: ["itsk/%A9wrk"]
        case .movementName: ["itsk/%A9mvn"]
        case .movement: [Tag.movementNumber, Tag.movementCount]
        case .showWorkMovement: ["itsk/shwm"]
        case .gaplessAlbum: ["itsk/pgap"]
        case .description: ["itsk/desc"]
        }
    }

    /// Where the joined file's value comes from.
    enum Source {
        /// Merged across the songs (title, artist, composer) or worked out
        /// (track number, sort artist, BPM).
        case merged
        /// Track 1's: it describes the album.
        case album
        /// Kept only when every song has the same value: it describes one song.
        case song
    }

    var source: Source {
        switch self {
        case .title, .artist, .composer, .trackNumber, .sortArtist, .bpm: .merged
        case .comments, .sortTitle, .sortComposer, .movementName, .movement, .showWorkMovement, .description: .song
        default: .album
        }
    }

    /// Written even when not shown, as before tags could be chosen.
    /// The rest are written only when they're in the user's list.
    public var writtenWhenHidden: Bool {
        switch self {
        case .title, .album, .year, .trackNumber, .artist, .sortArtist, .albumArtist, .sortAlbumArtist,
             .composer, .genre, .discNumber, .compilation, .grouping, .sortAlbum: true
        default: false
        }
    }

    /// Fields whose atom is `identifier`.
    static func field(for identifier: String) -> TagField? {
        allCases.first { $0.identifiers.contains(identifier) }
    }
}

/// A tag's value, by kind. Absent tags are nil.
public enum TagValue: Sendable, Equatable {
    case text(String)
    case number(Int)
    /// "n of total"; 0 when a side isn't set.
    case pair(Int, Int)
    case flag(Bool)
}

extension Tag {
    static let genre = "itsk/%A9gen"
    static let genreNumber = "itsk/gnre"
    static let movementNumber = "itsk/%A9mvi"
    static let movementCount = "itsk/%A9mvc"
    static let int8 = "com.apple.metadata.datatype.int8"
    static let int16 = "com.apple.metadata.datatype.int16"

    /// Every atom read from source tracks: the fields' and the other
    /// album-level ones carried from track 1.
    static let known: Set<String> = Set(carried + TagField.allCases.flatMap(\.identifiers))

    /// ID3v1 genres (with Winamp's additions), for the numeric `gnre` atom,
    /// which stores the index + 1.
    static let id3Genres = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk",
        "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic",
        "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychadelic", "Rave", "Showtunes",
        "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
        "Folk", "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebob", "Latin", "Revival", "Celtic", "Bluegrass",
        "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
        "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove",
        "Satire", "Slow Jam", "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle",
        "Duet", "Punk Rock", "Drum Solo", "A capella", "Euro-House", "Dance Hall",
    ]
}

extension MetadataValue.Value {
    /// A whole number, from a number or big-endian integer bytes.
    var integer: Int? {
        switch self {
        case let .number(n): Int(n)
        case let .data(d) where (1 ... 8).contains(d.count): d.reduce(0) { $0 << 8 | Int($1) }
        case let .string(s): Int(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }
}

extension [MetadataValue] {
    func first(_ identifier: String) -> MetadataValue? { first { $0.identifier == identifier } }

    /// The value of `field` in these tags (merged fields aside).
    func value(_ field: TagField) -> TagValue? {
        switch field {
        case .genre:
            if let s = string(Tag.genre), !s.isEmpty { return .text(s) }
            if let n = first(Tag.genreNumber)?.value.integer, n >= 1, n <= Tag.id3Genres.count { return .text(Tag.id3Genres[n - 1]) }
            return nil
        case .movement:
            let n = first(Tag.movementNumber)?.value.integer ?? 0, c = first(Tag.movementCount)?.value.integer ?? 0
            return n == 0 && c == 0 ? nil : .pair(n, c)
        case .discNumber, .trackNumber:
            let p = pair(field.identifiers[0])
            return p.number == 0 && p.count == 0 ? nil : .pair(p.number, p.count)
        default:
            guard let v = first(field.identifiers[0]) else { return nil }
            switch field.kind {
            case .text: if case let .string(s) = v.value { return .text(s) } else { return nil }
            case .number: return v.value.integer.map(TagValue.number)
            case .flag: return v.value.integer.map { .flag($0 != 0) }
            case .pair: return nil
            }
        }
    }

    /// Replaces `field`'s atoms with `value`; nil, empty text, 0 or "0 of 0" removes them.
    mutating func set(_ field: TagField, _ value: TagValue?) {
        let old = field.identifiers.compactMap { first($0) }
        removeAll { field.identifiers.contains($0.identifier) }
        switch (field, value) {
        case let (.movement, .pair(n, c)?):
            if n > 0 { append(MetadataValue(identifier: Tag.movementNumber, value: .number(Double(n)), dataType: Tag.int16)) }
            if c > 0 { append(MetadataValue(identifier: Tag.movementCount, value: .number(Double(c)), dataType: Tag.int16)) }
        case let (.genre, .text(s)?):
            setString(Tag.genre, s)
        case let (_, .text(s)?):
            setString(field.identifiers[0], s)
        case let (_, .pair(n, c)?) where n > 0 || c > 0:
            append(MetadataValue(identifier: field.identifiers[0], value: .data(numberPair(n, c)), dataType: old.first?.dataType))
        case let (_, .number(n)?) where n > 0:
            append(MetadataValue(identifier: field.identifiers[0], value: .number(Double(n)), dataType: Tag.int16))
        case let (_, .flag(on)?) where on:
            append(MetadataValue(identifier: field.identifiers[0], value: .number(1), dataType: Tag.int8))
        default:
            break
        }
    }
}
