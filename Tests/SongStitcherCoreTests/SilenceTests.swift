import Foundation
import Testing
@testable import SongStitcherCore

@Suite("Silence and warnings")
struct SilenceTests {
    /// A ends at full level; B starts with 150 ms of silence, then continues
    /// the same chirp, like a badly ripped segue.
    func gappedPair(in dir: URL) throws -> (URL, URL) {
        let ref = Fixture.chirp(frames: 300_000)
        let gap = Int(0.150 * Fixture.sampleRate)
        let a = dir.appendingPathComponent("a.m4a"), b = dir.appendingPathComponent("b.m4a")
        try Fixture.encode(Fixture.slice(ref, 0 ..< 150_000), to: a)
        let rest = Fixture.slice(ref, 150_000 ..< 300_000)
        try Fixture.encode(rest.map { [Float](repeating: 0, count: gap) + $0 }, to: b)
        return (a, b)
    }

    @Test("Warnings point out an abrupt ending and leading silence")
    func warnings() async throws {
        let dir = try Fixture.folder()
        let (a, b) = try gappedPair(in: dir)
        let session = try await StitchSession(urls: [a, b])
        let report = try await session.reports()[0]
        #expect(report.warnings.contains(.firstEndsAbruptly))
        #expect(report.warnings.contains { if case let .secondStartsWithSilence(ms) = $0 { ms > 120 && ms < 160 } else { false } })
    }

    @Test("Silence trimming cuts the gap, keeping the margin")
    func trimsSilence() async throws {
        let dir = try Fixture.folder()
        let (a, b) = try gappedPair(in: dir)
        let session = try await StitchSession(urls: [a, b])
        await session.setJoinSettings(JoinSettings(silenceTrim: SilenceTrim()), at: 0)
        let report = try await session.reports()[0]
        let cutMS = Double(report.silenceCutFromSecond) / Fixture.sampleRate * 1000
        #expect(cutMS > 115 && cutMS < 145, "cut \(cutMS) ms")
        #expect(report.silenceCutFromFirst == 0)
        #expect(!report.warnings.contains { if case .secondStartsWithSilence = $0 { true } else { false } })

        let out = dir.appendingPathComponent("joined.m4a")
        let result = try await session.export(to: out)
        let decoded = try Decode.audioFile(out)
        // No stretch of 10 ms below -40 dBFS around the join any more
        let join = result.songs[1].startFrame
        var quietest = 1.0
        for start in stride(from: join - 4410, to: join + 4410, by: 441) {
            let w = decoded[0][start ..< start + 441]
            quietest = min(quietest, sqrt(w.map { Double($0 * $0) }.reduce(0, +) / 441))
        }
        #expect(quietest > 0.01, "a gap remains (quietest 10 ms: \(quietest))")
    }

    @Test("Silence trimming is per join")
    func perJoin() async throws {
        let dir = try Fixture.folder()
        let (a, b) = try gappedPair(in: dir)
        let session = try await StitchSession(urls: [a, b, b])
        await session.setJoinSettings(JoinSettings(silenceTrim: SilenceTrim()), at: 1)
        let reports = try await session.reports()
        #expect(reports[0].silenceCutFromSecond == 0)
        #expect(reports[1].silenceCutFromSecond > 0)
    }
}
