import AppKit
import AVFoundation

/// A short, user-initiated test uses the same input path as a recording, without opening a file.
@MainActor
final class RecordingSoundCheck: ObservableObject {
    enum Source { case system, mic }
    struct Reading {
        var level: Double = 0
        var message: String?
    }
    @Published private(set) var testing: Source?
    @Published private(set) var system = Reading()
    @Published private(set) var mic = Reading()
    @Published private(set) var microphones: [AVCaptureDevice] = []
    @Published private(set) var cameras: [AVCaptureDevice] = []
    @Published private(set) var screenAllowed = false
    @Published private(set) var micAccess = AVAuthorizationStatus.notDetermined
    private var task: Task<Void, Never>?

    func refresh() {
        microphones = RecordingDevices.devices(.audio)
        cameras = RecordingDevices.devices(.video)
        screenAllowed = CGPreflightScreenCaptureAccess()
        micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        if testing == nil { system = Reading(); mic = Reading() }
    }

    func status(_ source: Source, id: String?) -> String {
        if let message = (source == .system ? system : mic).message { return message }
        if source == .system { return L10n.text(screenAllowed ? "已授权，可检测" : "需要屏幕与系统录音权限") }
        switch micAccess {
        case .denied, .restricted: return L10n.text("麦克风权限受限")
        case .notDetermined: return L10n.text("等待麦克风授权")
        default:
            let connected = id.map { id in microphones.contains { $0.uniqueID == id } } ?? !microphones.isEmpty
            return L10n.text(connected ? "已授权，可检测" : "未连接麦克风")
        }
    }

    func check(_ source: Source, options: CaptureRecorder.Options) {
        guard task == nil else { return }
        testing = source
        set(source, Reading(message: L10n.text("检测中")))
        task = Task {
            let capture = RecordingSegment { [weak self] message in
                Task { @MainActor in
                    guard let self, self.testing == source else { return }
                    self.set(source, Reading(message: message))
                    self.task?.cancel()
                }
            }
            do {
                if source == .system {
                    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                        throw RecordingError.message(L10n.text("需要屏幕与系统录音权限"))
                    }
                } else {
                    guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecordingError.message(L10n.text("麦克风权限受限")) }
                }
                try Task.checkCancellation()
                try await capture.start(file: nil, screen: false, region: nil, sound: source == .mic ? .microphone : .system, options: options)
                var received = false
                var heard = false
                for _ in 0..<50 {
                    try await Task.sleep(for: .milliseconds(100))
                    let values = capture.currentLevels
                    let level = source == .mic ? values.mic : values.system
                    received = received || level != nil
                    heard = heard || (level ?? 0) > 0.05
                    let hint = source == .mic ? "请对着麦克风说话" : "请在电脑上播放声音"
                    set(source, Reading(level: level ?? 0, message: L10n.text((level ?? 0) > 0.05 ? "检测到声音" : hint)))
                }
                set(source, Reading(message: L10n.text(heard ? "可录制，已检测到声音" : received ? "可录制，当前无声" : "未收到音频，请重试")))
            } catch is CancellationError {
                // The configuration may have closed or recording may be starting.
            } catch { set(source, Reading(message: error.localizedDescription)) }
            try? await capture.finish()
            testing = nil
            task = nil
            screenAllowed = CGPreflightScreenCaptureAccess()
            micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }

    func cancel() {
        if let testing { set(testing, Reading()) }
        task?.cancel()
    }
    func stop() async { let current = task; cancel(); await current?.value }
    func resetMic() {
        if testing == .mic { cancel() }
        mic = Reading()
    }
    private func set(_ source: Source, _ reading: Reading) {
        if source == .mic { mic = reading } else { system = reading }
    }
}
