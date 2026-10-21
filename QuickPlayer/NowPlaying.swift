import AVFoundation
import MediaPlayer
import UIKit

/// Puts the open movie on the lock screen, in the Dynamic Island / Control Center, and on
/// headphone and car controls.
///
/// A bare AVPlayer doesn't do this by itself (only AVPlayerViewController does). MPNowPlayingSession
/// ties the player to the system's Now Playing UI and publishes elapsed time, duration and rate
/// automatically. Title and artwork come from the player item's `nowPlayingInfo`, and a control
/// only appears once its remote command has a handler.
@MainActor
final class NowPlaying {
    private let session: MPNowPlayingSession

    init(model: PlayerModel) {
        session = MPNowPlayingSession(players: [model.player])
        session.automaticallyPublishesNowPlayingInfo = true

        let commands = session.remoteCommandCenter
        commands.playCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.play() }
            return .success
        }
        commands.pauseCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.togglePlay() }
            return .success
        }
        commands.skipForwardCommand.preferredIntervals = [15]
        commands.skipForwardCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.skip(by: 15) }
            return .success
        }
        commands.skipBackwardCommand.preferredIntervals = [15]
        commands.skipBackwardCommand.addTarget { [weak model] _ in
            Task { @MainActor in model?.skip(by: -15) }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak model] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in model?.seek(to: position) }
            return .success
        }
        session.becomeActiveIfPossible { _ in }
    }


    /// Removes the movie from the lock screen and lets other apps' audio resume.
    func invalidate() {
        let commands = session.remoteCommandCenter
        for command in [commands.playCommand, commands.pauseCommand, commands.togglePlayPauseCommand,
                        commands.skipForwardCommand, commands.skipBackwardCommand, commands.changePlaybackPositionCommand] {
            command.removeTarget(nil)
        }
        session.removePlayer(session.players.first ?? AVPlayer())
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Title plus artwork as item metadata (used for AirPlay and by AVKit).
    static func metadata(title: String, artwork: Data?) -> [AVMetadataItem] {
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = title as NSString
        titleItem.extendedLanguageTag = "und"
        var items: [AVMetadataItem] = [titleItem]
        if let artwork {
            let art = AVMutableMetadataItem()
            art.identifier = .commonIdentifierArtwork
            art.value = artwork as NSData
            art.dataType = kCMMetadataBaseDataType_JPEG as String
            art.extendedLanguageTag = "und"
            items.append(art)
        }
        return items
    }

    /// What MPNowPlayingSession's automatic publishing shows as the title and artwork on iOS.
    static func info(title: String, artwork: Data?) -> [String: Any] {
        var info: [String: Any] = [MPMediaItemPropertyTitle: title]
        if let artwork, let image = UIImage(data: artwork) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        return info
    }

    /// The file's own cover art if it has one (music files), otherwise a frame from the movie.
    static func artwork(for asset: AVAsset, hasVideo: Bool) async -> Data? {
        if let metadata = try? await asset.load(.commonMetadata),
           let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await item.load(.dataValue),
           let image = UIImage(data: data) {
            return image.jpegData(compressionQuality: 0.85)
        }
        guard hasVideo else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 600)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        guard let frame = try? await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600)).image
        else { return nil }
        return UIImage(cgImage: frame).jpegData(compressionQuality: 0.85)
    }
}
