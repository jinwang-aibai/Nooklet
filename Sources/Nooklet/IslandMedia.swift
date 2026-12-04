import AppKit
import Carbon
import CoreAudio

enum IslandPlayer: String, CaseIterable, Identifiable, Sendable {
    case music = "com.apple.Music"
    case spotify = "com.spotify.client"
    case quickTime = "com.apple.QuickTimePlayerX"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: "Apple Music"
        case .spotify: "Spotify"
        case .quickTime: "QuickTime Player"
        }
    }

    @MainActor var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).first { !$0.isTerminated }
    }
}

struct IslandPlayback: Equatable, Sendable {
    let source: IslandPlaybackSource
    let pid: pid_t
    let trackID: String
    let title: String
    let artist: String?
    let album: String?
    let duration: TimeInterval?
    let elapsed: TimeInterval?
    let playing: Bool
    let rate: Double
    let commands: Set<IslandTransport>
    let applicationName: String
    var sampledAt = Date()

    var identity: String { "\(source.bundleIdentifier):\(pid):\(trackID)" }
    var supportsLyrics: Bool { artist?.isEmpty == false && duration != nil && elapsed != nil }

    func position(at time: Date) -> TimeInterval {
        let position = (elapsed ?? 0) + (playing ? max(0, time.timeIntervalSince(sampledAt)) * rate : 0)
        return min(max(0, position), duration ?? .greatestFiniteMagnitude)
    }
}

enum IslandPlaybackSource: Equatable, Sendable {
    case automation(IslandPlayer)
    case system(String)

    var bundleIdentifier: String {
        switch self {
        case .automation(let player): player.rawValue
        case .system(let bundle): bundle
        }
    }
}

enum IslandTransport: Int, Sendable {
    case play = 0, pause = 1, toggle = 2, next = 4, previous = 5, seek = 24
}

enum IslandMediaCommand: Sendable {
    case togglePlay, previous, next, seek(TimeInterval)

    func transport(for playback: IslandPlayback) -> IslandTransport? {
        let control: IslandTransport = switch self {
        case .togglePlay: playback.commands.contains(.toggle) ? .toggle : (playback.playing ? .pause : .play)
        case .previous: .previous
        case .next: .next
        case .seek: .seek
        }
        return playback.commands.contains(control) ? control : nil
    }
}

struct IslandPlayerConnection: Equatable, Sendable {
    let player: IslandPlayer
    let pid: pid_t

    func mayExposeControls() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        var pid = pid
        var process = AudioObjectID(kAudioObjectUnknown)
        var bytes = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &bytes, &process) == noErr,
              process != kAudioObjectUnknown else { return false }
        address.mSelector = kAudioProcessPropertyIsRunningOutput
        var running: UInt32 = 0
        bytes = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &bytes, &running) == noErr && running != 0
    }
}

