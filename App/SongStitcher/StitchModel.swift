import Foundation
import Observation
import SongStitcherCore

/// Everything the window shows: the tracks in order, each join's settings,
/// report and preview, the output tags and options, and the export state.
@MainActor @Observable
final class StitchModel {
    struct Item: Identifiable {
        enum State {
            case loading
            case loaded(LoadedTrack)
            case failed(String)
        }
        let id = UUID()
        let url: URL
        var state: State = .loading

        var track: LoadedTrack? { if case let .loaded(t) = state { t } else { nil } }
        var title: String { track?.info.displayTitle ?? url.deletingPathExtension().lastPathComponent }
    }

    enum ExportState {
        case idle
        case exporting
        case done(StitchResult)
        case failed(String)
    }

    private(set) var items: [Item] = []

    // Options remembered between launches.
    var mode: JoinMode = Prefs.mode { didSet { Prefs.mode = mode; rebuild() } }
    var writeCueSheet = Prefs.bool("writeCueSheet") { didSet { Prefs.set(writeCueSheet, "writeCueSheet"); rebuild() } }
    var writeChapters = Prefs.bool("writeChapters") { didSet { Prefs.set(writeChapters, "writeChapters"); rebuild() } }
    var writeRadiologik = Prefs.bool("writeRadiologik") { didSet { Prefs.set(writeRadiologik, "writeRadiologik"); rebuild() } }
    var writeSoundCheck = Prefs.bool("writeSoundCheck") { didSet { Prefs.set(writeSoundCheck, "writeSoundCheck"); rebuild() } }
    /// Loop length in seconds, centered on the join.
    var loopLength: Double = Prefs.loopLength { didSet { Prefs.loopLength = loopLength; refreshPreview() } }

    /// The tag fields shown in the tags section, in order (Settings → Tags).
    var tagFields: [TagField] = Prefs.tagFields { didSet { Prefs.tagFields = tagFields; rebuild() } }
    /// Edited tags; a field not here shows its default (merged, or track 1's).
    /// A nil value removes the tag.
    private(set) var tagEdits: [TagField: TagValue?] = [:]
    /// Replaced artwork (nil inside: removed); nil: track 1's.
    private(set) var artworkEdit: Data??
    /// The joined tags before any edits.
    private var baseMetadata: JoinedMetadata?
    /// The edited cue sheet (CR-separated), and what was generated when it was edited.
    private(set) var cueOverride: String?
    private var cueEditedFrom: String?

    /// Settings per pair of neighbouring items, so they survive reordering.
    private var joinSettings: [PairKey: JoinSettings] = [:]
    private(set) var reports: [JoinReport] = []
    private(set) var reportsAreCurrent = false
    private(set) var generatedCue = ""
    private(set) var merged: JoinedMetadata?
    private(set) var problem: String?
    /// The network drive the tracks are read from, if any.
    private(set) var networkDriveName: String?
    private(set) var exportState: ExportState = .idle

    // Join editor
    var selectedJoin = 0 { didSet { if selectedJoin != oldValue { refreshPreview() } } }
    var compareIdeal = false { didSet { refreshPreview() } }
    private(set) var waveform: Waveform?
    private(set) var previewError: String?
    let player = LoopPlayer()

    private var session: StitchSession?
    private var reportTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var currentClip: PreviewClip?
    /// The last artwork seen on track 1.
    private var rememberedArtwork: Data?
    /// Measured loudness per file, for the Sound Check estimate.
    private var loudness: [URL: Loudness] = [:]
    private var measuring: Set<URL> = []
    /// False from a settings change until its preview is loaded.
    private var clipIsCurrent = false
    /// Paused while the loop length slider is being dragged.
    private var pausedForLoopChange = false
    private var playFromStartOnNextClip = false

    struct PairKey: Hashable { let a: UUID, b: UUID }

    // MARK: Tracks

    var loadedTracks: [LoadedTrack] { items.compactMap(\.track) }
    var isLoading: Bool { items.contains { if case .loading = $0.state { true } else { false } } }
    var isReady: Bool { session != nil }
    var canExport: Bool { session != nil && !isExporting }
    var isExporting: Bool { if case .exporting = exportState { true } else { false } }
    var sampleRate: Double { loadedTracks.first?.info.format.sampleRate ?? 44100 }
    var hasRadiologikProperties: Bool { merged?.radiologik != nil }
    var joinCount: Int { max(0, items.count - 1) }
    var totalDuration: Double { loadedTracks.reduce(0) { $0 + $1.info.duration } }

