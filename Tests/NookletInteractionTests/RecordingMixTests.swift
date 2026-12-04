@preconcurrency import AVFoundation
import AppKit
@testable import Nooklet

extension InteractionTests {
    static func mixBothSources(video: URL? = nil) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = try require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let composition = AVMutableComposition()
        if let video {
            let asset = AVURLAsset(url: video)
            defer { withExtendedLifetime(asset) {} }
            let source = try require(try await asset.loadTracks(withMediaType: .video).first)
            let track = try require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
            let range = CMTimeRange(start: try await source.load(.timeRange).start, duration: CMTime(value: 1, timescale: 2))
            try track.insertTimeRange(range, of: source, at: .zero)
        }
        for hz in [440, 880] {
            let url = root.appendingPathComponent("\(hz).caf")
            let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
            buffer.frameLength = buffer.frameCapacity
            let channel = try require(buffer.floatChannelData)[0]
            for i in 0..<Int(buffer.frameLength) {
                channel[i] = 0.2 * Float(sin(Double(i) * Double(hz) * 2 * .pi / 48_000))
            }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            let asset = AVURLAsset(url: url)
            let source = try require(try await asset.loadTracks(withMediaType: .audio).first)
            let track = try require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
        }
        let input = root.appendingPathComponent("two-tones.mov")
        let exporter = try require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        if #available(macOS 15, *) {
            try await exporter.export(to: input, as: .mov)
        } else {
            exporter.outputURL = input
            exporter.outputFileType = .mov
            await exporter.export()
            guard exporter.status == .completed else { throw exporter.error ?? CocoaError(.fileWriteUnknown) }
        }
        let original = try await AVURLAsset(url: input).loadTracks(withMediaType: .audio)
        precondition(original.count == 2)
        let mixed = root.appendingPathComponent(video == nil ? "mixed.m4a" : "mixed.mp4")
        try await RecordingMovie.render([input, input], to: mixed)
        let tracks = try await AVURLAsset(url: mixed).loadTracks(withMediaType: .audio)
        precondition(tracks.count == 1)
        var audioURL = mixed
        if video != nil {
            let asset = AVURLAsset(url: mixed)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            precondition(videoTracks.count == 1)
            audioURL = root.appendingPathComponent("soundtrack.m4a")
            let audioExport = try require(AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A))
            if #available(macOS 15, *) {
                try await audioExport.export(to: audioURL, as: .m4a)
            } else {
                audioExport.outputURL = audioURL
                audioExport.outputFileType = .m4a
                await audioExport.export()
                guard audioExport.status == .completed else { throw audioExport.error ?? CocoaError(.fileWriteUnknown) }
            }
        }
        let file = try AVAudioFile(forReading: audioURL)
        let buffer = try require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let data = try require(buffer.floatChannelData)[0]
        let rate = file.processingFormat.sampleRate
        precondition(abs(Double(buffer.frameLength) / rate - 1) < 0.08)
        for start in [0.1, 0.6] {
            let count = Int(rate / 4)
            for hz in [440, 880] {
                var sine = 0.0, cosine = 0.0
                for i in 0..<count {
                    let value = Double(data[Int(start * rate) + i])
                    let angle = Double(i * hz) * 2 * .pi / rate
                    sine += value * sin(angle)
                    cosine += value * cos(angle)
                }
                precondition(hypot(sine, cosine) / Double(count) > 0.02, "Missing \(hz) Hz in the mixed soundtrack")
            }
        }
        print("PASS both sources audible in one \(mixed.pathExtension.uppercased()) soundtrack before and after a pause")
    }
}
