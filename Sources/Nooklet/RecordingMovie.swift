@preconcurrency import AVFoundation
import Foundation

enum RecordingQuality: String, Codable, CaseIterable {
    case original, hd1080, hd720
    var title: String {
        switch self { case .original: L10n.text("原始尺寸"); case .hd1080: "1080p"; case .hd720: "720p" }
    }
}

enum RecordingMovie {
    /// Assemble each interval on a common timeline. Mix the two sources into one playable audio track.
    static func render(_ segments: [URL], to file: URL) async throws {
        let composition = AVMutableComposition()
        let audioOnly = file.pathExtension == "m4a"
        let video = audioOnly ? nil : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        var audioTracks: [AVMutableCompositionTrack] = []
        var position = CMTime.zero
        for segment in segments {
            let asset = AVURLAsset(url: segment)
            defer { withExtendedLifetime(asset) {} }
            let tracks = try await asset.load(.tracks)
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
            if !audioOnly {
                guard let video, let source = tracks.first(where: { $0.mediaType == .video }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let range = try await source.load(.timeRange)
                if position == .zero { video.preferredTransform = try await source.load(.preferredTransform) }
                try video.insertTimeRange(range, of: source, at: position + range.start)
            }
            let sources = tracks.filter { $0.mediaType == .audio }
            if audioOnly && sources.isEmpty { throw CocoaError(.fileReadCorruptFile) }
            for (index, track) in sources.enumerated() {
                if index == audioTracks.count {
                    guard let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    audioTracks.append(audio)
                }
                let range = try await track.load(.timeRange)
                if range.duration > .zero { try audioTracks[index].insertTimeRange(range, of: track, at: position + range.start) }
            }
            position = position + duration
        }
        let preset = audioOnly ? AVAssetExportPresetAppleM4A : audioTracks.count > 1 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else { throw CocoaError(.fileWriteUnknown) }
        if audioTracks.count > 1 {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioTracks.map { track in
                let params = AVMutableAudioMixInputParameters(track: track)
                params.setVolume(0.75, at: .zero)
                return params
            }
            exporter.audioMix = mix
        }
        let type: AVFileType = audioOnly ? .m4a : file.pathExtension == "mp4" ? .mp4 : .mov
        if #available(macOS 15, *) {
            try await exporter.export(to: file, as: type)
        } else {
            exporter.outputURL = file
            exporter.outputFileType = type
            await exporter.export()
            guard exporter.status == .completed else { throw exporter.error ?? CocoaError(.fileWriteUnknown) }
        }
    }
}
