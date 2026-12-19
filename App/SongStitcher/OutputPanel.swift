import AppKit
import SongStitcherCore
import SwiftUI
import UniformTypeIdentifiers

/// The joined file's tags, cue sheet and options, with Export.
struct OptionsArea: View {
    @Environment(StitchModel.self) private var model
    var export: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Form {
                    Section {
                        ArtworkWell()
                        ForEach(model.tagFields) { TagRow(field: $0) }
                        if model.tagFields.isEmpty {
                            Text("Choose the tags to show in Settings → Tags.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
                .frame(maxWidth: .infinity)

                Form {
                    Section {
                        Toggle("Cue sheet in Lyrics", isOn: $model.writeCueSheet)
                            .help("Write each song's start time, artist and title in the Lyrics tag")
                        if model.writeCueSheet { CueSheetEditor() }
                        Toggle("Chapter markers", isOn: $model.writeChapters)
                            .help("Add a chapter for each song, for players that support them")
                    }
                    Section {
                        Toggle("Radiologik track properties", isOn: $model.writeRadiologik)
                            .disabled(!model.hasRadiologikProperties)
                            .help("Copy the start settings from the first track and the end settings from the last")
                        if let r = model.merged?.radiologik, model.writeRadiologik {
                            Text("Ramp \(t(r, .ramp)), start trim \(t(r, .startTrim)), fade in \(t(r, .fadeIn)) from track 1; overlap \(t(r, .overlap)), end trim \(t(r, .endTrim)), fade out \(t(r, .fadeOut)) from the last.")
                                .font(.caption).foregroundStyle(.secondary)
                            if model.merged?.dropsTrackPrep == true {
                                Text("Radiologik’s Track Prep loudness isn’t carried over. Run Track Prep on the exported file if you use it.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else if !model.hasRadiologikProperties {
                            Text("The first and last tracks have no Radiologik properties.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        SoundCheckRow()
                    }
                    Section {
                        Picker("Join mode", selection: $model.mode) {
                            Text("Bridge").tag(JoinMode.bridge)
                            Text("Exact").tag(JoinMode.exact)
                        }
                        .pickerStyle(.segmented)
                        .help("Bridge plays seamlessly everywhere, including Radiologik. Exact is fully lossless, but Radiologik plays a hiccup at the join.")
                        Text(model.mode == .bridge
                             ? "Re-encodes about 0.1 s at each join so it plays seamlessly everywhere."
                             : "Fully lossless, but only Music and Quick Look play the joins smoothly.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                .frame(maxWidth: .infinity)
            }
            .disabled(!model.isReady)

            Divider()
            HStack {
                Image(systemName: "doc").foregroundStyle(.secondary)
                Text(model.defaultFileName)
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .help("Suggested file name. You can change it when you export.")
                Spacer()
                Button("Export…", action: export)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut("e")
                    .help("Save the joined file (⌘E). Your original files aren't changed.")
                    .disabled(!model.canExport)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func t(_ r: RadiologikProperties, _ f: RadiologikProperties.Field) -> String {
        String(format: "%.1f", r.seconds(f) ?? 0)
    }
}

/// The cue sheet that will go into Lyrics, editable.
struct CueSheetEditor: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: Binding(get: { model.cueSheetText }, set: { model.setCueSheet($0) }))
                .font(.system(.callout, design: .monospaced))
                .frame(minHeight: 54, maxHeight: 90)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .help("Click to edit what goes in the Lyrics tag")
            HStack {
                if model.cueIsStale {
                    Label("Song times changed since you edited this.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    // Blank while generated; the line keeps its height so editing doesn't shift things.
                    Text("Edited").foregroundStyle(.secondary).opacity(model.cueIsEdited ? 1 : 0)
                }
                Spacer()
                if model.cueIsEdited {
                    Button("Reset") { model.resetCueSheet() }.controlSize(.small)
                        .help("Discard your edits and use the generated cue sheet")
                }
            }
            .font(.caption)
        }
    }
}

/// One tag of the joined file: shows its default (merged, or track 1's)
/// until edited, with a way back.
struct TagRow: View {
    @Environment(StitchModel.self) private var model
    let field: TagField

    private enum Part { case value, number, count }
    @FocusState private var focus: Part?

    var body: some View {
        HStack {
            editor.help(field.summary)
            if model.isEdited(field) {
                Button("Revert", systemImage: "arrow.uturn.backward") { model.revertTag(field) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help(field == .trackNumber ? "Go back to the album's track count + 1" : "Go back to the value from the songs")
            }
        }
    }

    @ViewBuilder private var editor: some View {
        let value = model.tagValue(field)
        switch field.kind {
        case .text:
            LabeledContent(field.label) {
                TextField(field.label, text: Binding(
                    get: { if case let .text(s)? = value { s } else { "" } },
                    set: { model.setTag(field, .text($0)) }
                ), prompt: Text("None"))
                .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing)
                // A fixed ideal width keeps long values on the label's line.
                .frame(minWidth: 80, idealWidth: 160, maxWidth: .infinity)
                .focused($focus, equals: .value)
                .focusRing(focus == .value)
            }
        case .number:
            LabeledContent(field.label) {
                TextField(field.label, value: Binding<Int?>(
                    get: { if case let .number(n)? = value { n } else { nil } },
                    set: { model.setTag(field, $0.map(TagValue.number)) }
                ), format: .number.grouping(.never), prompt: Text("None"))
                .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing)
                // A fixed ideal width keeps long values on the label's line.
                .frame(minWidth: 80, idealWidth: 160, maxWidth: .infinity)
                .focused($focus, equals: .value)
                .focusRing(focus == .value)
            }
        case .pair:
            let (n, c): (Int, Int) = if case let .pair(n, c)? = value { (n, c) } else { (0, 0) }
            LabeledContent(field.label) {
                HStack(spacing: 8) {
                    TextField("Number", value: Binding<Int?>(get: { n > 0 ? n : nil }, set: { model.setTag(field, .pair($0 ?? 0, c)) }),
                              format: .number.grouping(.never), prompt: Text("–"))
                        .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                        .frame(width: 40)
                        .focused($focus, equals: .number)
                        .focusRing(focus == .number)
                    Text("of").foregroundStyle(.secondary)
                    TextField("Count", value: Binding<Int?>(get: { c > 0 ? c : nil }, set: { model.setTag(field, .pair(n, $0 ?? 0)) }),
                              format: .number.grouping(.never), prompt: Text("–"))
                        .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                        .frame(width: 40)
                        .focused($focus, equals: .count)
                        .focusRing(focus == .count)
                }
                .labelsHidden()
            }
        case .flag:
            Toggle(field.label, isOn: Binding(
                get: { if case let .flag(on)? = value { on } else { false } },
                set: { model.setTag(field, .flag($0)) }))
        }
    }
}

extension View {
    /// The system's focus ring, drawn around a borderless field or a well.
    func focusRing(_ shown: Bool, cornerRadius: CGFloat = 4) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius + 3)
                .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                .padding(-4)
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}

/// The joined file's artwork: track 1's unless an image is dropped on it.
struct ArtworkWell: View {
    @Environment(StitchModel.self) private var model
    @State private var targeted = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Artwork")
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Artwork(data: model.merged?.artwork, size: 64)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .opacity(targeted ? 1 : 0)
                }
                .onDrop(of: [.image, .fileURL], isTargeted: $targeted) { providers in
                    loadImage(providers)
                }
                // Click to select it; then Delete removes, ⌘C copies, ⌘V replaces.
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .focusRing(focused, cornerRadius: 8)
                .onTapGesture { focused = true }
                .onDeleteCommand { if model.merged?.artwork != nil { model.setArtwork(nil) } }
                .onCopyCommand {
                    guard let data = model.merged?.artwork else { return [] }
                    let item = NSItemProvider()
                    item.registerDataRepresentation(for: data.starts(with: [0x89, 0x50]) ? .png : .jpeg) { done in
                        done(data, nil); return nil
                    }
                    return [item]
                }
                .onPasteCommand(of: [.image, .fileURL]) { providers in _ = loadImage(providers) }
                .contextMenu {
                    Button("Choose Image…") { choose() }
                    Button("Remove Artwork") { model.setArtwork(nil) }
                        .disabled(model.merged?.artwork == nil)
                    if model.artworkIsEdited {
                        Button("Use Track 1's Artwork") { model.revertArtwork() }
                    }
                }
                .help("Drop or paste an image to replace the artwork. Right-click for more options.")
            if model.artworkIsEdited {
                Button("Use Track 1's Artwork", systemImage: "arrow.uturn.backward") { model.revertArtwork() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Go back to track 1's artwork")
            }
        }
    }

    private var caption: String {
        if model.artworkIsEdited { return model.merged?.artwork == nil ? "Removed" : "Replaced" }
        return model.merged?.artwork == nil ? "None. Drop an image here." : "From track 1"
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url, let data = Self.coverData(url) else { return }
        model.setArtwork(data)
    }

    private func loadImage(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadDataRepresentation(for: .fileURL) { data, _ in
                guard let url = data.flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }), let cover = Self.coverData(url) else { return }
                Task { @MainActor in model.setArtwork(cover) }
            }
        } else {
            _ = provider.loadDataRepresentation(for: .image) { data, _ in
                guard let data, let cover = Self.coverData(data) else { return }
                Task { @MainActor in model.setArtwork(cover) }
            }
        }
        return true
    }

    /// JPEG or PNG as is; other images converted to JPEG.
    nonisolated static func coverData(_ url: URL) -> Data? {
        (try? Data(contentsOf: url)).flatMap(coverData)
    }

    nonisolated static func coverData(_ data: Data) -> Data? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        guard let rep = NSBitmapImageRep(data: data) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }
}

