import SwiftUI
@preconcurrency import AVFoundation

/// File › New Movie Recording.
struct MovieRecorderView: View {
    let folder: URL
    let onDone: (URL?) -> Void
    @Environment(MediaLibrary.self) private var library
    @State private var recorder = MovieRecorder()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(recorder: recorder)
                .ignoresSafeArea()
            if case .unavailable(let message) = recorder.status {
                ContentUnavailableView("Camera Unavailable", systemImage: "video.slash", description: Text(message))
            }
            VStack {
                HStack {
                    Button {
                        recorder.stop()
                        onDone(nil)
                    } label: {
                        HUDIcon(systemImage: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .disabled(recorder.isRecording)
                    Spacer()
                    Menu {
                        Picker("Quality", selection: $recorder.quality) {
                            ForEach(MovieRecorder.Quality.allCases) { quality in
                                Text("\(quality.rawValue) (\(quality.detail))").tag(quality)
                            }
                        }
                    } label: {
                        HUDIcon(systemImage: "gearshape")
                    }
                    .accessibilityLabel("Quality")
                    .disabled(recorder.isRecording || recorder.status != .ready)
                }
                Spacer()
                ZStack {
                    RecordButton(isRecording: recorder.isRecording) {
                        recorder.toggleRecording { library.newRecordingURL("Movie Recording", ext: "mov", in: folder) }
                    }
                    .disabled(recorder.status != .ready)
                    if recorder.canSwitchCamera {
                        HStack {
                            Spacer()
                            Button {
                                recorder.switchCamera()
                            } label: {
                                HUDIcon(systemImage: "arrow.triangle.2.circlepath.camera")
                            }
                            .accessibilityLabel("Switch Camera")
                            .disabled(recorder.isRecording)
                        }
                    }
                }
                Text("\(Format.time(recorder.elapsed))   \(Format.bytes(recorder.fileSize))")
                    .font(.callout.monospacedDigit())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .opacity(recorder.isRecording ? 1 : 0)
            }
            .buttonStyle(.plain)
            .padding()
        }
        .preferredColorScheme(.dark)
        .task {
            recorder.onFinish = { url in
                library.reload()
                recorder.stop()
                onDone(url)
            }
            await recorder.start()
        }
        .onDisappear { recorder.stop() }
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(.white, lineWidth: 4)
                    .frame(width: 76, height: 76)
                RoundedRectangle(cornerRadius: isRecording ? 6 : 31)
                    .fill(.red)
                    .frame(width: isRecording ? 30 : 62, height: isRecording ? 30 : 62)
            }
        }
        .buttonStyle(.plain)
        .animation(.spring(duration: 0.3), value: isRecording)
        .accessibilityLabel(isRecording ? "Stop Recording" : "Record")
    }
}

private struct CameraPreview: UIViewRepresentable {
    let recorder: MovieRecorder

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = recorder.session
        view.previewLayer.videoGravity = .resizeAspect
        recorder.previewLayer = view.previewLayer
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

@MainActor @Observable
final class MovieRecorder: NSObject {
    /// QuickTime offers High and Maximum; on iPhone these map to 1080p H.264 and 4K HEVC.
    enum Quality: String, CaseIterable, Identifiable {
        case high = "High", maximum = "Maximum"
        var id: Self { self }
        var detail: String { self == .high ? "1080p H.264" : "4K HEVC" }
    }

    enum Status: Equatable {
        case starting, ready, unavailable(String)
    }

    let session = AVCaptureSession()
    private(set) var status = Status.starting
    private(set) var isRecording = false
    private(set) var elapsed: Double = 0
    private(set) var fileSize: Int64 = 0
    private(set) var canSwitchCamera = false
    var quality = Quality.high {
        didSet { if quality != oldValue { Task { await configure() } } }
    }

    @ObservationIgnored weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored var onFinish: ((URL) -> Void)?
    @ObservationIgnored private var position = AVCaptureDevice.Position.back
    @ObservationIgnored private let output = AVCaptureMovieFileOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "QuickPlayer.capture")
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?

    func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            status = .unavailable("QuickPlayer doesn't have access to the camera. You can allow it in Settings › QuickPlayer.")
            return
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        canSwitchCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil
            && AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
        await configure()
    }

    func stop() {
        if output.isRecording { output.stopRecording() }
        queue.async { [session] in session.stopRunning() }
        AudioSessionConfig.usePlayback()
    }

    func switchCamera() {
        guard !isRecording else { return }
        position = position == .back ? .front : .back
        Task { await configure() }
    }

    func toggleRecording(to makeURL: () -> URL) {
        if output.isRecording {
            output.stopRecording()
            return
        }
        guard status == .ready else { return }
        if let connection = output.connection(with: .video), let rotation {
            let angle = rotation.videoRotationAngleForHorizonLevelCapture
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        }
        output.startRecording(to: makeURL(), recordingDelegate: self)
        isRecording = true
        elapsed = 0
        fileSize = 0
        Task {
            while isRecording {
                let duration = output.recordedDuration.seconds
                if duration.isFinite { elapsed = duration }
                fileSize = output.recordedFileSize
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func configure() async {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            status = .unavailable("This device has no camera.")
            return
        }
        let microphone = AVCaptureDevice.default(for: .audio)
        let quality = quality
        let configured: Bool = await withCheckedContinuation { continuation in
            queue.async { [session, output] in
                session.beginConfiguration()
                for input in session.inputs { session.removeInput(input) }
                guard let videoInput = try? AVCaptureDeviceInput(device: camera), session.canAddInput(videoInput) else {
                    session.commitConfiguration()
                    continuation.resume(returning: false)
                    return
                }
                session.addInput(videoInput)
                if let microphone, let audioInput = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(audioInput) {
                    session.addInput(audioInput)
                }
                if !session.outputs.contains(output), session.canAddOutput(output) {
                    session.addOutput(output)
                }
                let wants4K = quality == .maximum && session.canSetSessionPreset(.hd4K3840x2160)
                session.sessionPreset = wants4K ? .hd4K3840x2160 : (session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high)
                if let connection = output.connection(with: .video) {
                    let codec: AVVideoCodecType = quality == .maximum ? .hevc : .h264
                    if output.availableVideoCodecTypes.contains(codec) {
                        output.setOutputSettings([AVVideoCodecKey: codec], for: connection)
                    }
                }
                session.commitConfiguration()
                if !session.isRunning { session.startRunning() }
                continuation.resume(returning: true)
            }
        }
        guard configured else {
            status = .unavailable("The camera couldn't be started.")
            return
        }
        trackRotation(of: camera)
        status = .ready
    }

    /// Keeps the preview upright and records with the horizon level, whichever way the phone is held.
    private func trackRotation(of device: AVCaptureDevice) {
        guard let previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotation = coordinator
        previewLayer.connection?.videoRotationAngle = coordinator.videoRotationAngleForHorizonLevelPreview
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            Task { @MainActor in self?.previewLayer?.connection?.videoRotationAngle = angle }
        }
    }
}

extension MovieRecorder: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        // Recordings stopped by e.g. a full disk still produce a usable file.
        let usable = error == nil
            || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        Task { @MainActor in
            self.isRecording = false
            if usable {
                self.onFinish?(outputFileURL)
            } else {
                self.status = .unavailable(error?.localizedDescription ?? "Recording failed.")
            }
        }
    }
}
