import SwiftUI
import AVFoundation

/// Window › Show Movie Inspector.
struct InspectorView: View {
    let model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [InfoRow] = []

    var body: some View {
        NavigationStack {
            List(rows) { row in
                LabeledContent {
                    Text(row.value)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                } label: {
                    Text(row.label)
                }
            }
            .overlay { if rows.isEmpty { ProgressView() } }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { rows = await MovieInfo.rows(for: model) }
    }
}

struct InfoRow: Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

enum MovieInfo {
    @MainActor
    static func rows(for model: PlayerModel) async -> [InfoRow] {
        let url = model.sourceURL
        let asset = AVURLAsset(url: url)
        var formats: [String] = []
        var dataRate: Float = 0
        var fps: Float = 0

        for track in (try? await asset.load(.tracks)) ?? [] {
            guard let loaded = try? await track.load(.formatDescriptions, .estimatedDataRate, .naturalSize, .nominalFrameRate),
                  let description = loaded.0.first else { continue }
            let (_, rate, size, frameRate) = loaded
            dataRate += rate
            let codec = codecName(CMFormatDescriptionGetMediaSubType(description))
            switch track.mediaType {
            case .video:
                fps = frameRate
                formats.append("\(codec), \(Int(size.width)) × \(Int(size.height))")
            case .audio:
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    formats.append("\(codec), \(Int(asbd.mSampleRate)) Hz, \(channels(asbd.mChannelsPerFrame))")
                } else {
                    formats.append(codec)
                }
            case .timecode:
                formats.append("Timecode")
            default:
                formats.append(codec)
            }
        }

        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        var rows = [InfoRow(label: "Source", value: url.lastPathComponent)]
        if !formats.isEmpty { rows.append(InfoRow(label: "Format", value: formats.joined(separator: "\n"))) }
        if fps > 0 { rows.append(InfoRow(label: "FPS", value: String(format: "%.2f", fps))) }
        if let size = values?.fileSize { rows.append(InfoRow(label: "Data Size", value: Format.bytes(Int64(size)))) }
        if dataRate > 0 {
            let value = dataRate >= 1_000_000
                ? String(format: "%.2f Mbit/s", dataRate / 1_000_000)
                : String(format: "%.0f kbit/s", dataRate / 1000)
            rows.append(InfoRow(label: "Data Rate", value: value))
        }
        if model.hasVideo {
            let size = model.displaySize
            rows.append(InfoRow(label: "Current Size", value: "\(Int(size.width)) × \(Int(size.height))"))
        }
        rows.append(InfoRow(label: "Duration", value: Format.time(model.duration) + (model.isEdited ? " (edited)" : "")))
        if let created = values?.creationDate {
            rows.append(InfoRow(label: "Added", value: created.formatted(date: .abbreviated, time: .shortened)))
        }
        return rows
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let fourCC = (String(bytes: bytes, encoding: .macOSRoman) ?? "").trimmingCharacters(in: .whitespaces)
        let names = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "dvh1": "HEVC (Dolby Vision)",
            "apco": "Apple ProRes 422 Proxy", "apcs": "Apple ProRes 422 LT", "apcn": "Apple ProRes 422",
            "apch": "Apple ProRes 422 HQ", "ap4h": "Apple ProRes 4444", "ap4x": "Apple ProRes 4444 XQ",
            "aprn": "Apple ProRes RAW", "jpeg": "Photo JPEG", "mp4v": "MPEG-4 Video", "av01": "AV1",
            "aac": "AAC", "alac": "Apple Lossless", "lpcm": "Linear PCM", ".mp3": "MPEG Layer 3",
            "ac-3": "AC-3", "ec-3": "Dolby Digital Plus", "opus": "Opus", "fLaC": "FLAC",
            "tx3g": "Subtitle", "c608": "CEA-608 Captions", "wvtt": "WebVTT",
        ]
        return names[fourCC] ?? fourCC
    }

    private static func channels(_ count: UInt32) -> String {
        switch count {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(count) channels"
        }
    }
}
