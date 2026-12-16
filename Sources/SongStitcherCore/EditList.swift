import Foundation

/// One audible stretch of the joined track, in media samples.
struct EditSegment {
    var mediaStart: Int64
    var duration: Int64
}

/// A parsed MP4 box. Containers we need to edit keep their children; every
/// other box keeps its payload as raw bytes.
private final class Box {
    var type: String
    var payload: Data          // leaves only
    var children: [Box]?       // containers only

    init(type: String, payload: Data = Data(), children: [Box]? = nil) {
        self.type = type; self.payload = payload; self.children = children
    }

    static let containers: Set<String> = ["moov", "trak", "edts", "mdia", "minf", "stbl"]

    func serialized() -> Data {
        var body = Data()
        if let children { for c in children { body.append(c.serialized()) } } else { body = payload }
        var out = Data()
        let size = body.count + 8
        if size > Int(UInt32.max) {
            out.appendBE(UInt32(1)); out.append(type.data(using: .isoLatin1)!); out.appendBE(UInt64(body.count + 16))
        } else {
            out.appendBE(UInt32(size)); out.append(type.data(using: .isoLatin1)!)
        }
        out.append(body)
        return out
    }

    func child(_ type: String) -> Box? { children?.first { $0.type == type } }
    func all(_ type: String) -> [Box] {
        var found: [Box] = []
        if self.type == type { found.append(self) }
        for c in children ?? [] { found += c.all(type) }
        return found
    }
}

/// Top-level boxes as (type, byte range), so untouched boxes are copied byte for byte.
private func topLevelBoxes(_ data: Data) throws -> [(type: String, range: Range<Int>)] {
    var result: [(String, Range<Int>)] = []
    var pos = 0
    while pos + 8 <= data.count {
        var size = Int(data.readBE(UInt32.self, at: pos))
        let type = String(data: data[pos + 4 ..< pos + 8], encoding: .isoLatin1)!
        if size == 1 { size = Int(data.readBE(UInt64.self, at: pos + 8)) } else if size == 0 { size = data.count - pos }
        guard size >= 8, pos + size <= data.count else { throw StitchError.invalidFile("Bad top-level MP4 box \(type) at \(pos)") }
        result.append((type, pos ..< pos + size))
        pos += size
    }
    return result
}

private func parseBoxes(_ data: Data, _ range: Range<Int>, deep: Bool) throws -> [Box] {
    var boxes: [Box] = []
    var pos = range.lowerBound
    while pos + 8 <= range.upperBound {
        var size = Int(data.readBE(UInt32.self, at: pos))
        let type = String(data: data[pos + 4 ..< pos + 8], encoding: .isoLatin1)!
        var header = 8
        if size == 1 { size = Int(data.readBE(UInt64.self, at: pos + 8)); header = 16 }
        else if size == 0 { size = range.upperBound - pos }
        guard size >= header, pos + size <= range.upperBound else { throw StitchError.invalidFile("Bad MP4 box \(type) at \(pos): size \(size), header \(header), range \(range)") }
        let body = pos + header ..< pos + size
        if deep && Box.containers.contains(type) {
            boxes.append(Box(type: type, children: try parseBoxes(data, body, deep: true)))
        } else {
            boxes.append(Box(type: type, payload: Data(data[body])))
        }
        pos += size
    }
    return boxes
}

