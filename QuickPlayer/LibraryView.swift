import SwiftUI
import PhotosUI
import AVFoundation

/// Home screen: QuickTime's Open dialog, Open Recent and File › New … recording in one place,
/// organized into folders. Opening, importing and recording happen in whichever folder is showing.
struct LibraryView: View {
    enum Screen: Identifiable {
        case player(URL), movieRecording(URL), audioRecording(URL)

        var id: String {
            switch self {
            case .player(let url): "player:" + url.path
            case .movieRecording(let folder): "movie:" + folder.path
            case .audioRecording(let folder): "audio:" + folder.path
            }
        }
    }

    @Environment(MediaLibrary.self) private var library
    @State private var path: [URL] = []
    @State private var screen: Screen?
    @State private var showFiles = false
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var errorMessage: String?

    private var currentFolder: URL { path.last ?? library.root }

    var body: some View {
        NavigationStack(path: $path) {
            FolderView(folder: library.root, screen: $screen, showFiles: $showFiles, showPhotos: $showPhotos)
                .navigationDestination(for: URL.self) { folder in
                    FolderView(folder: folder, screen: $screen, showFiles: $showFiles, showPhotos: $showPhotos)
                }
        }
        .overlay {
            if importing {
                ProgressView("Importing…")
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.audiovisualContent], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importFiles(urls)
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, matching: .videos, preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            importPhotos(items)
            photoItems = []
        }
        .onChange(of: library.folders) {
            // A folder on the path was renamed, moved or deleted (here or in the Files app): back out of it.
            let existing = Set(library.folders.map(\.url.standardizedFileURL))
            if let broken = path.firstIndex(where: { !existing.contains($0.standardizedFileURL) }) {
                path.removeSubrange(broken...)
            }
        }
        .fullScreenCover(item: $screen, onDismiss: { library.reload() }) { screen in
            Group {
                switch screen {
                case .player(let url):
                    PlayerView(url: url) { self.screen = nil }
                case .movieRecording(let folder):
                    MovieRecorderView(folder: folder) { url in self.screen = url.map(Screen.player) }
                case .audioRecording(let folder):
                    AudioRecorderView(folder: folder) { url in self.screen = url.map(Screen.player) }
                }
            }
            .environment(library)
        }
        .onOpenURL { url in
            do {
                screen = .player(try library.importFile(at: url, into: currentFolder))
            } catch {
                errorMessage = "Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
        .alert("QuickPlayer", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func importFiles(_ urls: [URL]) {
        var imported: [URL] = []
        for url in urls {
            do {
                imported.append(try library.importFile(at: url, into: currentFolder))
            } catch {
                errorMessage = "Couldn't import “\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
        if imported.count == 1 { screen = .player(imported[0]) }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        let folder = currentFolder
        importing = true
        Task {
            defer { importing = false }
            var imported: [URL] = []
            for item in items {
                do {
                    if let movie = try await item.loadTransferable(type: PickedMovie.self) {
                        imported.append(try library.importFile(at: movie.url, into: folder, move: true))
                    }
                } catch {
                    errorMessage = "Couldn't import from Photos: \(error.localizedDescription)"
                }
            }
            if imported.count == 1 { screen = .player(imported[0]) }
        }
    }
}

/// One folder's contents: subfolders first, then movies, in the chosen sort order.
private struct FolderView: View {
    let folder: URL
    @Binding var screen: LibraryView.Screen?
    @Binding var showFiles: Bool
    @Binding var showPhotos: Bool

    @Environment(MediaLibrary.self) private var library
    @AppStorage("sortKey") private var sortKey = SortKey.added
    @AppStorage("sortAscending") private var ascending = false
    @State private var renaming: URL?
    @State private var newName = ""
    @State private var deleting: [URL]?
    @State private var moving: [URL]?
    @State private var creatingFolder = false
    @State private var folderName = ""
    @State private var errorMessage: String?
    @State private var isSelecting = false
    @State private var selection: Set<URL> = []

    private var isRoot: Bool { library.isRoot(folder) }

    var body: some View {
        let folders = library.sortedSubfolders(of: folder, by: sortKey, ascending: ascending)
        let items = library.sortedItems(in: folder, by: sortKey, ascending: ascending)
        let visible = folders.map(\.url) + items.map(\.url)

        Group {
            if folders.isEmpty && items.isEmpty {
                emptyState
            } else {
                grid(folders: folders, items: items)
            }
        }
        .navigationTitle(title)
        .navigationBarBackButtonHidden(isSelecting)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    let allSelected = !visible.isEmpty && selection.count == visible.count
                    Button(allSelected ? "Deselect All" : "Select All") {
                        selection = allSelected ? [] : Set(visible)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { endSelecting() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .bottomBar) { selectionActions }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Select") { isSelecting = true }
                        .disabled(visible.isEmpty)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    sortMenu
                    addMenu
                }
            }
        }
        // Drop selections that vanished (moved, deleted, or changed in the Files app).
        .onChange(of: visible) { _, now in selection.formIntersection(now) }
        .alert("New Folder", isPresented: $creatingFolder) {
            TextField("Name", text: $folderName)
            Button("Create") {
                do { try library.createFolder(named: folderName, in: folder) } catch { errorMessage = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let renaming {
                    do { try library.rename(renaming, to: newName) } catch { errorMessage = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(deleting?.count ?? 0 > 1 ? "Delete \(deleting?.count ?? 0) Items" : "Delete", role: .destructive) {
                for url in deleting ?? [] { library.delete(url) }
                endSelecting()
            }
        } message: {
            Text(deleteMessage)
        }
        .sheet(item: Binding(get: { moving.map(MoveRequest.init) }, set: { moving = $0?.urls })) { request in
            MoveSheet(urls: request.urls) { destination in
                for url in request.urls {
                    do { try library.move(url, to: destination) } catch { errorMessage = error.localizedDescription }
                }
                endSelecting()
            }
            .environment(library)
        }
        .alert("QuickPlayer", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var title: String {
        if isSelecting { return selection.isEmpty ? "Select Items" : "\(selection.count) Selected" }
        return isRoot ? "QuickPlayer" : folder.lastPathComponent
    }

    @ViewBuilder private var selectionActions: some View {
        let selected = Array(selection)
        let files = selected.filter { url in library.items.contains { $0.url == url } }
        ShareLink(items: files) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(files.isEmpty)
        Spacer()
        Button("Move", systemImage: "folder") { moving = selected }
            .disabled(selected.isEmpty)
        Spacer()
        Menu {
            Button("Mark as Watched", systemImage: "checkmark.circle") {
                library.setFinished(selected, true)
                endSelecting()
            }
            Button("Mark as Unwatched", systemImage: "circle") {
                library.setFinished(selected, false)
                endSelecting()
            }
        } label: {
            Label("Watched", systemImage: "checkmark.circle")
        }
        .disabled(selected.isEmpty)
        Spacer()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = selected }
            .disabled(selected.isEmpty)
    }

    private func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    private func startSelecting(with url: URL) {
        selection = [url]
        isSelecting = true
    }

    private func endSelecting() {
        isSelecting = false
        selection = []
    }

    private func grid(folders: [FolderItem], items: [MediaItem]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 16)], spacing: 20) {
                ForEach(folders) { sub in
                    let cell = FolderCell(folder: sub, count: library.childCount(of: sub.url)) { dropped in
                        moveDropped(dropped, into: sub.url)
                    }
                    Group {
                        if isSelecting {
                            Button { toggle(sub.url) } label: { cell }
                        } else {
                            NavigationLink(value: sub.url) { cell }
                        }
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topLeading) { selectionBadge(for: sub.url) }
                    .contextMenu {
                        if !isSelecting {
                            Button("Select", systemImage: "checkmark.circle") { startSelecting(with: sub.url) }
                            Button("Rename", systemImage: "pencil") {
                                newName = sub.name
                                renaming = sub.url
                            }
                            Button("Move to…", systemImage: "folder") { moving = [sub.url] }
                            Button("Mark All as Watched", systemImage: "checkmark.circle") { library.setFinished([sub.url], true) }
                            Button("Mark All as Unwatched", systemImage: "circle") { library.setFinished([sub.url], false) }
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = [sub.url] }
                        }
                    }
                }
                ForEach(items) { item in
                    Button {
                        if isSelecting { toggle(item.url) } else { screen = .player(item.url) }
                    } label: {
                        MediaCell(item: item, detail: detail(for: item), progress: library.progress(item.url))
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topLeading) { selectionBadge(for: item.url) }
                    .draggable(item.url)
                    .contextMenu {
                        if !isSelecting {
                            Button("Select", systemImage: "checkmark.circle") { startSelecting(with: item.url) }
                            Button("Rename", systemImage: "pencil") {
                                newName = item.name
                                renaming = item.url
                            }
                            Button("Move to…", systemImage: "folder") { moving = [item.url] }
                            let progress = library.progress(item.url)
                            let noun = item.isAudioOnly ? "Played" : "Watched"
                            if progress?.finished == true || progress?.isInProgress == true {
                                Button("Mark as Un\(noun.lowercased())", systemImage: "circle") { library.setFinished([item.url], false) }
                            }
                            if progress?.finished != true {
                                Button("Mark as \(noun)", systemImage: "checkmark.circle") { library.setFinished([item.url], true) }
                            }
                            ShareLink(item: item.url)
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = [item.url] }
                        }
                    }
                }
            }
            .padding()
            .animation(.easeOut(duration: 0.15), value: isSelecting)
        }
        .refreshable { library.reload() }
    }

    /// Checkmark over the thumbnail's corner, plus a tinted outline when picked.
    @ViewBuilder private func selectionBadge(for url: URL) -> some View {
        if isSelecting {
            let selected = selection.contains(url)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.tint, lineWidth: selected ? 3 : 0)
                    .aspectRatio(16 / 10, contentMode: .fit)
                Group {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                    } else {
                        Image(systemName: "circle")
                            .foregroundStyle(.white)
                    }
                }
                .font(.title2)
                .shadow(radius: 2)
                .padding(8)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The second line under a movie follows the sort, so the thing it's sorted by is visible.
    private func detail(for item: MediaItem) -> String {
        switch sortKey {
        case .opened:
            if let opened = library.lastOpened(item.url) {
                return "Opened " + opened.formatted(.relative(presentation: .named))
            }
            return "Never opened · \(Format.bytes(item.size))"
        case .kind:
            return "\(item.url.pathExtension.uppercased()) \(item.isAudioOnly ? "audio" : "movie") · \(Format.bytes(item.size))"
        default:
            return "\(item.added.formatted(date: .abbreviated, time: .omitted)) · \(Format.bytes(item.size))"
        }
    }

    private func moveDropped(_ urls: [URL], into destination: URL) -> Bool {
        var moved = false
        for url in urls where library.contains(url) {
            do {
                try library.move(url, to: destination)
                moved = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        return moved
    }

    @ViewBuilder private var emptyState: some View {
        if isRoot {
            ContentUnavailableView {
                Label("No Movies Yet", systemImage: "play.rectangle")
            } description: {
                Text("Open a movie or audio file, or make a new recording.")
            } actions: {
                Button("Open from Files…") { showFiles = true }
                    .buttonStyle(.borderedProminent)
                Button("Choose from Photos…") { showPhotos = true }
                Button("New Movie Recording") { screen = .movieRecording(folder) }
                Button("New Audio Recording") { screen = .audioRecording(folder) }
            }
        } else {
            ContentUnavailableView {
                Label("Empty Folder", systemImage: "folder")
            } description: {
                Text("Add movies with +, or long-press a movie elsewhere and choose Move to…")
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sortKey) {
                ForEach(SortKey.allCases) { key in
                    Label(key.rawValue, systemImage: key.systemImage).tag(key)
                }
            }
            Picker("Order", selection: $ascending) {
                Label("Ascending", systemImage: "arrow.up").tag(true)
                Label("Descending", systemImage: "arrow.down").tag(false)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort")
    }

    private var addMenu: some View {
        Menu {
            Section("Open") {
                Button("Open from Files…", systemImage: "folder") { showFiles = true }
                Button("Choose from Photos…", systemImage: "photo.on.rectangle") { showPhotos = true }
            }
            Section("New") {
                Button("New Folder", systemImage: "folder.badge.plus") {
                    folderName = ""
                    creatingFolder = true
                }
                Button("New Movie Recording", systemImage: "video") { screen = .movieRecording(folder) }
                Button("New Audio Recording", systemImage: "mic") { screen = .audioRecording(folder) }
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Open, Record or New Folder")
    }

    private func isFolder(_ url: URL) -> Bool {
        library.folders.contains { $0.url == url }
    }

    private var deleteTitle: String {
        guard let deleting else { return "" }
        guard deleting.count == 1, let url = deleting.first else { return "Delete \(deleting.count) Items?" }
        let name = isFolder(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        return "Delete “\(name)”?"
    }

    private var deleteMessage: String {
        guard let deleting else { return "" }
        let folderURLs = deleting.filter(isFolder)
        let filesInFolders = folderURLs.map { library.fileCount(below: $0) }.reduce(0, +)
        let files = deleting.count - folderURLs.count + filesInFolders
        if deleting.count == 1 {
            if folderURLs.isEmpty { return "The file is removed from this device." }
            return files == 0 ? "The folder is empty."
                : "The folder and the \(files) \(files == 1 ? "file" : "files") in it are removed from this device."
        }
        if files == 0 { return "The selected folders are empty." }
        let inside = folderURLs.isEmpty ? ""
            : ", including everything in \(folderURLs.count) \(folderURLs.count == 1 ? "folder" : "folders")"
        return "\(files) \(files == 1 ? "file" : "files")\(inside), will be removed from this device."
    }
}

private struct MoveRequest: Identifiable {
    let urls: [URL]
    var id: String { urls.map(\.path).joined(separator: "|") }
}

/// Folder picker for "Move to…": the library root plus every folder, indented by depth.
private struct MoveSheet: View {
    let urls: [URL]
    let onPick: (URL) -> Void
    @Environment(MediaLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var creatingFolder = false
    @State private var folderName = ""

    private var title: String {
        guard urls.count == 1, let url = urls.first else { return "Move \(urls.count) Items" }
        let isFolder = library.folders.contains { $0.url == url }
        return "Move “\(isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent)”"
    }

    var body: some View {
        NavigationStack {
            List(library.moveTargets(for: urls), id: \.self) { folder in
                let relative = library.relativePath(folder)
                let depth = relative.isEmpty ? 0 : relative.split(separator: "/").count
                Button {
                    dismiss()
                    onPick(folder)
                } label: {
                    Label(relative.isEmpty ? "QuickPlayer" : folder.lastPathComponent,
                          systemImage: relative.isEmpty ? "house" : "folder")
                        .padding(.leading, CGFloat(max(0, depth - 1)) * 20)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        folderName = ""
                        creatingFolder = true
                    }
                }
            }
            .alert("New Folder", isPresented: $creatingFolder) {
                TextField("Name", text: $folderName)
                Button("Create and Move") {
                    if let folder = try? library.createFolder(named: folderName, in: library.root) {
                        dismiss()
                        onPick(folder)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The folder is created at the top level of the library.")
            }
        }
    }
}

private struct FolderCell: View {
    let folder: FolderItem
    let count: Int
    let onDrop: ([URL]) -> Bool
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.secondary.opacity(isTargeted ? 0.3 : 0.12)
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    Image(systemName: isTargeted ? "folder.fill.badge.plus" : "folder.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                }
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.tint, lineWidth: isTargeted ? 3 : 0)
                }
            Text(folder.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text(count == 1 ? "1 item" : "\(count) items")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            onDrop(urls)
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.15)) { isTargeted = targeted }
        }
        .accessibilityLabel("\(folder.name), folder, \(count) items")
    }
}

private struct MediaCell: View {
    let item: MediaItem
    let detail: String
    let progress: PlaybackProgress?
    @State private var thumbnail: UIImage?
    @State private var duration: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.black
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill()
                    } else {
                        Image(systemName: item.isAudioOnly ? "waveform" : "film")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress, progress.isInProgress {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.white.opacity(0.35))
                                Rectangle().fill(.tint).frame(width: geo.size.width * progress.fraction)
                            }
                        }
                        .frame(height: 4)
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottomTrailing) {
                    if let label = timeLabel {
                        Text(label)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(6)
                            .padding(.bottom, progress?.isInProgress == true ? 4 : 0)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if progress?.finished == true {
                        Label(item.isAudioOnly ? "Played" : "Watched", systemImage: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(6)
                    }
                }
            Text(item.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .task(id: item.url) { await load() }
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityProgress)
    }

    /// Total length, or what's left once you've started watching.
    private var timeLabel: String? {
        if let progress, progress.isInProgress { return Format.time(progress.remaining) + " left" }
        guard let duration, duration.isFinite else { return nil }
        return Format.time(duration)
    }

    private var accessibilityProgress: String {
        guard let progress else { return "" }
        if progress.finished { return item.isAudioOnly ? "Played" : "Watched" }
        return progress.isInProgress ? "\(Format.time(progress.remaining)) left" : ""
    }

    private func load() async {
        let asset = AVURLAsset(url: item.url)
        duration = (try? await asset.load(.duration))?.seconds
        guard !item.isAudioOnly else { return }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let time = CMTime(seconds: min(1, (duration ?? 0) / 2), preferredTimescale: 600)
        if let image = try? await generator.image(at: time).image {
            thumbnail = UIImage(cgImage: image)
        }
    }
}