enum IslandMediaBridge {
    static func permission(for pid: pid_t, prompt: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        guard let descriptor = target.aeDesc else { return OSStatus(paramErr) }
        return AEDeterminePermissionToAutomateTarget(descriptor, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), prompt)
    }

    static func playback(_ player: IslandPlayer, pid: pid_t) -> IslandPlayback? {
        guard permission(for: pid, prompt: false) == noErr else { return nil }
        let session = Session(pid: pid)
        let container: NSAppleEventDescriptor
        let playing: Bool
        let positionProperty: String
        let durationProperty: String
        let identityProperty: String
        switch player {
        case .music, .spotify:
            let state = session.get("pPlS")?.enumCodeValue
            guard state == code("kPSP") || state == code("kPSp"), let track = property("pTrk") else { return nil }
            container = track
            playing = state == code("kPSP")
            positionProperty = "pPos"
            durationProperty = "pDur"
            identityProperty = player == .music ? "pPIS" : "ID  "
        case .quickTime:
            guard let document = firstDocument(), let state = session.get("play", of: document) else { return nil }
            container = document
            playing = state.booleanValue
            positionProperty = "time"
            durationProperty = "durn"
            identityProperty = "file"
        }
        guard let title = session.get("pnam", of: container)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let identity = session.get(identityProperty, of: container).flatMap {
            $0.stringValue ?? $0.fileURLValue?.absoluteString
        } ?? title
        let artist = player == .quickTime ? nil : session.get("pArt", of: container)?.stringValue
        let playerContainer = player == .quickTime ? container : nil
        let position = (session.get(positionProperty, of: playerContainer)?.doubleValue).flatMap { $0.isFinite ? max(0, $0) : nil }
        let rawDuration = (session.get(durationProperty, of: container)?.doubleValue ?? 0) / (player == .spotify ? 1_000 : 1)
        let duration = rawDuration.isFinite && rawDuration > 0 ? rawDuration : nil
        var commands: Set<IslandTransport> = [.toggle]
        if player != .quickTime { commands.formUnion([.previous, .next]) }
        if duration != nil && position != nil { commands.insert(.seek) }
        return IslandPlayback(source: .automation(player), pid: pid, trackID: identity, title: title, artist: artist,
                              album: nil, duration: duration, elapsed: position,
                              playing: playing, rate: 1, commands: commands, applicationName: player.title)
    }

    static func perform(_ command: IslandMediaCommand, playback: IslandPlayback) -> Bool {
        guard case let .automation(player) = playback.source,
              command.transport(for: playback) != nil,
              permission(for: playback.pid, prompt: false) == noErr else { return false }
        let session = Session(pid: playback.pid)
        let quickTime = player == .quickTime
        let suite = quickTime ? "MVWR" : "hook"
        let document = quickTime ? firstDocument() : nil
        switch command {
        case .togglePlay:
            let event = quickTime ? (playback.playing ? "paus" : "play") : "PlPs"
            return session.send(suite, event, direct: document) != nil
        case .previous, .next:
            guard !quickTime else { return false }
            let event = if case .previous = command { "Prev" } else { "Next" }
            return session.send(suite, event) != nil
        case .seek(let seconds):
            guard let duration = playback.duration, seconds.isFinite,
                  Self.playback(player, pid: playback.pid)?.trackID == playback.trackID,
                  let target = property(quickTime ? "time" : "pPos", of: document) else { return false }
            return session.send("core", "setd", direct: target,
                                data: NSAppleEventDescriptor(double: min(max(0, seconds), duration))) != nil
        }
    }

    private static func code(_ string: String) -> OSType {
        string.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    private static func property(_ name: String, of container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor? {
        specifier(class: OSType(cProperty), form: OSType(formPropertyID), key: NSAppleEventDescriptor(typeCode: code(name)),
                  container: container)
    }

    private static func firstDocument() -> NSAppleEventDescriptor? {
        specifier(class: code("docu"), form: OSType(formAbsolutePosition), key: NSAppleEventDescriptor(int32: 1))
    }

    private static func specifier(class type: OSType, form: OSType, key: NSAppleEventDescriptor,
                                  container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor? {
        let result = NSAppleEventDescriptor.record()
        result.setDescriptor(NSAppleEventDescriptor(typeCode: type), forKeyword: AEKeyword(keyAEDesiredClass))
        result.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        result.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        result.setDescriptor(container ?? .null(), forKeyword: AEKeyword(keyAEContainer))
        return result.coerce(toDescriptorType: DescType(typeObjectSpecifier))
    }

    private struct Session {
        let pid: pid_t

        func get(_ name: String, of container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor? {
            guard let target = property(name, of: container) else { return nil }
            return send("core", "getd", direct: target)?.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
        }

        func send(_ suite: String, _ command: String, direct: NSAppleEventDescriptor? = nil,
                  data: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor? {
            let event = NSAppleEventDescriptor(eventClass: code(suite), eventID: code(command),
                                              targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                              returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let direct { event.setParam(direct, forKeyword: AEKeyword(keyDirectObject)) }
            if let data { event.setParam(data, forKeyword: AEKeyword(keyAEData)) }
            let noPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
            guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract, noPrompt], timeout: 0.45),
                  (reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0) == 0 else { return nil }
            return reply
        }
    }
}
