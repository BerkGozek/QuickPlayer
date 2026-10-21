import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable

struct MediaItem: Identifiable, Hashable {
    let url: URL
    let added: Date
    let size: Int64

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var isAudioOnly: Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true }
}

/// How far into a file playback got. Positions are in the file's own timeline.
struct PlaybackProgress: Codable, Equatable {
    var position: Double
    var duration: Double
    var finished: Bool

    /// Under 5 seconds counts as not started, so a quick peek doesn't leave a progress bar behind.
    var isInProgress: Bool { !finished && position >= 5 && duration > 0 }
    var fraction: Double { finished ? 1 : duration > 0 ? min(max(position / duration, 0), 1) : 0 }
    var remaining: Double { max(0, duration - position) }

    /// Counts as finished near the end (the last 5%, at most 30 s), so end credits don't keep it "in progress".
    static func isFinished(position: Double, duration: Double) -> Bool {
        duration > 0 && duration - position <= max(1, min(30, duration * 0.05))
    }
}

struct FolderItem: Identifiable, Hashable {
    let url: URL
    let added: Date

    var id: URL { url }
    var name: String { url.lastPathComponent }
}

enum SortKey: String, CaseIterable, Identifiable {
    case name = "Name", added = "Date Added", opened = "Recently Opened", size = "Size", kind = "Kind"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .name: "textformat"
        case .added: "calendar"
        case .opened: "clock"
        case .size: "internaldrive"
        case .kind: "square.grid.2x2"
        }
    }
}

/// Every movie and audio file the app knows about lives in its Documents folder, which is visible in
/// Files → On My iPhone → QuickPlayer. Folders are real directories there, so they show up in Files too.
/// Files opened from elsewhere are copied in, so they keep playing after the original's access
/// permission runs out.
@Observable
final class MediaLibrary {
    /// Every media file, in every folder.
    private(set) var items: [MediaItem] = []
    /// Every folder below the root.
    private(set) var folders: [FolderItem] = []
    /// When each file was last played, keyed by its path relative to the root. Kept outside the files
    /// so sorting by it doesn't need to touch them.
    private(set) var lastOpened: [String: Date]
    /// Where playback got to in each file, keyed the same way.
    private(set) var progress: [String: PlaybackProgress]
    let root = URL.documentsDirectory

    private static let lastOpenedKey = "lastOpened"
    private static let progressKey = "playbackProgress"

    init() {
        lastOpened = UserDefaults.standard.dictionary(forKey: Self.lastOpenedKey) as? [String: Date] ?? [:]
        progress = UserDefaults.standard.data(forKey: Self.progressKey)
            .flatMap { try? JSONDecoder().decode([String: PlaybackProgress].self, from: $0) } ?? [:]
        reload()
    }

