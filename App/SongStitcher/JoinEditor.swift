import AppKit
import SongStitcherCore
import SwiftUI

/// The selected join: its waveform, the loop, and the trims, heard live.
struct JoinEditor: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let join = model.selectedJoin
        VStack(alignment: .leading, spacing: 10) {
            if model.joinCount == 0 {
                Text("Add another track to make a join.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                header(join)
                WaveformView()
                    .frame(height: 110)
                transport
                adjustments(join)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func header(_ join: Int) -> some View {
        let a = model.items[join].title, b = model.items[join + 1].title
        let settings = model.settings(for: join)
        // The trims sit centred on the waveform's join line; the title takes
        // the room to their left.
        return GeometryReader { geo in
            let half = TrimControls.sideWidth + TrimControls.iconWidth / 2
            let x = min(max((model.waveform?.joinPosition ?? 0.5) * geo.size.width, half), geo.size.width - half)
            ZStack(alignment: .leading) {
                Text(JoinTitle.fit(prefix: model.joinCount > 1 ? "Join \(join + 1): " : "", a, b, width: x - half - 12))
                    .font(.headline).lineLimit(1)
                    .help("\(a) → \(b)")
                TrimControls(
                    endMS: Int(model.ms(settings.trimEndFrames).rounded()),
                    startMS: Int(model.ms(settings.trimStartFrames).rounded()),
                    endHelp: "the end of \(a)", startHelp: "the start of \(b)",
                    setEnd: { v in model.update(join: join) { $0.trimEndFrames = model.frames(Double(v)) } },
                    setStart: { v in model.update(join: join) { $0.trimStartFrames = model.frames(Double(v)) } },
                    editing: { model.pauseForEditing($0) })
                .position(x: x, y: geo.size.height / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        .frame(height: 28)
    }

    private var transport: some View {
        @Bindable var model = model
        return HStack(spacing: 14) {
            Button {
                model.togglePlay()
            } label: {
                Label(model.player.isPlaying ? "Stop" : "Loop", systemImage: model.player.isPlaying ? "stop.fill" : "play.fill")
                    .frame(minWidth: 64)
            }
            .controlSize(.large)
            .disabled(model.waveform == nil)
            .help(model.player.isPlaying ? "Stop the loop (⌘L)" : "Play the join over and over (⌘L)")

            HStack(spacing: 6) {
                Text("Loop").foregroundStyle(.secondary)
                // Snaps to 0.5 s without a step, which would draw tick marks.
                Slider(value: Binding(get: { model.loopLength }, set: { v in
                    let snapped = (v * 2).rounded() / 2
                    if snapped != model.loopLength { model.loopLength = snapped }
                }), in: 1 ... 10) { editing in
                    model.pauseForEditing(editing)
                }
                    .frame(width: 140)
                Text(String(format: "%.1f s", model.loopLength))
                    .monospacedDigit().frame(width: 40, alignment: .leading)
            }
            .help("How much to play, centered on the join")

            Picker("Listen to", selection: $model.compareIdeal) {
                Text("Joined").tag(false)
                Text("Original").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
            .help("Joined: as it will be exported. Original: the untouched tracks back to back. Each plays at its Sound Check level when Sound Check is on.")

            Spacer()
            if model.musicFolder.enabled, let drive = model.networkDriveName {
                Label {
                    Text("Using network drive “\(drive)”").foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "network").foregroundStyle(.green)
                }
                .lineLimit(1)
                    .help("The tracks are read over the network, so loading and previews can take a little longer.")
            }
            if let note = model.previewError {
                Label(note, systemImage: "exclamationmark.triangle").foregroundStyle(.red).lineLimit(1)
            }
        }
        .font(.callout)
    }

    private func adjustments(_ join: Int) -> some View {
        let s = model.settings(for: join)
        let report = model.report(for: join)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Toggle("Trim silence", isOn: Binding(
                    get: { s.silenceTrim != nil },
                    set: { on in model.update(join: join) { $0.silenceTrim = on ? SilenceTrim() : nil } }
                ))
                .toggleStyle(.checkbox)
                .help("Remove near-silence on both sides of the join")
                // Always laid out, so checking the box doesn't move anything.
                let trim = s.silenceTrim ?? SilenceTrim()
                Group {
                    LabeledSlider(label: "below", value: trim.thresholdDB, range: -80 ... -30, step: 1, unit: "dBFS") { v in
                        model.update(join: join) { $0.silenceTrim?.thresholdDB = v }
                    }
                    .help("Audio quieter than this counts as silence")
                    LabeledSlider(label: "keep", value: trim.marginMS, range: 0 ... 50, step: 1, unit: "ms") { v in
                        model.update(join: join) { $0.silenceTrim?.marginMS = v }
                    }
                    .help("How much of the silence to leave next to the music")
                }
                .opacity(s.silenceTrim == nil ? 0 : 1)
                .allowsHitTesting(s.silenceTrim != nil)
                .accessibilityHidden(s.silenceTrim == nil)
                Spacer()
                Button("Reset Join") { model.update(join: join) { $0 = JoinSettings() } }
                    .controlSize(.small)
                    .help("Clear this join's trims and silence settings")
                    .opacity(s == JoinSettings() ? 0 : 1)
                    .allowsHitTesting(s != JoinSettings())
            }
            // The summary keeps its line while a new report is worked out.
            HStack(spacing: 12) {
                if let report {
                    Text(summary(report)).foregroundStyle(.secondary)
                    ForEach(Array(notes(report).enumerated()), id: \.offset) { _, note in
                        Label(note, systemImage: "info.circle").foregroundStyle(.orange)
                    }
                } else {
                    Label(" ", systemImage: "info.circle").hidden()
                }
            }
            .font(.caption)
        }
        .font(.callout)
    }

    private func summary(_ r: JoinReport) -> String {
        func ms(_ f: Int) -> String { "\(Int(model.ms(f).rounded())) ms" }
        var parts: [String] = []
        if r.silenceCutFromFirst > 0 || r.silenceCutFromSecond > 0 {
            parts.append("silence cut: \(ms(r.silenceCutFromFirst)) + \(ms(r.silenceCutFromSecond))")
        }
        if r.reencodedFrames > 0 { parts.append("\(ms(r.reencodedFrames)) re-encoded, \(ms(r.crossfadeFrames)) crossfade") }
        else if model.mode == .exact { parts.append("lossless (Exact mode)") }
        return parts.joined(separator: " · ")
    }

    private func notes(_ r: JoinReport) -> [String] {
        r.warnings.compactMap { w in
            switch w {
            case let .loudnessStep(db):
                String(format: "The next track starts %.1f dB %@", abs(db), db > 0 ? "louder" : "quieter")
            case .firstEndsAbruptly: nil
            case let .secondStartsWithSilence(ms):
                "The next track starts with \(Int(ms)) ms of silence"
            }
        }
    }
}

/// The two trims either side of the join: [◀] end ms [▶] ┆ [◀] start ms [▶].
/// Each arrow points the way that edge moves: ◀ trims more off the end of
/// the first track, ▶ trims more off the start of the second.
struct TrimControls: View {
    static let sideWidth: CGFloat = 130
    static let iconWidth: CGFloat = 14

    let endMS: Int
    let startMS: Int
    let endHelp: String
    let startHelp: String
    let setEnd: (Int) -> Void
    let setStart: (Int) -> Void
    let editing: (Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                NudgeButton(left: true, value: endMS, moreDirection: -1, help: "Trim more off \(endHelp)", set: setEnd, editing: editing)
                Text("\(endMS) ms").monospacedDigit().help("Time trimmed off \(endHelp)")
                NudgeButton(left: false, value: endMS, moreDirection: -1, help: "Trim less off \(endHelp)", set: setEnd, editing: editing)
            }
            .frame(width: Self.sideWidth)
            Rectangle()
                .fill(.orange)
                .frame(width: 1.5, height: 22)
                .mask(VStack(spacing: 3) { ForEach(0 ..< 5, id: \.self) { _ in Rectangle().frame(height: 3) } })
                .frame(width: Self.iconWidth)
            HStack(spacing: 6) {
                NudgeButton(left: true, value: startMS, moreDirection: 1, help: "Trim less off \(startHelp)", set: setStart, editing: editing)
                Text("\(startMS) ms").monospacedDigit().help("Time trimmed off \(startHelp)")
                NudgeButton(left: false, value: startMS, moreDirection: 1, help: "Trim more off \(startHelp)", set: setStart, editing: editing)
                Spacer(minLength: 0)
            }
            .frame(width: Self.sideWidth)
        }
        .font(.callout)
    }
}

/// Click: 1 ms the way the arrow points. Shift-click: 10 ms. Drag sideways
/// to scrub (1 ms per 2 points, ×10 with Shift).
struct NudgeButton: View {
    /// Which way the arrow points (and the edge moves when clicked).
    let left: Bool
    let value: Int
    /// -1 when moving left trims more (the first track's end), +1 when
    /// moving right does (the second track's start).
    let moreDirection: Int
    let help: String
    let set: (Int) -> Void
    let editing: (Bool) -> Void

    @State private var dragStart: Int?
    @State private var scrubbing = false
    @State private var pressed = false

    static let maxMS = 5000

    var body: some View {
        Image(systemName: left ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill")
            .font(.system(size: 11))
            .frame(width: 26, height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(pressed ? 0.25 : 0.1)))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        pressed = true
                        if dragStart == nil { dragStart = value }
                        let dx = g.translation.width
                        if !scrubbing, abs(dx) > 3 {
                            scrubbing = true
                            editing(true)
                        }
                        if scrubbing, let start = dragStart {
                            let steps = Int((dx / 2).rounded(.towardZero)) * moreDirection
                            set(clamp(start + steps * unit))
                        }
                    }
                    .onEnded { _ in
                        if scrubbing {
                            editing(false)
                        } else {
                            set(clamp(value + (left ? -1 : 1) * moreDirection * unit))
                        }
                        dragStart = nil
                        scrubbing = false
                        pressed = false
                    }
            )
            .help("\(help). Click for 1 ms, Shift-click for 10 ms, or drag sideways.")
    }

    private var unit: Int { NSEvent.modifierFlags.contains(.shift) ? 10 : 1 }
    private func clamp(_ v: Int) -> Int { min(max(v, 0), Self.maxMS) }
}