/// Exporting, then the result.
struct ExportSheet: View {
    @Environment(StitchModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            switch model.exportState {
            case .idle:
                EmptyView()
            case .exporting:
                ProgressView("Joining…").padding()
            case let .done(result):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.green)
                Text("Exported \(result.url.lastPathComponent)").font(.headline).multilineTextAlignment(.center)
                Text(detail(result)).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.url]) }
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            case let .failed(message):
                Image(systemName: "xmark.octagon.fill").font(.system(size: 40)).foregroundStyle(.red)
                Text("Couldn't export").font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(minWidth: 360)
        .interactiveDismissDisabled(model.isExporting)
    }

    private func detail(_ r: StitchResult) -> String {
        var s = "\(r.songs.count) songs, \(Format.duration(r.duration))"
        if r.mode == .bridge { s += String(format: ", %.3f%% re-encoded", r.reencodedFraction * 100) }
        else { s += ", lossless (edit list)" }
        return s
    }
}

/// Sound Check: the tracks' values averaged by length, with a caution when
/// a track has none or they're far apart.
struct SoundCheckRow: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let sc = model.merged?.soundCheck
        let help = "Write one Sound Check value for the whole file, and use Sound Check in the loop and waveform. The audio itself isn't changed."
        // Laid out by hand so the warning can have its own tooltip.
        HStack(spacing: 6) {
            Text("Sound Check").help(help)
            if model.writeSoundCheck, let sc, sc.needsCaution {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    .help(sc.missing ? "A track has no Sound Check value, so none will be written"
                          : String(format: "The songs' values are %.1f dB apart, so one may sound too quiet or too loud in the joined file", sc.spreadDB))
            }
            Spacer()
            Toggle("Sound Check", isOn: $model.writeSoundCheck).labelsHidden().help(help)
        }
        .disabled(sc?.anyPresent != true)
        if let sc, model.writeSoundCheck {
            Text(detail(sc)).font(.caption).foregroundStyle(.secondary)
        } else if sc?.anyPresent != true {
            Text("The tracks have no Sound Check values. Set them with iVolume after joining.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func detail(_ sc: SoundCheckSummary) -> String {
        let titles = model.loadedTracks.map(\.info.displayTitle)
        guard let c = sc.combined else {
            let none = zip(titles, sc.trackGains).filter { $0.1 == nil }.map(\.0)
            return "Not written: \(none.joined(separator: ", ")) has none. Run iVolume on the joined file."
        }
        var text = "\(db(c.gainDB)) dB from " + sc.trackGains.map { db($0 ?? 0) }.joined(separator: " and ")
            + (sc.measured ? ", weighted by each song's loud passages." : ". Measuring the songs…")
        let moves = zip(titles, sc.shifts).compactMap { t, s -> String? in
            guard let s, abs(s) >= 0.5 else { return nil }
            return String(format: "%@ %.1f dB %@", t, abs(s), s < 0 ? "quieter" : "louder")
        }
        if !moves.isEmpty { text += " Plays " + moves.joined(separator: ", ") + " than on its own." }
        if sc.needsCaution, !sc.missing { text += String(format: " The tracks are %.1f dB apart.", sc.spreadDB) }
        return text
    }

    private func db(_ v: Double) -> String { String(format: "%+.1f", v) }
}
