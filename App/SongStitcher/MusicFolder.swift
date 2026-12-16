import AppKit
import Observation

/// The folder with the user's own copies of their Music library (Settings →
/// Library). Songs dragged from Music are opened from here when they match. Its drive is connected when a drop needs it, or from Settings;
/// never at launch.
@MainActor @Observable
final class MusicFolder {
    var enabled: Bool { didSet { defaults.set(enabled, forKey: Key.enabled) } }
    private(set) var url: URL?
    private(set) var isAvailable = false
    private(set) var isConnecting = false
    /// Why the last connection attempt failed.
    private(set) var connectError: String?

    /// How to get the drive back, recorded whenever the folder is
    /// reachable: a bookmark (resolving it reconnects a network share with
    /// the saved login), and a local volume's UUID.
    private var bookmark: Data?
    private var volumeUUID: String?

    private let defaults = UserDefaults.standard
    private enum Key {
        static let enabled = "musicFolderEnabled"
        static let path = "musicFolderPath"
        static let bookmark = "musicFolderBookmark"
        static let uuid = "musicFolderVolumeUUID"
    }

    init() {
        enabled = defaults.bool(forKey: Key.enabled)
        url = defaults.string(forKey: Key.path).map { URL(filePath: $0, directoryHint: .isDirectory) }
        bookmark = defaults.data(forKey: Key.bookmark)
        volumeUUID = defaults.string(forKey: Key.uuid)
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    /// The volume's name ("Music Drive"), or the folder's when it isn't on one.
    var volumeName: String {
        guard let url else { return "" }
        let parts = url.pathComponents
        if parts.count > 2, parts[1] == "Volumes" { return parts[2] }
        return url.lastPathComponent
    }

    /// The folder to search, when on and chosen.
    var searchFolder: URL? { enabled ? url : nil }

    func choose(_ folder: URL) {
        url = folder
        defaults.set(folder.path, forKey: Key.path)
        connectError = nil
        refresh()
    }

    func refresh() {
        guard let url else { isAvailable = false; return }
        var isDir: ObjCBool = false
        isAvailable = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        if isAvailable { recordVolume(of: url) }
    }

    /// Mounts the folder's drive if needed. True when the folder is there.
    @discardableResult
    func connect() async -> Bool {
        refresh()
        guard !isAvailable, url != nil, !isConnecting else { return isAvailable }
        isConnecting = true
        connectError = nil
        defer { isConnecting = false }
        // A network share: the folder's bookmark, or the Finder's recent servers.
        // A network share reconnects through the folder's bookmark.
        if let bookmark {
            await Self.resolve(bookmark)
            refresh()
            if isAvailable { return true }
        }
        if let volumeUUID {
            connectError = await Self.mountLocal(volumeUUID)
        } else if bookmark == nil {
            connectError = "Song Stitcher hasn't seen “\(volumeName)” connected yet. Connect to it once in the Finder; after that, Connect works on its own."
        } else {
            connectError = "Couldn't reach “\(volumeName)”. Check that its server is on."
        }
        refresh()
        if !isAvailable, connectError == nil { connectError = "The drive connected, but the folder isn't on it." }
        if isAvailable { connectError = nil }
        return isAvailable
    }

    private func recordVolume(of url: URL) {
        if let mark = try? url.bookmarkData() {
            bookmark = mark
            defaults.set(mark, forKey: Key.bookmark)
        }
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeUUIDStringKey])
        if values?.volumeIsLocal == true, let uuid = values?.volumeUUIDString {
            volumeUUID = uuid
            defaults.set(uuid, forKey: Key.uuid)
        }
    }

    /// Resolving a bookmark to a network share mounts it, using the login
    /// in the keychain. Off the main thread: it can take a few seconds.
    private static func resolve(_ bookmark: Data) async {
        await Task.detached {
            var stale = false
            _ = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
        }.value
    }

    /// Mounts an attached local volume by UUID. Returns an error message, or nil.
    private static func mountLocal(_ uuid: String) async -> String? {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(filePath: "/usr/sbin/diskutil")
            p.arguments = ["mount", uuid]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return "Couldn't run diskutil." }
            p.waitUntilExit()
            return p.terminationStatus == 0 ? nil : "The drive isn't attached."
        }.value
    }
}

