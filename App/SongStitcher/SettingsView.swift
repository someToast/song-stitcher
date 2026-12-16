import AppKit
import SongStitcherCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Tags", systemImage: "tag") { TagsSettings() }
            Tab("Library", systemImage: "externaldrive.connected.to.line.below") { LibrarySettings() }
        }
        .frame(width: 600, height: 520)
    }
}

/// Where songs dragged from Music are opened from.
struct LibrarySettings: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        @Bindable var folder = model.musicFolder
        Form {
            Section {
                Toggle("Use alternate Music Library files", isOn: $folder.enabled)
                Text("Choose a folder of music files on a local or networked drive as a different source. Song Stitcher will try to match songs dragged from Music to the files in that folder.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent("Music folder") {
                    HStack(spacing: 8) {
                        if let url = folder.url {
                            Text(url.path).lineLimit(1).truncationMode(.middle).help(url.path)
                        } else {
                            Text("None").foregroundStyle(.secondary)
                        }
                        Button("Choose…") { choose() }
                    }
                }
                LabeledContent("Drive") {
                    HStack(spacing: 8) {
                        if folder.isConnecting {
                            ProgressView().controlSize(.small)
                            Text("Connecting…")
                        } else {
                            Circle().fill(folder.isAvailable ? Color.green : Color.secondary.opacity(0.5))
                                .frame(width: 8, height: 8)
                            Text(folder.url == nil ? "No folder chosen" : folder.isAvailable ? "Connected" : "Not connected")
                        }
                        if folder.url != nil, !folder.isAvailable {
                            Button("Connect") { Task { await folder.connect() } }
                                .disabled(folder.isConnecting)
                        }
                    }
                }
                if let error = folder.connectError, !folder.isAvailable {
                    Text(error).font(.caption).foregroundStyle(.orange)
                } else {
                    Text("Connects by itself when you drag songs from Music.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!folder.enabled)
        }
        .formStyle(.grouped)
        .onAppear { folder.refresh() }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose Music Folder"
        panel.message = "Choose the folder that holds your music, organized by Music as Artist › Album › Song."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = model.musicFolder.url ?? URL(filePath: "/Volumes", directoryHint: .isDirectory)
        if panel.runModal() == .OK, let url = panel.url { model.musicFolder.choose(url) }
    }
}

/// Which tags the tags section shows, and in what order: drag between the
/// columns, or within Your Tags to reorder. Double-click moves a tag across.
struct TagsSettings: View {
    @Environment(StitchModel.self) private var model

    private var available: [TagField] { TagField.allCases.filter { !model.tagFields.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                TagColumn(title: "Your Tags", caption: "Shown in this order", fields: model.tagFields, ordered: true,
                          drop: { field, index in insert(field, at: index) },
                          doubleClick: { field in model.tagFields.removeAll { $0 == field } })
                TagColumn(title: "Available Tags", caption: "Not shown", fields: available, ordered: false,
                          drop: { field, _ in model.tagFields.removeAll { $0 == field } },
                          doubleClick: { field in model.tagFields.append(field) })
            }
            HStack(alignment: .top) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    AlwaysWrittenMark()
                    Text("These tags are always written, regardless of visibility.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                Spacer(minLength: 16)
                Button("Restore Defaults") { model.tagFields = TagField.defaults }
                    .disabled(model.tagFields == TagField.defaults)
            }
        }
        .padding(20)
    }

    /// Puts `field` at `index` in Your Tags, moving it if it's already there.
    private func insert(_ field: TagField, at index: Int) {
        var list = model.tagFields
        var at = index
        if let old = list.firstIndex(of: field) {
            list.remove(at: old)
            if old < at { at -= 1 }
        }
        list.insert(field, at: min(max(at, 0), list.count))
        if list != model.tagFields { model.tagFields = list }
    }
}

/// One column of tags. Each row can be dragged; dropping on a row puts the
/// tag above or below it (by which half), dropping below the rows puts it
/// at the end. An unordered column takes drops anywhere.
private struct TagColumn: View {
    let title: String
    let caption: String
    let fields: [TagField]
    let ordered: Bool
    let drop: (TagField, Int) -> Void
    let doubleClick: (TagField) -> Void

    /// Where a dragged tag would land, for the insertion line.
    @State private var target: Int?
    @State private var columnTargeted = false

    private static let rowHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(fields.enumerated()), id: \.element) { index, field in
                        row(field, index: index)
                    }
                }
                .overlay(alignment: .topLeading) { insertionLine }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(columnTargeted && !ordered ? Color.accentColor : Color(nsColor: .separatorColor),
                                  lineWidth: columnTargeted && !ordered ? 2 : 1)
            }
            // Anywhere that isn't a row (all the space below a short list)
            // puts the tag at the end.
            .dropDestination(for: String.self) { items, _ in
                accept(items, at: fields.count)
            } isTargeted: { columnTargeted = $0 }
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ field: TagField, index: Int) -> some View {
        HStack(spacing: 6) {
            // Every row keeps the symbol's space, so the names line up.
            AlwaysWrittenMark().opacity(field.writtenWhenHidden ? 1 : 0).accessibilityHidden(!field.writtenWhenHidden)
            Text(field.label)
        }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
            .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
            .contentShape(Rectangle())
            .help(field.summary)
            .onTapGesture(count: 2) { doubleClick(field) }
            .draggable(field.rawValue) {
                Text(field.label)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
            }
            .dropDestination(for: String.self) { items, location in
                accept(items, at: location.y > Self.rowHeight / 2 ? index + 1 : index)
            } isTargeted: { on in
                if on { target = index } else if target == index { target = nil }
            }
    }

    /// The line showing where a drop lands, in ordered columns.
    @ViewBuilder private var insertionLine: some View {
        if ordered, let line = target ?? (columnTargeted ? fields.count : nil) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
                .offset(y: CGFloat(line) * Self.rowHeight - 1)
                .allowsHitTesting(false)
        }
    }

    private func accept(_ items: [String], at index: Int) -> Bool {
        target = nil
        let dropped = items.compactMap(TagField.init(rawValue:))
        guard !dropped.isEmpty else { return false }
        for (offset, field) in dropped.enumerated() { drop(field, index + offset) }
        return true
    }
}

/// Marks a tag that's written whether or not it's shown.
struct AlwaysWrittenMark: View {
    var body: some View {
        Image(systemName: "info.bubble.fill")
            .foregroundStyle(.orange)
            .frame(width: 16)
            .accessibilityLabel("Always written")
    }
}
