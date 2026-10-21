import AVFoundation
import AVKit
import Observation

/// One open movie: playback state plus QuickTime's non-destructive edits (trim, rotate, flip, add clip).
/// Edits are applied to an `AVMutableComposition` built from the file; the original is never touched
/// until you export.
@MainActor @Observable
final class PlayerModel {
    let sourceURL: URL
    let title: String
    let player = AVPlayer()

    private(set) var isLoaded = false
    private(set) var loadError: String?
    private(set) var hasVideo = false
    private(set) var hasAudio = false
    /// Video size as stored in the file, before its own orientation and the user's rotation.
    private(set) var trackSize: CGSize = .zero
    private(set) var trackTransform: CGAffineTransform = .identity
    private(set) var frameRate: Float = 30
    private(set) var duration: Double = 0
    /// Snapshot of the edited movie that's currently playing; changes on every edit.
    private(set) var playbackAsset: AVComposition?
    private(set) var editGeneration = 0

    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    /// Set while fast-forwarding / rewinding (QuickTime's 2×, 5×, 10×, 30×, 60×).
    private(set) var scanRate: Float?
    var speed: Float = 1 {
        didSet {
            player.defaultRate = speed
            if isPlaying, scanRate == nil { player.rate = speed }
        }
    }
    var isLooping = false
    var volume: Float = 1 { didSet { player.volume = volume } }
    var isMuted = false { didSet { player.isMuted = isMuted } }
    private(set) var isScrubbing = false

    private(set) var userTransform: CGAffineTransform = .identity
    private(set) var isEdited = false
    private(set) var isTrimming = false
    private(set) var trimStart: Double = 0
    private(set) var trimEnd: Double = 0
    var alertMessage: String?

    @ObservationIgnored weak var pipController: AVPictureInPictureController?
    @ObservationIgnored private var composition = AVMutableComposition()
    @ObservationIgnored private var wasPlayingBeforeScrub = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var nowPlaying: NowPlaying?
    @ObservationIgnored private var artwork: Data?

    private static let scanSteps: [Float] = [2, 5, 10, 30, 60]