    func reload() {
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey, .contentTypeKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }
        var items: [MediaItem] = []
        var folders: [FolderItem] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            let added = values.creationDate ?? .distantPast
            if values.isDirectory == true {
                // iOS's own drop-off folder for files sent from other apps; not something the user made.
                if enumerator.level == 1, url.lastPathComponent == "Inbox" {
                    enumerator.skipDescendants()
                    continue
                }
                folders.append(FolderItem(url: url, added: added))
            } else if values.contentType?.conforms(to: .audiovisualContent) == true {
                items.append(MediaItem(url: url, added: added, size: Int64(values.fileSize ?? 0)))
            }
        }
        self.items = items
        self.folders = folders
    }

    // MARK: Browsing

    func items(in folder: URL) -> [MediaItem] {
        let parent = Self.key(folder)
        return items.filter { Self.key($0.url.deletingLastPathComponent()) == parent }
    }

    func subfolders(of folder: URL) -> [FolderItem] {
        let parent = Self.key(folder)
        return folders.filter { Self.key($0.url.deletingLastPathComponent()) == parent }
    }

    /// Number of files and folders directly inside a folder.
    func childCount(of folder: URL) -> Int {
        items(in: folder).count + subfolders(of: folder).count
    }

    /// Number of media files anywhere below a folder.
    func fileCount(below folder: URL) -> Int {
        let prefix = Self.key(folder) + "/"
        return items.filter { Self.key($0.url).hasPrefix(prefix) }.count
    }

    func isRoot(_ folder: URL) -> Bool { Self.key(folder) == Self.key(root) }

    func contains(_ url: URL) -> Bool { Self.key(url).hasPrefix(Self.key(root) + "/") }

    /// Path below the root, e.g. "Trips/2026". Empty for the root itself.
    func relativePath(_ url: URL) -> String {
        let full = Self.key(url), base = Self.key(root)
        return full.count > base.count ? String(full.dropFirst(base.count + 1)) : ""
    }

    func sortedItems(in folder: URL, by key: SortKey, ascending: Bool) -> [MediaItem] {
        items(in: folder).sorted { a, b in
            let result = compare(a, b, by: key)
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    /// Folders always come first, like Finder. They follow the chosen order for name and date keys,
    /// and stay A to Z for size and kind.
    func sortedSubfolders(of folder: URL, by key: SortKey, ascending: Bool) -> [FolderItem] {
        let byDate = key == .added || key == .opened
        let followsOrder = byDate || key == .name
        return subfolders(of: folder).sorted { a, b in
            var result = byDate ? Self.compare(a.added, b.added) : .orderedSame
            if result == .orderedSame { result = a.name.localizedStandardCompare(b.name) }
            return followsOrder && !ascending ? result == .orderedDescending : result == .orderedAscending
        }
    }

    private func compare(_ a: MediaItem, _ b: MediaItem, by key: SortKey) -> ComparisonResult {
        let primary: ComparisonResult
        switch key {
        case .name:
            primary = a.name.localizedStandardCompare(b.name)
        case .added:
            primary = Self.compare(a.added, b.added)
        case .opened:
            primary = Self.compare(lastOpened(a.url) ?? .distantPast, lastOpened(b.url) ?? .distantPast)
        case .size:
            primary = Self.compare(a.size, b.size)
        case .kind:
            // Movies before audio, then by file type
            let kind = Self.compare(a.isAudioOnly ? 1 : 0, b.isAudioOnly ? 1 : 0)
            primary = kind != .orderedSame ? kind
                : Self.compare(a.url.pathExtension.lowercased(), b.url.pathExtension.lowercased())
        }
        return primary != .orderedSame ? primary : a.name.localizedStandardCompare(b.name)
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    func lastOpened(_ url: URL) -> Date? { lastOpened[relativePath(url)] }

    func markOpened(_ url: URL) {
        guard contains(url) else { return }
        lastOpened[relativePath(url)] = .now
        saveLastOpened()
    }

    // MARK: Progress

    func progress(_ url: URL) -> PlaybackProgress? { progress[relativePath(url)] }

    func saveProgress(_ url: URL, position: Double, duration: Double) {
        guard contains(url), duration > 0, position.isFinite else { return }
        let finished = PlaybackProgress.isFinished(position: position, duration: duration)
        let previous = progress(url)
        // Rewatching something already finished keeps it marked as watched unless you stop partway through again.
        progress[relativePath(url)] = PlaybackProgress(
            position: finished ? 0 : position, duration: duration,
            finished: finished || (previous?.finished == true && position < 5))
        saveProgressStore()
    }

    /// Mark as Watched / Unwatched. Folders apply to every file inside them.
    func setFinished(_ urls: [URL], _ finished: Bool) {
        for file in files(in: urls) {
            let key = relativePath(file)
            if finished {
                progress[key] = PlaybackProgress(position: 0, duration: progress[key]?.duration ?? 0, finished: true)
            } else {
                progress[key] = nil
            }
        }
        saveProgressStore()
    }

    /// The selected files plus every file inside the selected folders.
    func files(in urls: [URL]) -> [URL] {
        let keys = urls.map(Self.key)
        return items.map(\.url).filter { file in
            let key = Self.key(file)
            return keys.contains { key == $0 || key.hasPrefix($0 + "/") }
        }
    }

    // MARK: Adding files

    /// Brings a file from Files, Photos or another app into a folder. Files already in the library are returned as-is.
    @discardableResult
    func importFile(at source: URL, into folder: URL? = nil, move: Bool = false) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        if contains(source) { return source }
        var destination = uniqueURL(named: source.deletingPathExtension().lastPathComponent, ext: source.pathExtension,
                                    in: folder ?? root)
        if move {
            try FileManager.default.moveItem(at: source, to: destination)
        } else {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        // Copies keep the original's creation date; reset it so the import sorts as new.
        var values = URLResourceValues()
        values.creationDate = .now
        try? destination.setResourceValues(values)
        reload()
        return destination
    }

    /// QuickTime-style names, e.g. "Movie Recording 2026-10-21 at 14.03.22.mov".
    func newRecordingURL(_ kind: String, ext: String, in folder: URL? = nil) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return uniqueURL(named: "\(kind) \(formatter.string(from: .now))", ext: ext, in: folder ?? root)
    }

    func uniqueURL(named base: String, ext: String, in folder: URL? = nil) -> URL {
        let folder = folder ?? root
        func make(_ name: String) -> URL {
            let url = folder.appendingPathComponent(name)
            return ext.isEmpty ? url : url.appendingPathExtension(ext)
        }
        var url = make(base)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = make("\(base) \(n)")
            n += 1
        }
        return url
    }

    // MARK: Organizing

    @discardableResult
    func createFolder(named name: String, in parent: URL) throws -> URL {
        let cleaned = Self.clean(name).isEmpty ? "New Folder" : Self.clean(name)
        let url = uniqueURL(named: cleaned, ext: "", in: parent)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        reload()
        return url
    }

    /// Renames a file (keeping its extension) or a folder.
    func rename(_ url: URL, to name: String) throws {
        let cleaned = Self.clean(name)
        let isFolder = Self.isDirectory(url)
        let current = isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        guard !cleaned.isEmpty, cleaned != current else { return }
        let destination = uniqueURL(named: cleaned, ext: isFolder ? "" : url.pathExtension, in: url.deletingLastPathComponent())
        try FileManager.default.moveItem(at: url, to: destination)
        migrateMetadata(from: url, to: destination)
        reload()
    }

    /// Moves a file or folder (with everything in it) into another folder.
    func move(_ url: URL, to folder: URL) throws {
        guard contains(url), isRoot(folder) || contains(folder) else { return }
        guard Self.key(url.deletingLastPathComponent()) != Self.key(folder) else { return }
        guard !(Self.key(folder) + "/").hasPrefix(Self.key(url) + "/") else {
            throw LibraryError("A folder can't be moved into itself.")
        }
        let isFolder = Self.isDirectory(url)
        let destination = uniqueURL(named: isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent,
                                    ext: isFolder ? "" : url.pathExtension, in: folder)
        try FileManager.default.moveItem(at: url, to: destination)
        migrateMetadata(from: url, to: destination)
        reload()
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        let old = relativePath(url)
        lastOpened = lastOpened.filter { $0.key != old && !$0.key.hasPrefix(old + "/") }
        progress = progress.filter { $0.key != old && !$0.key.hasPrefix(old + "/") }
        saveLastOpened()
        saveProgressStore()
        reload()
    }

    /// Folders the given files/folders could be moved into: the root plus every folder, minus their
    /// current parent and (for folders) themselves and everything inside them.
    func moveTargets(for urls: [URL]) -> [URL] {
        let sources = urls.map(Self.key)
        let parents = Set(urls.map { Self.key($0.deletingLastPathComponent()) })
        let all = [root] + folders.map(\.url).sorted { relativePath($0).localizedStandardCompare(relativePath($1)) == .orderedAscending }
        return all.filter { folder in
            let key = Self.key(folder)
            return !parents.contains(key) && !sources.contains { key == $0 || key.hasPrefix($0 + "/") }
        }
    }

    // MARK: Helpers

    /// Keeps "last opened" and progress attached to a file (or a folder's contents) after a rename or move.
    private func migrateMetadata(from old: URL, to new: URL) {
        let oldPath = relativePath(old), newPath = relativePath(new)
        func rekey<Value>(_ dictionary: [String: Value]) -> [String: Value] {
            var updated: [String: Value] = [:]
            for (path, value) in dictionary {
                if path == oldPath {
                    updated[newPath] = value
                } else if path.hasPrefix(oldPath + "/") {
                    updated[newPath + path.dropFirst(oldPath.count)] = value
                } else {
                    updated[path] = value
                }
            }
            return updated
        }
        lastOpened = rekey(lastOpened)
        progress = rekey(progress)
        saveLastOpened()
        saveProgressStore()
    }

    private func saveProgressStore() {
        UserDefaults.standard.set(try? JSONEncoder().encode(progress), forKey: Self.progressKey)
    }

    private func saveLastOpened() {
        UserDefaults.standard.set(lastOpened, forKey: Self.lastOpenedKey)
    }

    /// Comparable form of a file URL. The enumerator can hand back "/private/var/…" for "/var/…", so resolve symlinks.
    private static func key(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }
}

struct LibraryError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A video picked in Photos, copied to a temporary file the library then moves in.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
