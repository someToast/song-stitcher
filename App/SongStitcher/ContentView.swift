import AppKit
import SongStitcherCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(StitchModel.self) private var model
    @State private var showingImporter = false
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if model.items.isEmpty {
                ContentUnavailableView {
                    Label("Drop Tracks Here", systemImage: "music.note.list")
                } description: {
                    Text("Add the AAC (.m4a) tracks that segue into each other.\nThey're joined into one file that plays as a single unit.")
                } actions: {
                    Button("Add Tracks…") { showingImporter = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TracksStrip()
                Divider()
                JoinEditor()
                Divider()
                OptionsArea(export: export)
            }
        }
        .frame(minWidth: 860, minHeight: 640)
        .onDrop(of: TrackDrop.types, isTargeted: $dropTargeted) { providers in
            TrackDrop.handle(providers, model: model)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Tracks", systemImage: "plus") { showingImporter = true }
                    .help("Add .m4a tracks or a folder (⌘O)")
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.mpeg4Audio, .folder], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { model.add(urls) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .addTracks)) { _ in showingImporter = true }
        .onReceive(NotificationCenter.default.publisher(for: .exportJoined)) { _ in export() }
        .onReceive(NotificationCenter.default.publisher(for: .togglePlay)) { _ in model.togglePlay() }
        .sheet(isPresented: exportSheetShown) { ExportSheet() }
        .alert("Some songs weren't added", isPresented: musicNoticeShown) {
            Button("OK") {}
        } message: {
            Text(model.musicDropNotice ?? "")
        }
    }

    private var musicNoticeShown: Binding<Bool> {
        Binding(get: { model.musicDropNotice != nil }, set: { if !$0 { model.musicDropNotice = nil } })
    }

    private var exportSheetShown: Binding<Bool> {
        Binding(
            get: { if case .idle = model.exportState { false } else { true } },
            set: { if !$0 { model.dismissExportResult() } }
        )
    }

    private func export() {
        guard model.canExport else { return }
        let panel = NSSavePanel()
        panel.title = "Export Joined Track"
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = model.defaultFileName
        panel.directoryURL = model.defaultFolder
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if model.items.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            let alert = NSAlert()
            alert.messageText = "Choose a different file name"
            alert.informativeText = "\(url.lastPathComponent) is one of the tracks being joined."
            alert.runModal()
            return
        }
        Task { await model.export(to: url) }
    }
}

// MARK: - Tracks, side by side

struct TracksStrip: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { JoinDivider(join: index - 1) }
                    TrackCard(item: item, number: index + 1)
                }
            }
            .padding(12)
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottomLeading) {
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .padding(.horizontal, 14).padding(.bottom, 4)
            }
        }
    }
}

struct TrackCard: View {
    @Environment(StitchModel.self) private var model
    let item: StitchModel.Item
    let number: Int
    @State private var hovering = false
    @State private var dropTarget = false

    var body: some View {
        let issue = model.issue(for: item)
        HStack(spacing: 10) {
            Artwork(data: item.track?.info.metadata.artwork, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline).lineLimit(1)
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red).lineLimit(2)
                } else if let info = item.track?.info {
                    Text(info.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text("\(Format.duration(info.duration)) · \(Int((info.bitRate / 1000).rounded())) kbps")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Reading…") }
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(minWidth: 220, maxWidth: 380, minHeight: 76)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topLeading) {
            Text("\(number)")
                .font(.caption2.bold().monospacedDigit())
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.thinMaterial, in: Capsule())
                .offset(x: 4, y: 4)
        }
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button("Remove", systemImage: "xmark.circle.fill") { model.remove([item.id]) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Remove this track from the window. The file isn't deleted.")
                    .padding(6)
            }
        }
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .onHover { hovering = $0 }
        .draggable(item.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            // A card dragged onto another moves before it; files go in before it.
            for v in values {
                if let id = UUID(uuidString: v) {
                    model.move(id, before: item.id)
                } else if let url = URL(string: v), url.isFileURL, let at = model.items.firstIndex(where: { $0.id == item.id }) {
                    model.add([url], at: at)
                }
            }
            return true
        } isTargeted: { dropTarget = $0 }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            Button("Remove", role: .destructive) { model.remove([item.id]) }
        }
        .help(item.url.path)
    }
}

/// Between two cards: pick this join for the editor, or swap the tracks.
/// The join between two cards, drawn like the playhead in orange: solid
/// with a triangle top for the join being edited, dashed for the others
/// (click one to edit it).
struct JoinDivider: View {
    @Environment(StitchModel.self) private var model
    let join: Int

    var body: some View {
        let active = model.selectedJoin == join
        ZStack(alignment: .top) {
            if active {
                Rectangle().fill(.orange).frame(width: 2)
                Triangle().fill(.orange).frame(width: 12, height: 8)
            } else {
                DashedLine().stroke(.orange, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])).frame(width: 2)
            }
        }
        .frame(width: 28)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedJoin = join }
        .help(active ? "The join being edited" : "Edit join \(join + 1)")
        .accessibilityElement()
        .accessibilityLabel("Join \(join + 1)")
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.selectedJoin = join }
    }
}

struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}

// MARK: - Helpers

struct Artwork: View {
    let data: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.12))
    }
}

enum Format {
    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Drops

/// Reads a drop: files from Finder, or tracks dragged from Music (whose
/// iCloud songs are looked up on disk by the model).
enum TrackDrop {
    static let music = UTType(importedAs: MusicDrop.pasteboardType)
    static let types: [UTType] = [music, .fileURL]

    @MainActor
    static func handle(_ providers: [NSItemProvider], at index: Int? = nil, model: StitchModel) -> Bool {
        // Music puts each dragged song on its own item, with its own plist.
        let songs = providers.filter { $0.hasItemConformingToTypeIdentifier(music.identifier) }
        if !songs.isEmpty {
            let slots = Slots<Data>(count: songs.count)
            let group = DispatchGroup()
            for (i, provider) in songs.enumerated() {
                group.enter()
                _ = provider.loadDataRepresentation(for: music) { data, _ in
                    slots.set(i, data)
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                MainActor.assumeIsolated { model.addFromMusic(slots.values, at: index) }
            }
            return true
        }
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        // Keep the dropped order: each file's URL goes in its own slot.
        let slots = Slots<URL>(count: files.count)
        let group = DispatchGroup()
        for (i, provider) in files.enumerated() {
            group.enter()
            _ = provider.loadDataRepresentation(for: .fileURL) { data, _ in
                slots.set(i, data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { model.add(slots.values, at: index) }
        }
        return true
    }

    /// Results of the item loads, kept in drop order.
    private final class Slots<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T?]
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ value: T?) { lock.withLock { items[i] = value } }
        var values: [T] { lock.withLock { items.compactMap { $0 } } }
    }
}
