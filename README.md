<div align="center">
  <img src="docs/icon.png" width="128" alt="QuickPlayer icon">
  <h1>QuickPlayer</h1>
  <p><strong>A QuickTime Player-style video and audio player for iPhone and iPad.</strong></p>
  <p>
    <img alt="iOS: 18+" src="https://img.shields.io/badge/iOS-18%2B-black">
    <img alt="Swift: SwiftUI + AVFoundation" src="https://img.shields.io/badge/Swift-SwiftUI%20%2B%20AVFoundation-F05138">
    <img alt="dependencies: none" src="https://img.shields.io/badge/dependencies-none-2ea44f">
  </p>
</div>

A QuickTime Player-style app for iPhone and iPad: open a movie or audio file, play it with QuickTime's floating controls, do QuickTime's quick edits, export at a chosen resolution, and make new movie and audio recordings.

It's named "QuickPlayer" and has its own icon because "QuickTime" and its "Q" logo are Apple trademarks. That doesn't matter for a sideloaded personal app, but it would block an App Store release.

## What maps to what

| QuickTime Player (Mac) | QuickPlayer |
|---|---|
| File › Open / Open Recent | Library screen with folders and sorting (see below) (**+** → Open from Files… / Choose from Photos…). Movies also show up under "Open in QuickPlayer" in Files and the share sheet |
| Now Playing | Lock screen, Dynamic Island, Control Center and headphone/car controls: title, artwork, scrubbing, play/pause, ±15 s. Video keeps its sound playing in the background unless Picture in Picture takes over |
| Floating control bar | Volume/mute, ⏪ ▶︎ ⏩, AirPlay, Picture in Picture, timeline. It fades while playing; tap to bring it back. Tap the total time to switch to time remaining |
| ⏪ / ⏩ clicks (2×, 5×, 10×, 30×, 60×) | Same: each press steps up a speed, and ▶︎ goes back to normal |
| View › Playback speed | ••• → Playback Speed (0.5×–2×, keeps the pitch) |
| View › Loop | ••• → Loop |
| View › Fill Screen | Double-tap the video, or ••• → Fill Screen |
| Edit › Trim | ••• → Trim…: yellow trim bar over a filmstrip (or a waveform for audio). Drag the handles; ▶︎ plays just the selection |
| Edit › Rotate Left/Right, Flip Horizontal/Vertical | Same, in the ••• menu |
| Edit › Add Clip to End | Same: pick another item from the library |
| File › Revert | ••• → Revert to Original |
| File › Export As › 4K / 1080p / 720p / 480p / Audio Only | ••• → Export As…, with QuickTime's "Greater Compatibility (H.264)" / "Smaller File Size (HEVC)" choice for 4K and 1080p. Sizes larger than the source are hidden, as in QuickTime. The result goes into the library, and you can then share it or save it to Photos |
| Window › Show Movie Inspector | ••• → Show Movie Inspector (format/codec, FPS, data size, data rate, current size, duration) |
| File › New Movie Recording | **+** → New Movie Recording (front/back camera; quality High = 1080p H.264, Maximum = 4K HEVC). Shows the elapsed time and file size, and opens the movie when you stop |
| File › New Audio Recording | **+** → New Audio Recording (High = AAC, Maximum = Apple Lossless, like QuickTime). Level meter, pause/resume |
| Keyboard: space, ←/→, J/K/L | Same with a hardware keyboard (iPad / Magic Keyboard): play/pause, step one frame, shuttle |

**Edits never change the original file.** They're applied to an `AVMutableComposition` (a list of time ranges that point into the source file) and only become a new file when you export. That's why Revert is instant and why trims stack. Rotation and flip are previewed as a transform on the video layer. On export they're baked in with an `AVVideoComposition` that applies the file's own orientation plus your rotation, then shifts the result back into frame.

## Not included (and why)

- **New Screen Recording**: iOS doesn't let a normal app record other apps' screens. That needs a ReplayKit Broadcast Upload Extension, which is a separate target with its own memory limits. Use Control Center's Screen Recording, then open the recording here.
- **Split Clip / clip timeline** (QuickTime's ⌘E view): skipped. Trim plus Add Clip to End covers most of what it's used for.
- **Formats AVFoundation can't read** (MKV, WebM, AVI, etc.). QuickTime on the Mac can't play these either. They show "This file's format isn't supported."
- Added clips take on the first clip's orientation. Joining a portrait clip to a landscape one will show the second clip turned.

## Library: folders and sorting

- **Folders** are real folders in the app's Documents folder, which shows up in **Files → On My iPhone → QuickPlayer**. Organizing in either place shows up in the other. Create them with **+ → New Folder**; they can be nested.
- **Moving:** long-press a movie or folder and choose **Move to…** (the sheet can also make a new folder and move into it), or drag a movie onto a folder.
- Opening, importing and recording all happen **in the folder you're looking at**. Exports are saved next to the original.
- **Sort** (↑↓ button): Name, Date Added, Recently Opened, Size or Kind (movies before audio, then by file type), plus Ascending / Descending. Both choices are remembered and applies to every folder. Folders always come first, like Finder. The line under each movie changes to match the sort, e.g. "Opened 5 minutes ago".
- "Recently Opened" times are stored by the app, not in the files, and follow a file when it's renamed or moved *inside the app*. Moving a file in the Files app resets it.
- Long-press to rename, move, share or delete. Deleting a folder deletes everything in it, and the confirmation says how many files that is.

- **Select** (top right) for multi-select, like the Files app: tap items to tick them, **Select All**, then Share, Move, Mark as Watched/Unwatched, or Delete from the bottom bar. Long-press → **Select** starts it with that item already ticked.

## Watching / listening progress

- Playback position is saved every 5 seconds while playing, plus on pause and on close, so it survives the app being closed from the app switcher.
- Opening something you'd started **resumes where you left off**, with a "Resumed at 12:34 · Start Over" banner for a few seconds.
- In the library: a progress bar along the bottom of the thumbnail, "12:03 left" in place of the duration, and a **✓ Watched** (or **Played** for audio) badge once finished.
- "Finished" means reaching the last 5% (at most the last 30 s), so end credits don't leave things half-watched. Under 5 seconds counts as not started.
- Long-press → **Mark as Watched / Unwatched** (folders: Mark All…), or do several at once from Select mode. Unwatched clears the saved position.
- Progress is saved per file and follows renames and moves inside the app, like "last opened". It isn't saved while a movie has unsaved edits, since the edited timeline no longer matches the file.

Files opened from elsewhere (Files, Photos, other apps) are *copied* in, so they keep playing after the original's access permission runs out.

## Build & install on your iPhone

1. `xcodegen generate` in this folder (re-run after adding files), then open `QuickPlayer.xcodeproj` in Xcode (26+).
2. Signing uses the team ID in `Config/Local.xcconfig`, which Git ignores. On a fresh clone, copy `Config/Local.xcconfig.example` to that name and put your team ID in it. The bundle ID `com.berkgozek.QuickPlayer` is pinned in `project.yml`. Keep both the same between installs, so reinstalls keep the library.
3. Select your iPhone and press ⌘R. With a free Apple ID the app expires after 7 days. Run it again from Xcode to refresh it; your files are kept.

The camera, Picture in Picture and AirPlay only work on a real device. The Simulator has no camera, so New Movie Recording shows "Camera Unavailable" there.

Requires iOS 18+. SwiftUI + AVFoundation/AVKit, with no third-party dependencies.
