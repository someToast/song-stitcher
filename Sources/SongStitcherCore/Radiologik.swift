import Foundation

/// Radiologik's per-track properties: a 256-byte block that Radiologik DJ
/// and Scheduler append after the end of the .m4a, ASCII `RLTP=` followed by
/// `|`-separated fields, zero-padded. Readers of the MP4 itself ignore it.
///
/// Fields (decoded by setting distinct values in DJ's Properties window):
/// times are tenths of a second, empty means 0.
public struct RadiologikProperties: Sendable, Equatable {
    public static let blockSize = 256
    static let prefix = "RLTP="

    public enum Field: Int, CaseIterable, Sendable {
        case ramp = 0, startTrim, endTrim, fadeOut, overlap, fadeIn, hint, logo, trackPrep

        /// Belongs to the start of a song (comes from the first track of a join).
        public var isIncoming: Bool { [.ramp, .startTrim, .fadeIn, .logo].contains(self) }
        /// Belongs to the end of a song (comes from the last track of a join).
        public var isOutgoing: Bool { [.endTrim, .fadeOut, .overlap, .hint].contains(self) }
    }

    /// The raw fields, in order.
    public var fields: [String]

    public init(fields: [String]) { self.fields = fields }

    public subscript(_ f: Field) -> String {
        get { f.rawValue < fields.count ? fields[f.rawValue] : "" }
        set {
            while fields.count <= f.rawValue { fields.append("") }
            fields[f.rawValue] = newValue
        }
    }

    /// A time field in seconds (nil when not a time field).
    public func seconds(_ f: Field) -> Double? {
        guard f.rawValue <= Field.fadeIn.rawValue else { return nil }
        return (Double(self[f]) ?? 0) / 10
    }

    /// Whether Track Prep has measured this track. The field starts with its
    /// five settings ("180:10:60:36:20"), which can be there on their own;
    /// anything after them is results (loudness).
    public var hasTrackPrepResults: Bool {
        self[.trackPrep].split(separator: ":", omittingEmptySubsequences: false).dropFirst(5).contains { !$0.isEmpty }
    }

    /// Parses a block's text; nil if it isn't one.
    public init?(text: String) {
        guard text.hasPrefix(Self.prefix) else { return nil }
        fields = text.dropFirst(Self.prefix.count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    }

    /// Reads the block at the end of `url`, if there is one.
    public static func read(from url: URL) throws -> RadiologikProperties? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size >= UInt64(blockSize) else { return nil }
        try handle.seek(toOffset: size - UInt64(blockSize))
        guard let data = try handle.read(upToCount: blockSize) else { return nil }
        let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return RadiologikProperties(text: text)
    }

    /// Properties for a joined file: the start of the first song and the end
    /// of the last. Track Prep's settings and results (loudness gain) are
    /// left out: they were measured on one song, so re-run Track Prep on the
    /// joined file. Nil when neither track has properties.
    public static func joined(first: RadiologikProperties?, last: RadiologikProperties?) -> RadiologikProperties? {
        guard first != nil || last != nil else { return nil }
        // Same shape as the block DJ writes for a file it hasn't prepped.
        var out = RadiologikProperties(fields: Array(repeating: "", count: 11))
        for f in Field.allCases {
            if f.isIncoming, let first { out[f] = first[f] }
            if f.isOutgoing, let last { out[f] = last[f] }
        }
        return out
    }

    /// The text of the block (without padding).
    public var text: String { Self.prefix + fields.joined(separator: "|") }

    /// The 256 bytes to append. Fields that don't fit are shortened from the
    /// hint, which is free text.
    public func block() -> Data {
        var copy = self
        var bytes = Data(copy.text.utf8)
        while bytes.count >= Self.blockSize, !copy[.hint].isEmpty {
            copy[.hint] = String(copy[.hint].dropLast())
            bytes = Data(copy.text.utf8)
        }
        bytes = bytes.prefix(Self.blockSize - 1)
        return bytes + Data(count: Self.blockSize - bytes.count)
    }

    /// Appends the block to the end of `url`.
    ///
    /// Some tag readers (Radiologik's own among them) let the last tag run
    /// on to the end of the file, so the block would show up in it (seen as
    /// "AlbumRLTP=…"). Files from ffmpeg and iTunes end their tags with a
    /// `free` padding box, which absorbs the block harmlessly; files from
    /// AVAssetWriter don't, so add one first.
    func append(to url: URL) throws {
        try Self.padTagsAtEnd(url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: block())
    }

    static let paddingSize = 64

    /// If the file ends with moov › udta › meta, puts a `free` box at the
    /// end of meta (after ilst) and grows the three boxes to hold it.
    /// Nothing moves: moov comes after the audio data, so no offsets change.
    static func padTagsAtEnd(_ url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()

        func header(at offset: UInt64) throws -> (size: UInt64, type: String)? {
            try handle.seek(toOffset: offset)
            guard let h = try handle.read(upToCount: 8), h.count == 8 else { return nil }
            var size = h.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if size == 1 {  // 64-bit size follows (mdat usually)
                guard let big = try handle.read(upToCount: 8), big.count == 8 else { return nil }
                size = big.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            }
            return (size, String(decoding: h.suffix(4), as: UTF8.self))
        }
        /// The child of [start, stop) that ends exactly at `stop`, if it is `type`.
        func lastChild(_ start: UInt64, _ stop: UInt64, _ type: String) throws -> UInt64? {
            var o = start
            while o + 8 <= stop {
                guard let (size, t) = try header(at: o), size >= 8 else { return nil }
                if o + size == stop { return t == type ? o : nil }
                o += size
            }
            return nil
        }
        guard let moov = try lastChild(0, end, "moov"),
              let udta = try lastChild(moov + 8, end, "udta"),
              let meta = try lastChild(udta + 8, end, "meta"),
              (try lastChild(meta + 12, end, "free")) == nil   // already padded
        else { return }

        for box in [moov, udta, meta] {
            guard let (size, _) = try header(at: box), size > 1, size + UInt64(paddingSize) <= UInt64(UInt32.max) else { return }
            let grown = UInt32(size) + UInt32(paddingSize)
            try handle.seek(toOffset: box)
            try handle.write(contentsOf: withUnsafeBytes(of: grown.bigEndian) { Data($0) })
        }
        var free = Data(withUnsafeBytes(of: UInt32(paddingSize).bigEndian) { Data($0) })
        free += Data("free".utf8)
        free += Data(count: paddingSize - 8)
        try handle.seek(toOffset: end)
        try handle.write(contentsOf: free)
    }
}
