import SwiftUI
import AVKit

struct PlayerView: View {
    let onClose: () -> Void
    @Environment(MediaLibrary.self) private var library
    @State private var model: PlayerModel
    @State private var hudVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var fill = false
    @State private var showRemaining = false
    @State private var showInspector = false
    @State private var showExport = false
    @State private var showAppend = false
    @State private var resumedAt: Double?
    @FocusState private var focused: Bool

    private static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    init(url: URL, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _model = State(initialValue: PlayerModel(url: url))
    }

    /// Like QuickTime, controls fade away while a movie plays and come back on a tap.
    private var hudShown: Bool { hudVisible || !model.isPlaying || !model.hasVideo || model.isTrimming }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            stage
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture(count: 2) {
                    guard model.hasVideo else { return }
                    withAnimation(.easeInOut) { fill.toggle() }
                }
                .onTapGesture { toggleHUD() }
            VStack(spacing: 0) {
                topBar
                if let resumedAt {
                    resumeNotice(resumedAt)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                if model.isTrimming {
                    TrimBar(model: model)
                } else {
                    ControlBar(model: model, showRemaining: $showRemaining, poke: poke)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .opacity(hudShown ? 1 : 0)
            .allowsHitTesting(hudShown)
            .animation(.easeInOut(duration: 0.25), value: hudShown)
        }
        .statusBarHidden(!hudShown)
        .persistentSystemOverlays(hudShown ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .task {
            library.markOpened(model.sourceURL)
            await model.load()
            resume()
            // Save progress while playing, so it survives the app being closed from the app switcher.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if model.isPlaying { saveProgress() }
            }
        }
        .onDisappear {
            saveProgress()
            model.tearDown()
        }
        .onChange(of: model.isPlaying) { _, playing in
            if playing { poke() } else { hideTask?.cancel(); saveProgress() }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        // Hardware keyboard: space, ←/→ frame step, and QuickTime's J/K/L shuttle.
        .onKeyPress(.space) { model.togglePlay(); return .handled }
        .onKeyPress(.leftArrow) { model.step(by: -1); return .handled }
        .onKeyPress(.rightArrow) { model.step(by: 1); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "jklJKL"), phases: .down) { press in
            switch press.characters.lowercased() {
            case "j": model.scan(forward: false)
            case "k": model.pause()
            default: if model.isPlaying { model.scan(forward: true) } else { model.play() }
            }
            return .handled
        }
        .sheet(isPresented: $showInspector) {
            InspectorView(model: model)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showExport) {
            ExportView(model: model)
                .environment(library)
        }
        .sheet(isPresented: $showAppend) {
            AppendClipSheet(currentURL: model.sourceURL) { url in
                Task { await model.appendClip(from: url) }
            }
            .environment(library)
        }
        .alert("QuickPlayer", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    @ViewBuilder private var stage: some View {
        if let error = model.loadError {
            ContentUnavailableView("Can't Open “\(model.title)”", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if model.hasVideo {
            VideoSurface(model: model, fill: fill, transform: model.userTransform)
                .ignoresSafeArea()
        } else if model.isLoaded {
            AudioArtwork(title: model.title, isPlaying: model.isPlaying)
        } else {
            ProgressView()
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: onClose) { HUDIcon(systemImage: "xmark") }
                .accessibilityLabel("Close")
            Spacer(minLength: 0)
            VStack(spacing: 1) {
                Text(model.title)
                    .font(.headline)
                    .lineLimit(1)
                if model.isEdited {
                    Text("Edited")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            Spacer(minLength: 0)
            menu
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var menu: some View {
        Menu {
            Section("Edit") {
                Button("Trim…", systemImage: "timeline.selection") { model.beginTrim() }
                if model.hasVideo {
                    Button("Rotate Left", systemImage: "rotate.left") { model.rotate(clockwise: false) }
                    Button("Rotate Right", systemImage: "rotate.right") { model.rotate(clockwise: true) }
                    Button("Flip Horizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        model.flip(horizontal: true)
                    }
                    Button("Flip Vertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                        model.flip(horizontal: false)
                    }
                }
                Button("Add Clip to End…", systemImage: "plus.rectangle.on.rectangle") { showAppend = true }
                if model.isEdited {
                    Button("Revert to Original", systemImage: "arrow.uturn.backward") {
                        Task { await model.revert() }
                    }
                }
            }
            .disabled(!model.isLoaded)

            Section {
                Button("Export As…", systemImage: "square.and.arrow.up.on.square") { showExport = true }
                    .disabled(!model.isLoaded)
                ShareLink(item: model.sourceURL) {
                    Label(model.isEdited ? "Share Original" : "Share", systemImage: "square.and.arrow.up")
                }
            }

            Section("View") {
                Toggle("Loop", systemImage: "repeat", isOn: $model.isLooping)
                Picker(selection: $model.speed) {
                    ForEach(Self.speeds, id: \.self) { speed in
                        Text(speed == 1 ? "Normal" : "\(speed.formatted())×").tag(speed)
                    }
                } label: {
                    Label("Playback Speed", systemImage: "gauge.with.dots.needle.50percent")
                }
                .pickerStyle(.menu)
                if model.hasVideo {
                    Toggle("Fill Screen", systemImage: "arrow.up.left.and.arrow.down.right", isOn: $fill)
                }
                Button("Show Movie Inspector", systemImage: "info.circle") { showInspector = true }
            }
        } label: {
            HUDIcon(systemImage: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    /// Picks up where you left off, with a few seconds to choose Start Over instead.
    private func resume() {
        guard model.isLoaded, let saved = library.progress(model.sourceURL), saved.isInProgress,
              saved.position < model.duration - 1 else { return }
        model.seek(to: saved.position)
        withAnimation { resumedAt = saved.position }
        Task {
            try? await Task.sleep(for: .seconds(6))
            withAnimation { resumedAt = nil }
        }
    }

    private func saveProgress() {
        // Once edited, the timeline no longer matches the file, so positions would be wrong.
        guard model.isLoaded, !model.isEdited, !model.isTrimming, model.duration > 0 else { return }
        library.saveProgress(model.sourceURL, position: model.currentTime, duration: model.duration)
    }

    private func resumeNotice(_ position: Double) -> some View {
        HStack(spacing: 12) {
            Label("Resumed at \(Format.time(position))", systemImage: "clock.arrow.circlepath")
                .font(.subheadline)
            Button("Start Over") {
                model.seek(to: 0)
                withAnimation { resumedAt = nil }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .foregroundStyle(.white)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func toggleHUD() {
        if hudShown && model.isPlaying {
            hideTask?.cancel()
            hudVisible = false
        } else {
            poke()
        }
    }

    /// Shows the controls and restarts the auto-hide timer.
    private func poke() {
        hudVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, model.isPlaying, !model.isScrubbing else { return }
            hudVisible = false
        }
    }
}

/// QuickTime's floating control bar: volume, ⏪ ▶︎ ⏩, AirPlay / PiP, then the timeline.
struct ControlBar: View {
    @Bindable var model: PlayerModel
    @Binding var showRemaining: Bool
    let poke: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(spacing: 6) {
            // Phones only get the mute button; their hardware buttons set the volume.
            buttons(volumeSlider: sizeClass == .regular)
            HStack(spacing: 10) {
                Text(Format.time(model.currentTime))
                    .frame(minWidth: 44, alignment: .leading)
                Scrubber(value: model.currentTime, range: 0...max(model.duration, 0.01)) { editing in
                    if editing { model.beginScrub() } else { model.endScrub(); poke() }
                } onChange: { time in
                    model.seek(to: time)
                }
                Button {
                    showRemaining.toggle()
                } label: {
                    Text(showRemaining ? "-" + Format.time(model.duration - model.currentTime) : Format.time(model.duration))
                        .frame(minWidth: 44, alignment: .trailing)
                }
                .accessibilityLabel(showRemaining ? "Time remaining" : "Duration")
            }
            .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 20))
        .frame(maxWidth: 620)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func buttons(volumeSlider: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    model.isMuted.toggle()
                    poke()
                } label: {
                    Image(systemName: volumeIcon).frame(width: 28)
                }
                .accessibilityLabel(model.isMuted ? "Unmute" : "Mute")
                if volumeSlider {
                    Slider(value: $model.volume, in: 0...1) { _ in poke() }
                        .frame(width: 90)
                        .tint(.white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            transport

            HStack(spacing: 16) {
                RoutePicker()
                    .frame(width: 28, height: 28)
                if model.hasVideo, AVPictureInPictureController.isPictureInPictureSupported() {
                    Button {
                        model.togglePictureInPicture()
                    } label: {
                        Image(systemName: "pip.enter")
                    }
                    .accessibilityLabel("Picture in Picture")
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.title3)
        .frame(height: 44)
    }

    private var transport: some View {
        HStack(spacing: 26) {
            Button {
                model.scan(forward: false)
                poke()
            } label: {
                Image(systemName: "backward.fill")
            }
            .accessibilityLabel("Rewind")
            Button {
                model.togglePlay()
                poke()
            } label: {
                Image(systemName: model.isPlaying && model.scanRate == nil ? "pause.fill" : "play.fill")
                    .font(.largeTitle)
                    .frame(width: 40)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(model.isPlaying && model.scanRate == nil ? "Pause" : "Play")
            Button {
                model.scan(forward: true)
                poke()
            } label: {
                Image(systemName: "forward.fill")
            }
            .accessibilityLabel("Fast Forward")
        }
        .overlay(alignment: .top) {
            if let rate = model.scanRate {
                Text("\(Int(abs(rate)))×")
                    .font(.caption2.bold().monospacedDigit())
                    .offset(y: -12)
            }
        }
        .fixedSize()
    }

    private var volumeIcon: String {
        if model.isMuted || model.volume == 0 { return "speaker.slash.fill" }
        return model.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"
    }
}

/// Thin timeline that thickens while dragged.
struct Scrubber: View {
    let value: Double
    let range: ClosedRange<Double>
    let onEditingChanged: (Bool) -> Void
    let onChange: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? min(max((value - range.lowerBound) / span, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white).frame(width: fraction * geo.size.width)
            }
            .frame(height: dragging ? 9 : 5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging {
                            dragging = true
                            onEditingChanged(true)
                        }
                        let f = min(max(drag.location.x / max(geo.size.width, 1), 0), 1)
                        onChange(range.lowerBound + f * span)
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.15), value: dragging)
        .accessibilityElement()
        .accessibilityLabel("Playhead")
        .accessibilityValue(Format.time(value))
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 5.0 : -5.0
            onChange(min(max(value + delta, range.lowerBound), range.upperBound))
        }
    }
}

struct HUDIcon: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
    }
}

struct AudioArtwork: View {
    let title: String
    let isPlaying: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform")
                .font(.system(size: 64, weight: .light))
                .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                .frame(width: 160, height: 160)
                .background(.white.opacity(0.08), in: .rect(cornerRadius: 34))
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .foregroundStyle(.white)
        .padding(.bottom, 120)
    }
}

struct AppendClipSheet: View {
    let currentURL: URL
    let onPick: (URL) -> Void
    @Environment(MediaLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(library.items) { item in
                Button {
                    dismiss()
                    onPick(item.url)
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(item.name + (item.url == currentURL ? " (this movie)" : ""))
                            let folder = library.relativePath(item.url.deletingLastPathComponent())
                            if !folder.isEmpty {
                                Text(folder).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: item.isAudioOnly ? "waveform" : "film")
                    }
                }
            }
            .overlay {
                if library.items.isEmpty {
                    ContentUnavailableView("Nothing to Add", systemImage: "film.stack",
                                           description: Text("Import a movie into the library first."))
                }
            }
            .navigationTitle("Add Clip to End")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
