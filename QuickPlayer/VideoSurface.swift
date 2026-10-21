import SwiftUI
import AVKit

/// Hosts the AVPlayerLayer. Rotation/flip previews are a transform on the layer, with its bounds
/// swapped for quarter turns so the rotated picture still fits the screen.
struct VideoSurface: UIViewRepresentable {
    let model: PlayerModel
    var fill: Bool
    var transform: CGAffineTransform

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = model.player
        if AVPictureInPictureController.isPictureInPictureSupported(),
           let pip = AVPictureInPictureController(playerLayer: view.playerLayer) {
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            view.pip = pip
            model.pipController = pip
        }
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.userTransform = transform
    }

    final class PlayerLayerView: UIView {
        let playerLayer = AVPlayerLayer()
        var pip: AVPictureInPictureController?
        private var detachedPlayer: AVPlayer?
        var userTransform: CGAffineTransform = .identity {
            didSet { if userTransform != oldValue { setNeedsLayout() } }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            clipsToBounds = true
            layer.addSublayer(playerLayer)
            // iOS pauses a player that's attached to an on-screen layer when the app goes to the
            // background. Detaching it lets the soundtrack keep playing (and stay on the lock screen);
            // Picture in Picture needs the layer, so leave it alone then.
            NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground),
                                                   name: UIApplication.didEnterBackgroundNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground),
                                                   name: UIApplication.willEnterForegroundNotification, object: nil)
        }

        @objc private func didEnterBackground() {
            guard pip?.isPictureInPictureActive != true else { return }
            detachedPlayer = playerLayer.player
            playerLayer.player = nil
        }

        @objc private func willEnterForeground() {
            if let detachedPlayer {
                playerLayer.player = detachedPlayer
                self.detachedPlayer = nil
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            let swaps = abs(userTransform.b) > 0.5
            playerLayer.bounds = CGRect(origin: .zero, size: swaps ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
            playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            playerLayer.setAffineTransform(userTransform)
        }
    }
}

struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemBlue
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