    init(url: URL) {
        sourceURL = url
        title = url.deletingPathExtension().lastPathComponent
        player.allowsExternalPlayback = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing, time.isNumeric else { return }
                self.currentTime = time.seconds
            }
        }
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let rate = player.rate
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = rate != 0
                if rate != self.scanRate { self.scanRate = nil }
            }
        }
    }

    // MARK: Loading

    func load() async {
        guard !isLoaded, loadError == nil else { return }
        let asset = AVURLAsset(url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            guard try await asset.load(.isPlayable) else {
                loadError = "This file's format isn't supported."
                return
            }
            if let video = try await asset.loadTracks(withMediaType: .video).first {
                let (size, transform, fps) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
                trackSize = size
                trackTransform = transform
                if fps > 0 { frameRate = fps }
            }
            composition = try await Self.makeComposition(from: asset, transform: trackTransform)
            artwork = await NowPlaying.artwork(for: asset, hasVideo: trackSize != .zero)
            await rebuildPlayerItem(seekTo: 0)
            nowPlaying = NowPlaying(model: self)
            isLoaded = true
        } catch {
            loadError = error.localizedDescription
        }
    }

    private static func makeComposition(from asset: AVAsset, transform: CGAffineTransform) async throws -> AVMutableComposition {
        let composition = AVMutableComposition()
        let duration = try await asset.load(.duration)
        try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: asset, at: .zero)
        // Composition tracks don't inherit the source's orientation (e.g. portrait iPhone video).
        for track in composition.tracks where track.mediaType == .video {
            track.preferredTransform = transform
        }
        return composition
    }

    private func rebuildPlayerItem(seekTo time: Double) async {
        let snapshot = composition.copy() as! AVComposition
        let item = AVPlayerItem(asset: snapshot)
        item.audioTimePitchAlgorithm = .spectral // keeps voices at normal pitch at other speeds
        item.externalMetadata = NowPlaying.metadata(title: title, artwork: artwork)
        item.nowPlayingInfo = NowPlaying.info(title: title, artwork: artwork)

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didPlayToEnd() }
        }

        playbackAsset = snapshot
        duration = snapshot.duration.seconds
        hasVideo = !snapshot.tracks(withMediaType: .video).isEmpty
        hasAudio = !snapshot.tracks(withMediaType: .audio).isEmpty
        player.replaceCurrentItem(with: item)
        editGeneration += 1
        let target = min(max(0, time), duration)
        _ = await player.seek(to: cmTime(target), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    func tearDown() {
        player.pause()
        nowPlaying?.invalidate()
        nowPlaying = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        rateObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Transport

    /// The part of the timeline that plays: the whole movie, or the yellow selection while trimming.
    var playRange: ClosedRange<Double> { isTrimming ? trimStart...trimEnd : 0...max(duration, 0) }

    func togglePlay() {
        if isPlaying, scanRate == nil {
            player.pause()
        } else {
            play()
        }
    }

    func play() {
        if currentTime >= playRange.upperBound - 0.05 || currentTime < playRange.lowerBound {
            seek(to: playRange.lowerBound)
        }
        scanRate = nil
        player.rate = speed
    }

    func pause() {
        player.pause()
    }

    /// Like QuickTime's ⏪/⏩ buttons: each press steps up through 2×, 5×, 10×, 30×, 60×; play returns to normal.
    func scan(forward: Bool) {
        guard let item = player.currentItem else { return }
        guard forward ? item.canPlayFastForward : item.canPlayFastReverse else {
            skip(by: forward ? 10 : -10)
            return
        }
        let steps = Self.scanSteps.map { forward ? $0 : -$0 }
        if let current = scanRate, let i = steps.firstIndex(of: current) {
            scanRate = steps[min(i + 1, steps.count - 1)]
        } else {
            scanRate = steps[0]
        }
        player.rate = scanRate ?? 1
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func step(by frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    func seek(to time: Double) {
        let clamped = min(max(time, 0), duration)
        currentTime = clamped
        player.seek(to: cmTime(clamped), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func beginScrub() {
        wasPlayingBeforeScrub = isPlaying && scanRate == nil
        player.pause()
        isScrubbing = true
    }

    func endScrub() {
        isScrubbing = false
        if wasPlayingBeforeScrub { player.rate = speed }
    }

    private func didPlayToEnd() {
        guard isLooping else { return }
        seek(to: playRange.lowerBound)
        player.rate = speed
    }

    func togglePictureInPicture() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            pip.startPictureInPicture()
        }
    }

    // MARK: Edit menu

    func beginTrim() {
        player.pause()
        trimStart = 0
        trimEnd = duration
        isTrimming = true
    }

    func setTrimStart(_ time: Double, minLength: Double) {
        trimStart = max(0, min(time, trimEnd - minLength))
        seek(to: trimStart)
    }

    func setTrimEnd(_ time: Double, minLength: Double) {
        trimEnd = min(duration, max(time, trimStart + minLength))
        player.currentItem?.forwardPlaybackEndTime = cmTime(trimEnd)
        seek(to: trimEnd)
    }

    func cancelTrim() {
        isTrimming = false
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    func applyTrim() async {
        player.pause()
        isTrimming = false
        player.currentItem?.forwardPlaybackEndTime = .invalid
        guard trimStart > 0.001 || trimEnd < duration - 0.001 else { return }
        let start = cmTime(trimStart), end = cmTime(trimEnd)
        if end < composition.duration {
            composition.removeTimeRange(CMTimeRange(start: end, end: composition.duration))
        }
        if start > .zero {
            composition.removeTimeRange(CMTimeRange(start: .zero, end: start))
        }
        isEdited = true
        await rebuildPlayerItem(seekTo: 0)
    }

    func rotate(clockwise: Bool) {
        applyTransform(CGAffineTransform(rotationAngle: clockwise ? .pi / 2 : -.pi / 2))
    }

    func flip(horizontal: Bool) {
        applyTransform(horizontal ? CGAffineTransform(scaleX: -1, y: 1) : CGAffineTransform(scaleX: 1, y: -1))
    }

    private func applyTransform(_ transform: CGAffineTransform) {
        let m = userTransform.concatenating(transform)
        // Snap away floating-point noise from the rotations (cos 90° ≈ 6e-17).
        userTransform = CGAffineTransform(a: m.a.rounded(), b: m.b.rounded(), c: m.c.rounded(), d: m.d.rounded(), tx: 0, ty: 0)
        isEdited = true
    }

    /// True when the user's rotation is a quarter turn, so width and height trade places.
    var swapsAxes: Bool { abs(userTransform.b) > 0.5 }

    /// The size the movie is shown at, after its own orientation and the user's rotation.
    var displaySize: CGSize {
        let rect = CGRect(origin: .zero, size: trackSize).applying(trackTransform.concatenating(userTransform))
        return CGSize(width: rect.width.rounded(), height: rect.height.rounded())
    }

    func appendClip(from url: URL) async {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let clipDuration = try await asset.load(.duration)
            try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: clipDuration), of: asset, at: composition.duration)
            for track in composition.tracks where track.mediaType == .video {
                track.preferredTransform = trackTransform
            }
            isEdited = true
            await rebuildPlayerItem(seekTo: currentTime)
        } catch {
            alertMessage = "Couldn't add the clip: \(error.localizedDescription)"
        }
    }

    func revert() async {
        player.pause()
        do {
            composition = try await Self.makeComposition(from: AVURLAsset(url: sourceURL), transform: trackTransform)
            userTransform = .identity
            isEdited = false
            await rebuildPlayerItem(seekTo: 0)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    // MARK: Export

    var exportPresets: [ExportPreset] {
        guard hasVideo else { return hasAudio ? [.audioOnly] : [] }
        let shortSide = min(displaySize.width, displaySize.height)
        return ExportPreset.allCases.filter { preset in
            switch preset {
            case .audioOnly: hasAudio
            case .sd: true
            default: shortSide >= preset.shortSide
            }
        }
    }

    /// The edited movie, plus a video composition that bakes in rotation/flip when there is one.
    func exportAsset() -> (AVAsset, AVVideoComposition?) {
        let snapshot = composition.copy() as! AVComposition
        guard hasVideo, userTransform != .identity,
              let track = snapshot.tracks(withMediaType: .video).first else { return (snapshot, nil) }

        var transform = trackTransform.concatenating(userTransform)
        let bounds = CGRect(origin: .zero, size: trackSize).applying(transform)
        transform = transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: snapshot.duration)
        instruction.layerInstructions = [layer]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: bounds.width.rounded(), height: bounds.height.rounded())
        videoComposition.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((frameRate * 1000).rounded()))
        videoComposition.instructions = [instruction]
        return (snapshot, videoComposition)
    }

    private func cmTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }
}

