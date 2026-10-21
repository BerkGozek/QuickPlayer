import SwiftUI
import AVFoundation

/// File › New Audio Recording.
struct AudioRecorderView: View {
    let folder: URL
    let onDone: (URL?) -> Void
    @Environment(MediaLibrary.self) private var library
    @State private var recorder = AudioRecorder()

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                LevelMeter(levels: recorder.levels)
                    .frame(height: 140)
                    .padding(.horizontal)
                Text(Format.time(recorder.elapsed))
                    .font(.system(size: 60, weight: .light, design: .rounded).monospacedDigit())
                Text(recorder.state == .idle ? "\(recorder.quality.rawValue) quality · \(recorder.quality.detail)" : Format.bytes(recorder.fileSize))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 44) {
                    Button {
                        recorder.togglePause()
                    } label: {
                        Image(systemName: recorder.state == .paused ? "record.circle" : "pause.fill")
                            .font(.title)
                            .frame(width: 56, height: 56)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel(recorder.state == .paused ? "Resume" : "Pause")
                    .opacity(recorder.state == .idle ? 0 : 1)
                    .disabled(recorder.state == .idle)
                    RecordButton(isRecording: recorder.state != .idle) { toggle() }
                    Color.clear.frame(width: 56, height: 56)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 32)
            }
            .navigationTitle("Audio Recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { close() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Quality", selection: $recorder.quality) {
                            ForEach(AudioRecorder.Quality.allCases) { quality in
                                Text("\(quality.rawValue) (\(quality.detail))").tag(quality)
                            }
                        }
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .disabled(recorder.state != .idle)
                }
            }
            .alert("Recording Problem", isPresented: Binding(
                get: { recorder.errorMessage != nil },
                set: { if !$0 { recorder.errorMessage = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(recorder.errorMessage ?? "")
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { _ = recorder.stop() }
    }

    private func toggle() {
        if recorder.state == .idle {
            Task { await recorder.start(at: library.newRecordingURL("Audio Recording", ext: "m4a", in: folder)) }
        } else {
            let url = recorder.stop()
            library.reload()
            onDone(url)
        }
    }

    /// Closing mid-recording keeps what was recorded in the library, without opening it.
    private func close() {
        if recorder.state != .idle {
            _ = recorder.stop()
            library.reload()
        }
        onDone(nil)
    }
}

private struct LevelMeter: View {
    let levels: [Float]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 3) {
                ForEach(levels.indices, id: \.self) { i in
                    Capsule()
                        .fill(.red.opacity(0.35 + 0.65 * Double(levels[i])))
                        .frame(height: max(4, CGFloat(levels[i]) * geo.size.height))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}

@MainActor @Observable
final class AudioRecorder {
    /// Like QuickTime: High is AAC, Maximum is Apple Lossless.
    enum Quality: String, CaseIterable, Identifiable {
        case high = "High", maximum = "Maximum"
        var id: Self { self }
        var detail: String { self == .high ? "AAC" : "Apple Lossless" }

        var settings: [String: Any] {
            switch self {
            case .high:
                [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                 AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
            case .maximum:
                [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                 AVEncoderBitDepthHintKey: 24]
            }
        }
    }

    enum State { case idle, recording, paused }

    var quality = Quality.high
    var errorMessage: String?
    private(set) var state = State.idle
    private(set) var elapsed: Double = 0
    private(set) var fileSize: Int64 = 0
    private(set) var levels = [Float](repeating: 0, count: 48)

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var meterTask: Task<Void, Never>?

    func start(at url: URL) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            errorMessage = "QuickPlayer doesn't have access to the microphone. You can allow it in Settings › QuickPlayer."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let recorder = try AVAudioRecorder(url: url, settings: quality.settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                errorMessage = "The recording couldn't be started."
                return
            }
            self.recorder = recorder
            state = .recording
            startMetering()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePause() {
        guard let recorder else { return }
        if state == .recording {
            recorder.pause()
            state = .paused
        } else if state == .paused {
            recorder.record()
            state = .recording
        }
    }

    /// Finishes the file and returns it, or nil if nothing was recording.
    func stop() -> URL? {
        guard let recorder else { return nil }
        let url = recorder.url
        recorder.stop()
        self.recorder = nil
        meterTask?.cancel()
        state = .idle
        levels = levels.map { _ in 0 }
        AudioSessionConfig.usePlayback()
        return url
    }

    private func startMetering() {
        meterTask = Task {
            while !Task.isCancelled, let recorder {
                recorder.updateMeters()
                let decibels = recorder.averagePower(forChannel: 0)
                let level = state == .recording ? min(max((decibels + 50) / 50, 0), 1) : 0
                levels.removeFirst()
                levels.append(level)
                elapsed = recorder.currentTime
                if let size = try? recorder.url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    fileSize = Int64(size)
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }
}
