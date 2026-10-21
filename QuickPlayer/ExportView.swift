import SwiftUI
import AVFoundation
import Photos

/// File › Export As: writes the edited movie to the library at the chosen resolution.
struct ExportView: View {
    let model: PlayerModel
    @Environment(MediaLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var preset: ExportPreset = .audioOnly
    @State private var hevc = false
    @State private var phase = Phase.choosing
    @State private var exportTask: Task<Void, Never>?
    @State private var photos = PhotosState.idle

    private enum Phase {
        case choosing, exporting(Double), done(URL), failed(String)
    }

    private enum PhotosState: Equatable {
        case idle, saving, saved, failed(String)
    }

    private var isExporting: Bool {
        if case .exporting = phase { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle("Export As")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isDone ? "Done" : "Cancel") {
                            exportTask?.cancel()
                            dismiss()
                        }
                    }
                }
        }
        .interactiveDismissDisabled(isExporting)
        .onAppear {
            preset = model.exportPresets.first { $0 != .audioOnly } ?? .audioOnly
        }
    }

    private var isDone: Bool {
        if case .done = phase { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .choosing:
            Section("Resolution") {
                Picker("Resolution", selection: $preset) {
                    ForEach(model.exportPresets) { preset in
                        HStack {
                            Text(preset.rawValue)
                            Spacer()
                            if let size = preset.outputSize(for: model.displaySize) {
                                Text("\(Int(size.width)) × \(Int(size.height))")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .tag(preset)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            if preset.supportsHEVC {
                Section {
                    Picker("Format", selection: $hevc) {
                        Text("Greater Compatibility (H.264)").tag(false)
                        Text("Smaller File Size (HEVC)").tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Format")
                } footer: {
                    Text("HEVC files are about half the size, but some older devices and apps can't play them.")
                }
            }
            Section {
                Button("Export") { start() }
                    .frame(maxWidth: .infinity)
                    .disabled(model.exportPresets.isEmpty)
            } footer: {
                if model.isEdited {
                    Text("Your trims, rotations and added clips are included. The original file isn't changed.")
                }
            }

        case .exporting(let progress):
            Section {
                ProgressView(value: progress) {
                    Text("Exporting \(preset.rawValue)…")
                } currentValueLabel: {
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                }
                Button("Stop Export", role: .destructive) { exportTask?.cancel() }
            }

        case .done(let url):
            Section {
                Label("Saved “\(url.lastPathComponent)” next to the original.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                ShareLink(item: url) {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
                if preset != .audioOnly {
                    Button {
                        Task { await saveToPhotos(url) }
                    } label: {
                        switch photos {
                        case .idle: Label("Save to Photos", systemImage: "photo.badge.plus")
                        case .saving: Label("Saving…", systemImage: "hourglass")
                        case .saved: Label("Saved to Photos", systemImage: "checkmark")
                        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle")
                        }
                    }
                    .disabled(photos == .saving || photos == .saved)
                }
            }

        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Button("Try Again") { phase = .choosing }
            }
        }
    }

    private func start() {
        let (asset, videoComposition) = model.exportAsset()
        let audioOnly = preset == .audioOnly
        let presetName = preset.presetName(hevc: hevc && preset.supportsHEVC)
        guard let session = AVAssetExportSession(asset: asset, presetName: presetName) else {
            phase = .failed("This movie can't be exported as \(preset.rawValue).")
            return
        }
        if !audioOnly { session.videoComposition = videoComposition }
        let url = library.uniqueURL(named: audioOnly ? model.title : "\(model.title) (\(preset.rawValue))",
                                    ext: audioOnly ? "m4a" : "mov",
                                    in: model.sourceURL.deletingLastPathComponent())
        phase = .exporting(0)
        exportTask = Task {
            let progress = Task {
                for await state in session.states(updateInterval: 0.1) {
                    if case .exporting(let p) = state { phase = .exporting(p.fractionCompleted) }
                }
            }
            defer { progress.cancel() }
            do {
                try await session.export(to: url, as: audioOnly ? .m4a : .mov)
                library.reload()
                phase = .done(url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                phase = Task.isCancelled || error is CancellationError ? .choosing : .failed(error.localizedDescription)
            }
        }
    }

    private func saveToPhotos(_ url: URL) async {
        photos = .saving
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            photos = .failed("Allow access in Settings › QuickPlayer › Photos")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            photos = .saved
        } catch {
            photos = .failed(error.localizedDescription)
        }
    }
}