/// Rewrites the file's audio track to play only `segments`, back to back,
/// with an MP4 edit list (Exact mode). Other tracks (chapters) are untouched.
func writeEditList(_ url: URL, _ segments: [EditSegment]) throws {
    let data = try Data(contentsOf: url)
    let top = try topLevelBoxes(data)
    guard let moovIndex = top.firstIndex(where: { $0.type == "moov" }) else { throw StitchError.invalidFile("No moov box") }
    let moovRange = top[moovIndex].range
    guard data.readBE(UInt32.self, at: moovRange.lowerBound) != 1 else { throw StitchError.invalidFile("64-bit moov header not supported") }
    let oldMoovSize = moovRange.count
    let moov = Box(type: "moov", children: try parseBoxes(data, moovRange.lowerBound + 8 ..< moovRange.upperBound, deep: true))

    // The audio track is the one whose handler type is "soun"
    let audioTrak = moov.children?.first { trak in
        guard trak.type == "trak", let hdlr = trak.child("mdia")?.child("hdlr"), hdlr.payload.count >= 12 else { return false }
        return hdlr.payload[hdlr.payload.startIndex + 8 ..< hdlr.payload.startIndex + 12] == Data("soun".utf8)
    }
    guard let mvhd = moov.child("mvhd"), let trak = audioTrak,
          let tkhd = trak.child("tkhd"), let mdhd = trak.child("mdia")?.child("mdhd") else { throw StitchError.invalidFile("Missing track header boxes") }
    let movieScale = Int64(mvhd.payload[0] == 1 ? mvhd.payload.readBE(UInt32.self, at: 20) : mvhd.payload.readBE(UInt32.self, at: 12))
    let mediaScale = Int64(mdhd.payload[0] == 1 ? mdhd.payload.readBE(UInt32.self, at: 20) : mdhd.payload.readBE(UInt32.self, at: 12))

    func toMovie(_ v: Int64) -> Int64 { (v * movieScale + mediaScale / 2) / mediaScale }

    // elst version 1 (64-bit) only if needed
    let needs64 = segments.contains { toMovie($0.duration) > Int64(UInt32.max) || $0.mediaStart > Int64(Int32.max) }
    var elst = Data()
    elst.append(needs64 ? 1 : 0); elst.append(contentsOf: [0, 0, 0])
    elst.appendBE(UInt32(segments.count))
    for s in segments {
        if needs64 { elst.appendBE(UInt64(toMovie(s.duration))); elst.appendBE(UInt64(bitPattern: s.mediaStart)) }
        else { elst.appendBE(UInt32(toMovie(s.duration))); elst.appendBE(UInt32(s.mediaStart)) }
        elst.appendBE(UInt32(0x0001_0000)) // rate 1.0
    }
    let edts = Box(type: "edts", children: [Box(type: "elst", payload: elst)])
    trak.children!.removeAll { $0.type == "edts" }
    let tkhdIndex = trak.children!.firstIndex { $0 === tkhd }!
    trak.children!.insert(edts, at: tkhdIndex + 1)

    // Track and movie durations (movie timescale) = sum of segments
    let total = toMovie(segments.reduce(0) { $0 + $1.duration })
    if tkhd.payload[0] == 1 { tkhd.payload.writeBE(UInt64(total), at: 28) } else { tkhd.payload.writeBE(UInt32(total), at: 20) }
    if mvhd.payload[0] == 1 { mvhd.payload.writeBE(UInt64(total), at: 24) } else { mvhd.payload.writeBE(UInt32(total), at: 16) }

    // If moov sits before the media data, chunk offsets move by the size change
    var newMoov = moov.serialized()
    let delta = newMoov.count - oldMoovSize
    let mdatAfter = top[(moovIndex + 1)...].contains { $0.type == "mdat" }
    if delta != 0 && mdatAfter {
        for stco in moov.all("stco") {
            let n = Int(stco.payload.readBE(UInt32.self, at: 4))
            for i in 0 ..< n { let at = 8 + 4 * i; stco.payload.writeBE(UInt32(Int(stco.payload.readBE(UInt32.self, at: at)) + delta), at: at) }
        }
        for co64 in moov.all("co64") {
            let n = Int(co64.payload.readBE(UInt32.self, at: 4))
            for i in 0 ..< n { let at = 8 + 8 * i; co64.payload.writeBE(UInt64(Int(co64.payload.readBE(UInt64.self, at: at)) + delta), at: at) }
        }
        newMoov = moov.serialized()
    }

    var out = Data()
    for (i, b) in top.enumerated() { out.append(i == moovIndex ? newMoov : data[b.range]) }
    let tmp = url.appendingPathExtension("tmp")
    try out.write(to: tmp)
    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
}

extension Data {
    func readBE<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var v: T = 0
        for i in 0 ..< MemoryLayout<T>.size { v = (v << 8) | T(self[startIndex + offset + i]) }
        return v
    }
    mutating func writeBE<T: FixedWidthInteger>(_ value: T, at offset: Int) {
        let n = MemoryLayout<T>.size
        for i in 0 ..< n { self[startIndex + offset + i] = UInt8(truncatingIfNeeded: value >> (8 * (n - 1 - i))) }
    }
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        let n = MemoryLayout<T>.size
        for i in 0 ..< n { append(UInt8(truncatingIfNeeded: value >> (8 * (n - 1 - i)))) }
    }
}
