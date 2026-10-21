import SwiftUI
import AVFoundation

/// QuickTime's trim bar: a filmstrip (or waveform for audio) with a yellow selection and drag handles.
struct TrimBar: View {
    let model: PlayerModel
    private let stripHeight: CGFloat = 54
    private let handleWidth: CGFloat = 16

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play Selection")
                GeometryReader { geo in
                    strip(width: geo.size.width)
                }
                .frame(height: stripHeight)
            }
            HStack {
                Text(Format.time(model.trimEnd - model.trimStart))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancelTrim() }
                    .buttonStyle(.bordered)
                Button("Trim") { Task { await model.applyTrim() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 20))
        .frame(maxWidth: 720)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private func strip(width w: CGFloat) -> some View {
        let duration = max(model.duration, 0.001)
        let x0 = model.trimStart / duration * w
        let x1 = model.trimEnd / duration * w
        // Keep the handles from overlapping: at least ~2.5 handle widths of selection.
        let minLength = max(0.1, Double(handleWidth * 2.5 / max(w, 1)) * duration)
        let time = { (x: CGFloat) in Double(x / max(w, 1)) * duration }
        let playhead = min(max(model.currentTime / duration * w, x0), x1)

        return ZStack(alignment: .topLeading) {
            Filmstrip(model: model)
                .frame(width: w, height: stripHeight)
                .clipShape(.rect(cornerRadius: 6))
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    model.seek(to: min(max(time(drag.location.x), model.trimStart), model.trimEnd))
                })
            Color.black.opacity(0.6)
                .frame(width: max(0, x0), height: stripHeight)
                .allowsHitTesting(false)
            Color.black.opacity(0.6)
                .frame(width: max(0, w - x1), height: stripHeight)
                .offset(x: x1)
                .allowsHitTesting(false)
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.yellow, lineWidth: 3)
                .frame(width: max(0, x1 - x0), height: stripHeight)
                .offset(x: x0)
                .allowsHitTesting(false)
            handle("chevron.compact.left")
                .offset(x: x0)
                .gesture(DragGesture(coordinateSpace: .named("strip")).onChanged { drag in
                    model.setTrimStart(time(drag.location.x), minLength: minLength)
                })
                .accessibilityLabel("Start of selection")
            handle("chevron.compact.right")
                .offset(x: x1 - handleWidth)
                .gesture(DragGesture(coordinateSpace: .named("strip")).onChanged { drag in
                    model.setTrimEnd(time(drag.location.x), minLength: minLength)
                })
                .accessibilityLabel("End of selection")
            Capsule()
                .fill(.white)
                .frame(width: 3, height: stripHeight + 10)
                .offset(x: playhead - 1.5, y: -5)
                .shadow(radius: 2)
                .allowsHitTesting(false)
        }
        .coordinateSpace(.named("strip"))
    }

    private func handle(_ chevron: String) -> some View {
        Image(systemName: chevron)
            .font(.body.weight(.heavy))
            .foregroundStyle(.black)
            .frame(width: handleWidth, height: stripHeight)
            .background(.yellow, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle().inset(by: -14))
    }
}

struct Filmstrip: View {
    let model: PlayerModel

    var body: some View {
        GeometryReader { geo in
            if let asset = model.playbackAsset {
                if model.hasVideo {
                    let size = model.displaySize
                    let aspect = size.height > 0 ? size.width / size.height : 16 / 9
                    let count = max(1, Int((geo.size.width / (geo.size.height * aspect)).rounded(.up)))
                    FrameStrip(asset: asset, duration: model.duration, count: count, generation: model.editGeneration)
                } else {
                    WaveformStrip(asset: asset, generation: model.editGeneration)
                }
            }
        }
        .background(Color(white: 0.12))
    }
}

private struct FrameStrip: View {
    let asset: AVAsset
    let duration: Double
    let count: Int
    let generation: Int
    @State private var frames: [Int: UIImage] = [:]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                Color(white: 0.12)
                    .overlay {
                        if let image = frames[i] {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipped()
            }
        }
        .task(id: "\(generation)-\(count)") { await load() }
    }

    private func load() async {
        frames = [:]
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = (0..<count).map {
            CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600)
        }
        for await result in generator.images(for: times) {
            if let image = try? result.image, let i = times.firstIndex(of: result.requestedTime) {
                frames[i] = UIImage(cgImage: image)
            }
        }
    }
}

private struct WaveformStrip: View {
    let asset: AVComposition
    let generation: Int
    @State private var samples: [Float] = []

    var body: some View {
        WaveformShape(samples: samples)
            .fill(.white.opacity(0.85))
            .padding(.vertical, 4)
            .task(id: generation) {
                samples = await Waveform.peaks(of: asset, buckets: 140)
            }
    }
}

struct WaveformShape: Shape {
    var samples: [Float]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty else {
            path.addRect(CGRect(x: 0, y: rect.midY - 0.5, width: rect.width, height: 1))
            return path
        }
        let step = rect.width / CGFloat(samples.count)
        for (i, sample) in samples.enumerated() {
            let h = max(1, CGFloat(sample) * rect.height)
            path.addRoundedRect(
                in: CGRect(x: CGFloat(i) * step + step * 0.2, y: rect.midY - h / 2, width: step * 0.6, height: h),
                cornerSize: CGSize(width: 1, height: 1))
        }
        return path
    }
}

enum Waveform {
    /// Peak level per bucket (0...1), read as 8 kHz mono so long files stay quick.
    static func peaks(of asset: AVComposition, buckets: Int) async -> [Float] {
        await Task.detached(priority: .userInitiated) { read(asset, buckets: buckets) }.value
    }

    private static func read(_ asset: AVComposition, buckets: Int) -> [Float] {
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let sampleRate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        let total = max(1, Int(asset.duration.seconds * sampleRate))
        let perBucket = max(1, total / buckets)
        var result: [Float] = []
        result.reserveCapacity(buckets + 1)
        var peak: Int32 = 0
        var count = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var data = [Int16](repeating: 0, count: length / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count * 2, destination: &data)
            for sample in data {
                peak = max(peak, abs(Int32(sample)))
                count += 1
                if count == perBucket {
                    result.append(Float(peak) / 32768)
                    peak = 0
                    count = 0
                }
            }
        }
        if count > 0 { result.append(Float(peak) / 32768) }
        let loudest = result.max() ?? 0
        return loudest > 0 ? result.map { $0 / loudest } : result
    }
}
