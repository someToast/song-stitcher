import AudioToolbox
import AVFoundation
import Observation
import SongStitcherCore

/// Loops a preview clip, with a playhead that can be moved and scrubbed.
/// A new clip replaces the playing one at the end of the current pass, so
/// changes are heard on the next loop without a click.
@MainActor @Observable
final class LoopPlayer {
    private(set) var isPlaying = false
    private(set) var isScrubbing = false
    /// Where the head rests while stopped or being dragged, 0…1.
    private(set) var parkedPosition: Double = 0

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private var format: AVAudioFormat?
    @ObservationIgnored private var current: AVAudioPCMBuffer?
    /// Player sample time at which a pass of the loop began (may be
    /// negative when playback started part-way into the clip).
    @ObservationIgnored private var passStart: AVAudioFramePosition = 0
    @ObservationIgnored private var wasPlayingBeforeScrub = false
    @ObservationIgnored private var lastGrain = ContinuousClock.now
    /// How far behind the engine's render time the speakers are, in clip
    /// frames: the device's presentation latency plus one I/O buffer.
    @ObservationIgnored private var outputLatency: AVAudioFramePosition = 0
    /// Where the current play started in the clip, so the head waits there
    /// until that audio is actually heard.
    @ObservationIgnored private var startFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var startSampleTime: AVAudioFramePosition = 0

    static let grainSeconds = 0.08

    init() {
        engine.attach(node)
    }

    var hasClip: Bool { current != nil }

    /// Where the head is, 0…1: moving while playing, parked otherwise.
    var position: Double {
        guard isPlaying, !isScrubbing, let current, current.frameLength > 0, let rendered = sampleTime else { return parkedPosition }
        let length = AVAudioFramePosition(current.frameLength)
        let heard = rendered - outputLatency
        // Until the first new audio reaches the speakers, stay where play began.
        if heard < startSampleTime { return Double(startFrame) / Double(length) }
        var played = (heard - passStart) % length
        if played < 0 { played += length }
        return Double(played) / Double(length)
    }

    private var sampleTime: AVAudioFramePosition? {
        guard let nodeTime = node.lastRenderTime, let t = node.playerTime(forNodeTime: nodeTime) else { return nil }
        return t.sampleTime
    }

    // MARK: Clips

    /// Sets the clip to loop. While playing it takes over at the end of the
    /// current pass; while stopped it just becomes the next thing to play.
    func load(_ clip: PreviewClip) {
        guard let buffer = makeBuffer(clip) else { return }
        guard isPlaying, !isScrubbing, buffer.format == format, let old = current, let now = sampleTime else {
            if isPlaying, !isScrubbing { current = buffer; play(from: position) } else { current = buffer }
            return
        }
        let oldLength = AVAudioFramePosition(old.frameLength)
        let passes = max(0, (now - passStart) / oldLength) + 1
        passStart += passes * oldLength
        node.scheduleBuffer(buffer, at: nil, options: [.loops, .interruptsAtLoop])
        current = buffer
    }

    func clear() {
        stop()
        current = nil
        parkedPosition = 0
    }

    // MARK: Transport

    /// Starting the loop always begins at the start of the range.
    func play() { play(from: 0) }

    /// Starts looping from `fraction` of the clip.
    func play(from fraction: Double) {
        guard let current else { return }
        prepare(current.format)
        do { if !engine.isRunning { try engine.start() } } catch { return }
        let length = AVAudioFramePosition(current.frameLength)
        let start = AVAudioFramePosition(min(max(fraction, 0), 0.999) * Double(length))
        let wasRunning = node.isPlaying
        let now = wasRunning ? (sampleTime ?? 0) : 0
        // The rest of this pass, then the whole clip looping.
        if start > 0, let rest = slice(current, from: Int(start), count: Int(length - start)) {
            node.scheduleBuffer(rest, at: nil, options: wasRunning ? [.interrupts] : [])
            node.scheduleBuffer(current, at: nil, options: [.loops])
        } else {
            node.scheduleBuffer(current, at: nil, options: wasRunning ? [.loops, .interrupts] : [.loops])
        }
        passStart = now - start
        startFrame = start
        startSampleTime = now
        outputLatency = measureLatency(sampleRate: current.format.sampleRate)
        if !wasRunning { node.play() }
        isPlaying = true
    }

    func stop() {
        if isPlaying { parkedPosition = position }
        node.stop()
        isPlaying = false
        isScrubbing = false
    }

    func toggle() { if isPlaying { stop() } else { play() } }

