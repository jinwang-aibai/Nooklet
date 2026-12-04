import AppKit
import Foundation
import ImageIO

enum IslandSystemMedia {
    struct Payload: Decodable {
        struct Identifier: Decodable {
            let text: String?

            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let string = try? value.decode(String.self), !string.isEmpty { text = string }
                else if let integer = try? value.decode(Int64.self) { text = String(integer) }
                else { text = nil }
            }
        }

        struct Command: Decodable {
            let id: Int
            let enabled: Bool?
        }

        let bundleIdentifier: String?
        let parentApplicationBundleIdentifier: String?
        let processIdentifier: pid_t?
        let title: String?
        let artist: String?
        let album: String?
        let artworkData: String?
        let contentItemIdentifier: Identifier?
        let uniqueIdentifier: Identifier?
        let durationMicros: Double?
        let elapsedTimeMicros: Double?
        let timestampEpochMicros: Double?
        let playbackRate: Double?
        let playing: Bool?
        let supportedCommands: [Command]?
        let prohibitsSkip: Bool?
        let totalQueueCount: Int?

        var playback: IslandPlayback? {
            guard let bundle = parentApplicationBundleIdentifier ?? bundleIdentifier,
                  let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let playing else { return nil }
            let pid = processIdentifier ?? 0
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
            let application = running ?? NSRunningApplication(processIdentifier: pid)
            let duration = durationMicros.flatMap { $0.isFinite && $0 > 0 && $0 <= 1e15 ? $0 / 1e6 : nil }
            let elapsed = elapsedTimeMicros.flatMap { $0.isFinite ? max(0, $0 / 1e6) : nil }
            let timestamp = timestampEpochMicros.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0 / 1e6) : nil }
            let rate = playbackRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
            var commands = Set((supportedCommands ?? []).compactMap { command in
                command.enabled == true ? IslandTransport(rawValue: command.id) : nil
            })
            if prohibitsSkip == true || totalQueueCount == 1 { commands.subtract([.next, .previous]) }
            if duration == nil || elapsed == nil { commands.remove(.seek) }
            let trackID = contentItemIdentifier?.text ?? uniqueIdentifier?.text
                ?? [title, artist ?? "", album ?? ""].joined(separator: "\u{1F}")
            return IslandPlayback(source: .system(bundle), pid: pid, trackID: trackID, title: title, artist: artist,
                                  album: album, duration: duration, elapsed: elapsed, playing: playing, rate: rate,
                                  commands: commands, applicationName: application?.localizedName ?? bundle,
                                  sampledAt: timestamp ?? .now)
        }
    }

    private struct Update: Decodable { let payload: Payload }

    static var available: Bool {
        helperURLs() != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/perl")
    }

    static func observe() -> AsyncStream<Data> {
        let (updates, continuation) = AsyncStream<Data>.makeStream()
        let arguments = ["stream", "--no-diff", "--no-artwork", "--micros", "--debounce=75"]
        guard let (process, output) = helper(arguments) else { continuation.finish(); return updates }
        let reader = output.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(chunk)
            }
        }
        continuation.onTermination = { _ in
            reader.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }
        do { try process.run() } catch { continuation.finish() }
        return updates
    }

    static func decodeUpdate(_ data: Data) -> IslandPlayback? {
        (try? JSONDecoder().decode(Update.self, from: data))?.payload.playback
    }

    static func snapshot() -> IslandPlayback? {
        guard let data = run(["get", "--no-artwork", "--micros"]) else { return nil }
        return (try? JSONDecoder().decode(Payload.self, from: data))?.playback
    }

    static func artwork(for playback: IslandPlayback) -> CGImage? {
        guard let data = run(["get", "--micros"]), data.count <= 8_000_000,
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.playback?.identity == playback.identity,
              let encoded = payload.artworkData, let bytes = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func perform(_ command: IslandMediaCommand, playback: IslandPlayback) -> Bool {
        guard let current = snapshot(), current.identity == playback.identity,
              let transport = command.transport(for: current) else { return false }
        if case let .seek(position) = command {
            guard let duration = current.duration, position.isFinite else { return false }
            let micros = Int((min(max(0, position), duration) * 1e6).rounded())
            return run(["seek", String(micros)]) != nil
        }
        return run(["send", String(transport.rawValue)]) != nil
    }

    private static func run(_ arguments: [String]) -> Data? {
        guard let (process, output) = helper(arguments) else { return nil }
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    private static func helperURLs() -> (script: URL, framework: URL)? {
        guard let resources = Bundle.main.resourceURL, let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let script = resources.appending(path: "MediaRemoteAdapter/mediaremote-adapter.pl")
        let framework = frameworks.appending(path: "MediaRemoteAdapter.framework")
        guard FileManager.default.isReadableFile(atPath: script.path),
              FileManager.default.isReadableFile(atPath: framework.appending(path: "MediaRemoteAdapter").path) else { return nil }
        return (script, framework)
    }

    private static func helper(_ arguments: [String]) -> (Process, Pipe)? {
        guard let urls = helperURLs() else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [urls.script.path, urls.framework.path] + arguments
        process.environment = [:]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        return (process, output)
    }
}