struct LabeledSlider: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            // Snaps to `step` without passing it, which would draw tick marks.
            Slider(value: Binding(get: { value }, set: { v in
                let snapped = (v / step).rounded() * step
                if snapped != value { set(snapped) }
            }), in: range).frame(width: 110)
            Text("\(Int(value)) \(unit)").monospacedDigit().frame(width: 64, alignment: .leading)
        }
    }
}

/// The loop's waveform, the join line and the playhead. Press anywhere to
/// move the head there; drag to scrub.
struct WaveformView: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            content
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            guard model.waveform != nil else { return }
                            model.player.scrub(to: value.location.x / max(geo.size.width, 1))
                        }
                        .onEnded { _ in model.player.endScrub() }
                )
        }
    }

    private var content: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.background.secondary)
            if let w = model.waveform {
                Canvas { context, size in
                    let mid = size.height / 2
                    let n = w.maxima.count
                    guard n > 0 else { return }
                    var path = Path()
                    for i in 0 ..< n {
                        let x = CGFloat(i) / CGFloat(n) * size.width
                        path.move(to: CGPoint(x: x, y: mid - CGFloat(w.maxima[i]) * mid * 0.95))
                        path.addLine(to: CGPoint(x: x, y: mid - CGFloat(w.minima[i]) * mid * 0.95 + 0.5))
                    }
                    let color: Color = model.compareIdeal ? .secondary : .accentColor
                    context.stroke(path, with: .color(color), lineWidth: max(1, size.width / CGFloat(n)))
                    let jx = w.joinPosition * size.width
                    context.stroke(Path { $0.move(to: CGPoint(x: jx, y: 0)); $0.addLine(to: CGPoint(x: jx, y: size.height)) },
                                   with: .color(.orange), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                .padding(.vertical, 4)
                // Here rather than on the whole view, where it would hide the labels' own tooltips.
                .help("Click to move the playhead, or drag to scrub. Drawn at the Sound Check level when Sound Check is on.")

                VStack {
                    HStack {
                        Text(model.compareIdeal ? "Original (untouched)" : "As exported")
                        Spacer()
                        Text(String(format: "%.1f s", model.loopLength))
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .allowsHitTesting(false)

                GeometryReader { geo in
                    let jx = w.joinPosition * geo.size.width
                    ZStack(alignment: .bottomLeading) {
                        SoundCheckLabel(track: model.selectedJoin)
                            .frame(width: max(0, jx - 6), alignment: .leading)
                        SoundCheckLabel(track: model.selectedJoin + 1)
                            .frame(width: max(0, geo.size.width - jx - 6), alignment: .leading)
                            .offset(x: jx)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .bottomLeading)
                }

                Playhead()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// A track's Sound Check value, what it plays at in the exported file, and
/// the difference. Empty if the track has none.
struct SoundCheckLabel: View {
    @Environment(StitchModel.self) private var model
    let track: Int

    var body: some View {
        if let text = model.soundCheckText(track: track) {
            Text(text)
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
                .padding(.horizontal, 3).padding(.vertical, 1)
                // Keeps it readable over loud waveforms.
                .background(.background.secondary.opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
                .help("This song's own Sound Check value, the exported file's value, and the difference")
                .padding(.leading, 3).padding(.bottom, 3)
        }
    }
}

/// The head: a line with a handle, moving smoothly while the loop plays.
struct Playhead: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        // Shown only while the loop plays or the head is being dragged.
        GeometryReader { geo in
            if model.player.isPlaying || model.player.isScrubbing {
            TimelineView(.animation(paused: !model.player.isPlaying || model.player.isScrubbing)) { _ in
                let x = model.player.position * geo.size.width
                ZStack(alignment: .top) {
                    Rectangle()
                        .fill(.white)
                        .frame(width: 2)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                    Triangle()
                        .fill(.white)
                        .frame(width: 12, height: 8)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                }
                .frame(width: 12, height: geo.size.height)
                .position(x: x, y: geo.size.height / 2)
            }
            }
        }
        .allowsHitTesting(false)
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

/// "A → B" shortened to a width: the longer title is cut in the middle
/// first, then both, so neither is cut more than it has to be.
@MainActor enum JoinTitle {
    static func fit(prefix: String, _ a: String, _ b: String, width: CGFloat) -> String {
        func line(_ a: String, _ b: String) -> String { "\(prefix)\(a) → \(b)" }
        let full = line(a, b)
        guard width > 0, measure(full) > width else { return full }
        // The widest each title may be; the largest cap that fits wins.
        var lo: CGFloat = 0, hi = max(measure(a), measure(b))
        for _ in 0 ..< 14 {
            let cap = (lo + hi) / 2
            if measure(line(middle(a, cap), middle(b, cap))) <= width { lo = cap } else { hi = cap }
        }
        return line(middle(a, lo), middle(b, lo))
    }

    /// `s` cut in the middle ("Instru…Version)") to `width`, or whole if it fits.
    static func middle(_ s: String, _ width: CGFloat) -> String {
        guard measure(s) > width else { return s }
        let chars = Array(s)
        var lo = 0, hi = chars.count - 1
        while lo < hi {
            let keep = (lo + hi + 1) / 2
            if measure(cut(chars, keep)) <= width { lo = keep } else { hi = keep - 1 }
        }
        return cut(chars, max(lo, 2))
    }

    private static func cut(_ chars: [Character], _ keep: Int) -> String {
        let head = (keep + 1) / 2, tail = keep / 2
        return String(chars.prefix(head)).trimmingCharacters(in: .whitespaces) + "…"
            + String(chars.suffix(tail)).trimmingCharacters(in: .whitespaces)
    }

    private static let font = NSFont.preferredFont(forTextStyle: .headline)
    private static func measure(_ s: String) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }
}