/// QuickTime's File › Export As choices.
enum ExportPreset: String, CaseIterable, Identifiable {
    case uhd = "4K", fullHD = "1080p", hd = "720p", sd = "480p", audioOnly = "Audio Only"

    var id: Self { self }

    var shortSide: CGFloat {
        switch self {
        case .uhd: 2160
        case .fullHD: 1080
        case .hd: 720
        case .sd: 480
        case .audioOnly: 0
        }
    }

    private var longSide: CGFloat {
        switch self {
        case .uhd: 3840
        case .fullHD: 1920
        case .hd: 1280
        case .sd: 640
        case .audioOnly: 0
        }
    }

    var supportsHEVC: Bool { self == .uhd || self == .fullHD }

    func presetName(hevc: Bool) -> String {
        switch self {
        case .uhd: hevc ? AVAssetExportPresetHEVC3840x2160 : AVAssetExportPreset3840x2160
        case .fullHD: hevc ? AVAssetExportPresetHEVC1920x1080 : AVAssetExportPreset1920x1080
        case .hd: AVAssetExportPreset1280x720
        case .sd: AVAssetExportPreset640x480
        case .audioOnly: AVAssetExportPresetAppleM4A
        }
    }

    /// Approximate output size: the source scaled down (never up) to fit the preset's box, same orientation.
    func outputSize(for source: CGSize) -> CGSize? {
        guard self != .audioOnly, source.width > 0, source.height > 0 else { return nil }
        let box = source.width >= source.height
            ? CGSize(width: longSide, height: shortSide)
            : CGSize(width: shortSide, height: longSide)
        let scale = min(1, box.width / source.width, box.height / source.height)
        func even(_ v: CGFloat) -> CGFloat { (v * scale / 2).rounded() * 2 }
        return CGSize(width: even(source.width), height: even(source.height))
    }
}