    /// Adds files (folders are searched for .m4a files). Files added
    /// together are put in disc and track order once they're read.
    func add(_ urls: [URL], at index: Int? = nil) {
        let files = Self.expand(urls).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let new = files.map { Item(url: $0) }
        guard !new.isEmpty else { return }
        items.insert(contentsOf: new, at: min(index ?? items.count, items.count))
        rebuild()
        let ids = new.map(\.id)
        Task {
            await withTaskGroup(of: (UUID, Item.State).self) { group in
                for item in new {
                    group.addTask {
                        do { return (item.id, .loaded(try await LoadedTrack.load(item.url))) } catch {
                            return (item.id, .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
                        }
                    }
                }
                for await (id, state) in group {
                    if let i = items.firstIndex(where: { $0.id == id }) { items[i].state = state }
                }
            }
            sortByAlbumOrder(ids)
            rebuild()
            measureLoudness()
        }
    }

    /// Where songs dragged from Music are opened from (Settings → Library).
    let musicFolder = MusicFolder()

    /// Why some songs dragged from Music weren't added (no file on disk, or
    /// not AAC). Shown as an alert.
    var musicDropNotice: String?

    /// Adds tracks dragged from Music. With the music folder on, its drive
    /// is connected if needed and each song opens from there; songs that
    /// aren't in it open from Music's own file, if downloaded.
    func addFromMusic(_ data: [Data], at index: Int? = nil) {
        Task {
            let folder = musicFolder.searchFolder
            func resolve() async -> (found: [URL], missing: [MusicDragTrack]) {
                // The folder is often on a network volume: search off the main thread.
                await Task.detached(priority: .userInitiated) {
                    MusicDrop.resolve(data, preferring: folder.map { [$0] } ?? [], dragFolder: folder != nil)
                }.value
            }
            if folder != nil, !musicFolder.isAvailable { _ = await musicFolder.connect() }
            let (found, missing) = await resolve()
            let aac = found.filter { $0.pathExtension.lowercased() == "m4a" }
            add(aac, at: index)

            var lines: [String] = []
            if !missing.isEmpty {
                let songs = missing.map { "  \($0.displayName)" }.joined(separator: "\n")
                let why: String
                if folder == nil {
                    why = "Only in iCloud. To use your own files, turn on “Use alternate Music Library files” in Settings → Library:"
                } else if !musicFolder.isAvailable {
                    why = "Only in iCloud, and “\(musicFolder.volumeName)” isn't connected"
                        + (musicFolder.connectError.map { " (\($0))" } ?? "") + ":"
                } else {
                    why = "Only in iCloud, and not found in “\(musicFolder.url?.lastPathComponent ?? "")”:"
                }
                lines.append(why + "\n" + songs)
            }
            let other = found.filter { $0.pathExtension.lowercased() != "m4a" }
            if !other.isEmpty {
                lines.append("Not AAC (.m4a):\n" + other.map { "  \($0.lastPathComponent)" }.joined(separator: "\n"))
            }
            musicDropNotice = lines.isEmpty ? nil : lines.joined(separator: "\n\n")
        }
    }

    /// Measures tracks that have Sound Check, in the background, then
    /// refines the joined file's estimate.
    private func measureLoudness() {
        for t in loadedTracks where t.info.soundCheck != nil && loudness[t.info.url] == nil && !measuring.contains(t.info.url) {
            let url = t.info.url
            measuring.insert(url)
            Task {
                let l = try? await Loudness.measure(url)
                measuring.remove(url)
                if let l { loudness[url] = l; applyLoudness() }
            }
        }
    }

    /// Uses the measurements once every track has one.
    private func applyLoudness() {
        guard var meta = merged, !meta.soundCheck.measured else { return }
        let l = loadedTracks.compactMap { loudness[$0.info.url] }
        guard l.count == loadedTracks.count else { return }
        meta.soundCheck.refine(with: l)
        merged = meta
        if let session { Task { await session.setMetadata(meta) } }
        if writeSoundCheck, !compareIdeal { refreshPreview() }  // the loop plays at the new value
    }

    private static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                return files.filter { $0.pathExtension.lowercased() == "m4a" }
            }
            return url.pathExtension.lowercased() == "m4a" ? [url] : []
        }
    }

    /// Puts a batch of added items in disc/track order, where they sit.
    private func sortByAlbumOrder(_ ids: [UUID]) {
        let positions = items.indices.filter { ids.contains(items[$0].id) }
        guard positions.count > 1 else { return }
        let batch = positions.map { items[$0] }
        let sorted = batch.sorted { a, b in
            guard let x = a.track?.info.metadata, let y = b.track?.info.metadata,
                  x.trackNumber > 0, y.trackNumber > 0 else { return false }
            return (x.discNumber, x.trackNumber) < (y.discNumber, y.trackNumber)
        }
        for (p, item) in zip(positions, sorted) { items[p] = item }
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        rebuild()
    }

    /// Moves `id` to just before `target` (drag and drop between cards).
    func move(_ id: UUID, before target: UUID) {
        guard id != target, let from = items.firstIndex(where: { $0.id == id }),
              let to = items.firstIndex(where: { $0.id == target }) else { return }
        move(from: [from], to: to > from ? to + 1 : to)
    }

    /// Swaps the two tracks either side of a join.
    func swap(join: Int) {
        guard join + 1 < items.count else { return }
        items.swapAt(join, join + 1)
        rebuild()
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        rebuild()
    }

    func removeAll() {
        items.removeAll()
        joinSettings.removeAll()
        tagEdits.removeAll()
        artworkEdit = nil
        resetCueSheet()
        rebuild()
    }

    func issue(for item: Item) -> String? {
        switch item.state {
        case .loading: return nil
        case let .failed(message): return message
        case let .loaded(track):
            guard let first = loadedTracks.first, first.id != track.id else { return nil }
            return track.incompatibility(with: first)
        }
    }

    // MARK: Joins

    func report(for join: Int) -> JoinReport? {
        reportsAreCurrent && join < reports.count ? reports[join] : nil
    }

    func settings(for join: Int) -> JoinSettings {
        guard join + 1 < items.count else { return JoinSettings() }
        return joinSettings[PairKey(a: items[join].id, b: items[join + 1].id)] ?? JoinSettings()
    }

    func update(join: Int, _ change: (inout JoinSettings) -> Void) {
        guard join + 1 < items.count else { return }
        var s = settings(for: join)
        change(&s)
        joinSettings[PairKey(a: items[join].id, b: items[join + 1].id)] = s
        rebuild()
    }

    func ms(_ frames: Int) -> Double { Double(frames) / sampleRate * 1000 }
    func frames(_ ms: Double) -> Int { Int((ms / 1000 * sampleRate).rounded()) }

    // MARK: Session

    /// A fresh session for the current order and settings (cheap: the files
    /// are already loaded), then the join reports, cue sheet and preview.
    private func rebuild() {
        // Remember track 1's artwork, so it stays on the joined track if a
        // track without artwork moves into first place. Forgotten once the
        // list is empty.
        if items.isEmpty { rememberedArtwork = nil; loudness.removeAll() }
        if let art = items.first?.track?.info.metadata.artwork { rememberedArtwork = art }
        reportTask?.cancel()
        session = nil
        baseMetadata = nil
        networkDriveName = items.lazy.compactMap { item -> String? in
            let v = try? item.url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeNameKey])
            return v?.volumeIsLocal == false ? v?.volumeName : nil
        }.first
        reportsAreCurrent = false
        problem = nil
        if case .done = exportState { exportState = .idle }
        if case .failed = exportState { exportState = .idle }
        selectedJoin = min(selectedJoin, max(0, joinCount - 1))

        guard items.count >= 2, !isLoading else { merged = nil; clearPreview(); return }
        guard items.allSatisfy({ $0.track != nil }) else {
            merged = nil
            problem = "Remove the tracks that can't be read."
            clearPreview()
            return
        }
        let tracks = loadedTracks
        let session: StitchSession
        do { session = try StitchSession(tracks: tracks) } catch {
            merged = nil
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            clearPreview()
            return
        }
        var meta = JoinedMetadata(merging: tracks.map(\.info))
        if meta.artwork == nil, let rememberedArtwork { meta.artwork = rememberedArtwork }
        baseMetadata = meta
        applyEdits(to: &meta)
        meta.shownFields = Set(tagFields)
        meta.cueSheet = cueOverride
        meta.writeCueSheet = writeCueSheet
        meta.writeChapters = writeChapters
        meta.writeRadiologikProperties = writeRadiologik
        meta.writeSoundCheck = writeSoundCheck
        let measured = tracks.compactMap { loudness[$0.info.url] }
        if measured.count == tracks.count { meta.soundCheck.refine(with: measured) }
        merged = meta
        self.session = session

        let settings = (0 ..< tracks.count - 1).map { settings(for: $0) }
        let mode = self.mode
        reportTask = Task {
            await session.setMode(mode)
            await session.setMetadata(meta)
            for (i, s) in settings.enumerated() { await session.setJoinSettings(s, at: i) }
            guard !Task.isCancelled else { return }
            refreshPreview()
            do {
                let r = try await session.reports()
                let cue = try await session.generatedCueSheet()
                guard !Task.isCancelled, self.session === session else { return }
                reports = r
                generatedCue = cue
                reportsAreCurrent = true
            } catch {
                guard !Task.isCancelled, self.session === session else { return }
                problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    // MARK: Preview

    /// Renders the selected join (or the original tracks back to back) and swaps
    /// it into the loop.
    private func refreshPreview() {
        previewTask?.cancel()
        clipIsCurrent = false
        guard let session, selectedJoin < joinCount else { clearPreview(); return }
        let join = selectedJoin, half = loopLength / 2, ideal = compareIdeal
        previewTask = Task {
            try? await Task.sleep(for: .milliseconds(60))  // let quick edits settle
            guard !Task.isCancelled else { return }
            do {
                let raw = try await session.preview(join: join, before: half, after: half, ideal: ideal)
                guard !Task.isCancelled, self.session === session else { return }
                // Drawn and heard as Sound Check plays it; the export stays at the audio's own level.
                let gains = soundCheckGains(join: join, original: ideal)
                let clip = Self.window(raw, half: half).applyingGains(before: gains.before, after: gains.after)
                currentClip = clip
                waveform = Waveform(clip)
                previewError = nil
                player.load(clip)
                clipIsCurrent = true
                if playFromStartOnNextClip {
                    playFromStartOnNextClip = false
                    player.play(from: 0)
                }
            } catch {
                guard !Task.isCancelled else { return }
                previewError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// What Sound Check does to each side of a join in the loop: nothing
    /// when its switch is off.
    private func soundCheckGains(join: Int, original: Bool) -> (before: Double, after: Double) {
        guard writeSoundCheck, let merged else { return (0, 0) }
        return merged.soundCheck.playbackGains(join: join, original: original)
    }

    /// "SC original −5.1 dB · exported −7.0 dB (−1.9 dB shift)", or
    /// just the original when no value will be written. Nil without one.
    func soundCheckText(track: Int) -> String? {
        guard let sc = merged?.soundCheck, sc.trackGains.indices.contains(track), let original = sc.trackGains[track] else { return nil }
        // Whole tenths, so the shift always matches the two values shown.
        func tenths(_ v: Double) -> Int { Int((v * 10).rounded()) }
        func db(_ t: Int) -> String { (t < 0 ? "−" : t > 0 ? "+" : "") + String(format: "%.1f dB", Double(abs(t)) / 10) }
        let text = "SC original \(db(tenths(original)))"
        guard writeSoundCheck, let exported = sc.combined?.gainDB else { return text }
        return text + " · exported \(db(tenths(exported))) (\(db(tenths(exported) - tenths(original))) shift)"
    }

    /// Cuts the clip to exactly `half` seconds either side of the join.
    private static func window(_ clip: PreviewClip, half: Double) -> PreviewClip {
        let n = Int(half * clip.sampleRate)
        let start = max(0, clip.joinFrame - n), end = min(clip.frameCount, clip.joinFrame + n)
        return PreviewClip(sampleRate: clip.sampleRate, channels: clip.channels.map { Array($0[start ..< end]) }, joinFrame: clip.joinFrame - start)
    }

    private func clearPreview() {
        previewTask?.cancel()
        currentClip = nil
        waveform = nil
        player.clear()
    }

    /// Dragging the loop length slider or scrubbing a trim: pause until the
    /// mouse is released, then start the new loop from its beginning.
    func pauseForEditing(_ editing: Bool) {
        if editing {
            guard player.isPlaying else { return }
            player.stop()
            pausedForLoopChange = true
        } else if pausedForLoopChange {
            pausedForLoopChange = false
            if clipIsCurrent { player.play(from: 0) } else { playFromStartOnNextClip = true }
        }
    }

    func togglePlay() {
        playFromStartOnNextClip = false
        pausedForLoopChange = false
        player.toggle()
    }

    // MARK: Output

    /// A field's value in the joined file.
    func tagValue(_ field: TagField) -> TagValue? { merged?.value(field) }

    /// What a field holds when it isn't edited: merged from the songs, or
    /// track 1's. (Sort artist follows an edited artist.)
    func defaultTagValue(_ field: TagField) -> TagValue? {
        guard var meta = baseMetadata else { return nil }
        applyEdits(to: &meta, except: field)
        return meta.value(field)
    }

    func isEdited(_ field: TagField) -> Bool { tagEdits.keys.contains(field) }

    /// Sets a field; setting it back to its default clears the edit.
    func setTag(_ field: TagField, _ value: TagValue?) {
        if value == defaultTagValue(field) { tagEdits.removeValue(forKey: field) } else { tagEdits[field] = .some(value) }
        rebuild()
    }

    func revertTag(_ field: TagField) {
        tagEdits.removeValue(forKey: field)
        rebuild()
    }

    /// Replaces the artwork (nil removes it).
    func setArtwork(_ data: Data?) {
        artworkEdit = .some(data)
        rebuild()
    }

    func revertArtwork() {
        artworkEdit = nil
        rebuild()
    }

    var artworkIsEdited: Bool { artworkEdit != nil }

    private func applyEdits(to meta: inout JoinedMetadata, except skipped: TagField? = nil) {
        // In catalog order, so the artist is set before the sort artist.
        for field in TagField.allCases where field != skipped {
            if let edit = tagEdits[field] { meta.setValue(field, edit) }
        }
        if let artworkEdit { meta.artwork = artworkEdit }
    }

    /// The cue sheet as shown (lines separated by newlines).
    var cueSheetText: String { (cueOverride ?? generatedCue).replacingOccurrences(of: "\r", with: "\n") }
    var cueIsEdited: Bool { cueOverride != nil }
    /// The song times changed after the cue sheet was edited.
    var cueIsStale: Bool { cueOverride != nil && reportsAreCurrent && cueEditedFrom != generatedCue }

    func setCueSheet(_ text: String) {
        let cr = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        if cr == generatedCue { resetCueSheet(); return }
        if cueOverride == nil { cueEditedFrom = generatedCue }
        cueOverride = cr
        rebuild()
    }

    func resetCueSheet() {
        cueOverride = nil
        cueEditedFrom = nil
        rebuild()
    }

    var defaultFileName: String { merged?.fileName ?? "Joined.m4a" }
    var defaultFolder: URL? { items.first?.url.deletingLastPathComponent() }

    func export(to url: URL) async {
        guard let session else { return }
        player.stop()
        reportTask?.cancel()
        exportState = .exporting
        let settings = (0 ..< items.count - 1).map { settings(for: $0) }
        do {
            await session.setMode(mode)
            if let merged { await session.setMetadata(merged) }
            for (i, s) in settings.enumerated() { await session.setJoinSettings(s, at: i) }
            // The save panel has already asked about replacing.
            let result = try await session.export(to: url, overwrite: true)
            reports = result.joins
            reportsAreCurrent = true
            exportState = .done(result)
        } catch {
            exportState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func dismissExportResult() { exportState = .idle }
}

/// Options remembered between launches.
enum Prefs {
    static var defaults: UserDefaults { .standard }

    static func bool(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
    static func set(_ value: Bool, _ key: String) { defaults.set(value, forKey: key) }

    static var mode: JoinMode {
        get { JoinMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .bridge }
        set { defaults.set(newValue.rawValue, forKey: "mode") }
    }

    /// The tag fields shown, in order.
    static var tagFields: [TagField] {
        get {
            guard let names = defaults.stringArray(forKey: "tagFields") else { return TagField.defaults }
            return names.compactMap(TagField.init(rawValue:))
        }
        set { defaults.set(newValue.map(\.rawValue), forKey: "tagFields") }
    }

    static var loopLength: Double {
        get { let v = defaults.double(forKey: "loopLength"); return v > 0 ? v : 4 }
        set { defaults.set(newValue, forKey: "loopLength") }
    }
}
