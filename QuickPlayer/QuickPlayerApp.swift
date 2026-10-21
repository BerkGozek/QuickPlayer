import SwiftUI
import AVFoundation

@main
struct QuickPlayerApp: App {
    @State private var library = MediaLibrary()

    init() {
        AudioSessionConfig.usePlayback()
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
        }
    }
}

enum AudioSessionConfig {
    /// Movie playback: plays with the silent switch on and keeps going in the background / Picture in Picture.
    /// Not activated here, so opening the app doesn't stop music from other apps until something plays.
    static func usePlayback() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }
}

enum Format {
    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(max(0, seconds).rounded(.down))
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