    /// Moves the head without dragging (a click on the waveform).
    func seek(to fraction: Double) {
        parkedPosition = min(max(fraction, 0), 1)
        if isPlaying { play(from: parkedPosition) }
    }

    // MARK: Scrubbing

    /// Dragging the head: plays short slices under it as it moves.
    func scrub(to fraction: Double) {
        guard let current else { return }
        if !isScrubbing {
            wasPlayingBeforeScrub = isPlaying
            isScrubbing = true
            prepare(current.format)
            do { if !engine.isRunning { try engine.start() } } catch { return }
            if !node.isPlaying { node.play() }
        }
        let fraction = min(max(fraction, 0), 1)
        let moved = abs(fraction - parkedPosition) * Double(current.frameLength)
        parkedPosition = fraction
        // A new slice every 40 ms at most, and only when the head moved.
        guard ContinuousClock.now - lastGrain > .milliseconds(40), moved >= 1 else { return }
        lastGrain = .now
        let n = Int(Self.grainSeconds * current.format.sampleRate)
        let start = min(Int(fraction * Double(current.frameLength)), Int(current.frameLength) - 1)
        guard let grain = slice(current, from: start, count: min(n, Int(current.frameLength) - start), fade: true) else { return }
        node.scheduleBuffer(grain, at: nil, options: [.interrupts])
    }

    /// Letting go: carry on looping from there, or stay parked.
    func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        if wasPlayingBeforeScrub {
            isPlaying = true
            play(from: parkedPosition)
        } else {
            node.stop()
            isPlaying = false
        }
    }

    // MARK: Buffers

    private func measureLatency(sampleRate: Double) -> AVAudioFramePosition {
        let out = engine.outputNode
        var frames: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var bufferSeconds = 0.0
        if let unit = out.audioUnit,
           AudioUnitGetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, &size) == noErr {
            bufferSeconds = Double(frames) / out.outputFormat(forBus: 0).sampleRate
        }
        return AVAudioFramePosition((out.presentationLatency + bufferSeconds) * sampleRate)
    }

    private func prepare(_ newFormat: AVAudioFormat) {
        guard newFormat != format else { return }
        node.stop()
        engine.stop()
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: newFormat)
        format = newFormat
    }

    private func makeBuffer(_ clip: PreviewClip) -> AVAudioPCMBuffer? {
        guard clip.frameCount > 0,
              let f = AVAudioFormat(standardFormatWithSampleRate: clip.sampleRate, channels: AVAudioChannelCount(clip.channels.count)),
              let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(clip.frameCount)) else { return nil }
        b.frameLength = AVAudioFrameCount(clip.frameCount)
        for (c, samples) in clip.channels.enumerated() {
            samples.withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress!, count: clip.frameCount) }
        }
        return b
    }

    /// A copy of part of `buffer`, optionally with 5 ms fades so scrub
    /// slices don't click.
    private func slice(_ buffer: AVAudioPCMBuffer, from start: Int, count: Int, fade: Bool = false) -> AVAudioPCMBuffer? {
        guard count > 0, let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        out.frameLength = AVAudioFrameCount(count)
        let ramp = fade ? min(count / 2, Int(0.005 * buffer.format.sampleRate)) : 0
        for c in 0 ..< Int(buffer.format.channelCount) {
            let src = buffer.floatChannelData![c] + start, dst = out.floatChannelData![c]
            dst.update(from: src, count: count)
            for i in 0 ..< ramp {
                let g = Float(i) / Float(ramp)
                dst[i] *= g
                dst[count - 1 - i] *= g
            }
        }
        return out
    }
}

/// Peak envelope of a clip for drawing: min and max per column.
struct Waveform: Equatable {
    var minima: [Float] = []
    var maxima: [Float] = []
    /// Where the join falls, 0…1.
    var joinPosition: Double = 0.5

    init() {}

    init(_ clip: PreviewClip, columns: Int = 800) {
        let n = clip.frameCount
        guard n > 0 else { return }
        let per = max(1, n / columns)
        var lo: [Float] = [], hi: [Float] = []
        var i = 0
        while i < n {
            let end = min(n, i + per)
            var mn: Float = 0, mx: Float = 0
            for ch in clip.channels {
                for k in i ..< end {
                    let v = ch[k]
                    if v < mn { mn = v }
                    if v > mx { mx = v }
                }
            }
            lo.append(mn); hi.append(mx)
            i = end
        }
        minima = lo
        maxima = hi
        joinPosition = Double(clip.joinFrame) / Double(n)
    }
}
