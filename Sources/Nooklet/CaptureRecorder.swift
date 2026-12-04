import AppKit
import AVFoundation
import UniformTypeIdentifiers
import NookletCore

@MainActor
final class CaptureRecorder: NSObject, ObservableObject {
    enum Kind {
        case screen, microphone
        var title: String { L10n.text(self == .screen ? "录屏" : "录音") }
        var stopTitle: String { L10n.text(self == .screen ? "停止录屏并保存" : "停止录音并保存") }
    }
    enum ScreenAudio: String, Codable, CaseIterable {
        case none, microphone, system, both
        var system: Bool { self == .system || self == .both }
        var mic: Bool { self == .microphone || self == .both }
    }
    enum Format: String, Codable { case mov, mp4 }

    struct Options: Codable, Equatable {
        var screenDelay = 0
        var audioDelay = 0
        var selectRegion = true
        var displayID: UInt32?
        var screenAudio = ScreenAudio.none
        var showClicks = false
        var durationLimit = 0
        var format = Format.mov
        var quality = RecordingQuality.original
        var folder: URL?
        // Optional fields keep preferences from earlier beta builds readable.
        var audioSource: ScreenAudio?
        var microphoneID: String?
        var cameraID: String?
        var frameRate: Int?
        var showCursor: Bool?
        var showKeys: Bool?
        var fps: Int {
            guard let frameRate, [24, 30, 60].contains(frameRate) else { return 30 }
            return frameRate
        }
        var cursorVisible: Bool { showCursor ?? true }
        func sound(for kind: Kind) -> ScreenAudio { kind == .screen ? screenAudio : audioSource ?? .microphone }
    }

    @Published var options = Options() {
        didSet {
            guard oldValue != options else { return }
            do { try store?.save(options) } catch { message = error.localizedDescription }
        }
    }
    private let store: LocalJSONStore<Options>?
    @Published private(set) var changingSegment = false
    @Published private(set) var active: Kind?
    @Published private(set) var selectingRegion = false
    @Published private(set) var preparing = false
    var busy: Bool { selectingRegion || preparing || active != nil }
    @Published private(set) var stopping = false
    @Published private(set) var paused = false
    @Published private(set) var remaining = 0
    @Published private(set) var message: String?
    @Published private(set) var savedURL: URL?
    let assistant = PresentationAssistant()
    let sounds = RecordingSoundCheck()
    var onFailure: ((String) -> Void)?
    private var segment: RecordingSegment?
    private var camera: RecordingCamera?
    private var interruption: String?
    private(set) var lastKind: Kind?
    private var preparation: Task<Void, Never>?
    private var savePanel: NSSavePanel?
    private let regionPicker = RecordingRegionPicker()
    private var capturedTime = Duration.zero
    private var limitTask: Task<Void, Never>?
    private var movieSegments: [URL] = []
    private var movieDirectory: URL?
    private var movieRegion: CGRect?
    private var sessionOptions = Options()
    private var autoNamed = false
    private var startedAt = ContinuousClock.now
    private var destination: URL?
    private var segmentFile: URL?

    init(paths: AppPaths? = nil) {
        store = paths.map { LocalJSONStore(url: $0.rootDirectory.appendingPathComponent("recording.json")) }
        do {
            if let saved = try store?.load() { options = saved }
        } catch { message = error.localizedDescription }
        super.init()
    }

    var elapsed: Int {
        Int((capturedTime + (active == nil || paused || stopping ? .zero : startedAt.duration(to: .now))).components.seconds)
    }

    func start(_ kind: Kind, region suggestedRegion: CGRect? = nil, hiding window: NSWindow? = nil,
               returningTo previousApp: NSRunningApplication? = nil) {
        guard !busy else { return }
        let previousKind = lastKind
        lastKind = kind
        selectingRegion = kind == .screen
        preparing = kind == .microphone
        let returnWindow = selectingRegion && window?.isVisible == true ? window : nil
        returnWindow?.orderOut(nil)
        preparation = Task {
            var started = false
            defer {
                if selectingRegion { lastKind = previousKind }
                selectingRegion = false
                preparing = false
                preparation = nil
                remaining = 0
                if !started, let returnWindow { returnWindow.makeKeyAndOrderFront(nil) }
                else if let previousApp, NSApp.isActive, previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    previousApp.activate()
                }
            }
            do {
                try Task.checkCancellation()
                var region: CGRect?
                if kind == .screen {
                    var initial = suggestedRegion
                    if initial == nil, !options.selectRegion {
                        let display = options.displayID ?? CGMainDisplayID()
                        guard CGDisplayIsActive(display) != 0 else {
                            throw RecordingError.message(L10n.text("所选显示器已断开，请重新选择显示器。"))
                        }
                        initial = CGDisplayBounds(display)
                    }
                    guard let confirmed = await regionPicker.select(recorder: self, initialRegion: initial) else { return }
                    region = confirmed
                    try Task.checkCancellation()
                    preparing = true
                    selectingRegion = false
                }
                // The settings under the selection remain editable until Start.
                sessionOptions = options
                autoNamed = sessionOptions.folder != nil
                message = nil
                savedURL = nil
                await sounds.stop()
                try Task.checkCancellation()
                let sound = sessionOptions.sound(for: kind)
                if kind == .microphone && sound == .none { throw RecordingError.message(L10n.text("请至少选择一种声音来源。")) }
                if kind == .screen || sound.system {
                    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                        throw RecordingError.message(L10n.text("请在系统设置中允许 Nooklet 录制屏幕。"))
                    }
                }
                if sound.mic {
                    guard await AVCaptureDevice.requestAccess(for: .audio) else {
                        throw RecordingError.message(L10n.text("请在系统设置中允许 Nooklet 使用麦克风。"))
                    }
                    guard RecordingDevices.microphone(sessionOptions.microphoneID) != nil else {
                        throw RecordingError.message(L10n.text("所选麦克风不可用，请重新选择。"))
                    }
                }
                if kind == .screen, sessionOptions.cameraID != nil {
                    guard await AVCaptureDevice.requestAccess(for: .video) else { throw RecordingError.message(L10n.text("请在系统设置中允许 Nooklet 使用摄像头。")) }
                }
                if kind == .screen && sessionOptions.showKeys == true {
                    assistant.requestKeyboard()
                    guard assistant.keyboardAllowed else { throw RecordingError.message(L10n.text("请允许输入监控，或关闭显示快捷键。")) }
                }
                try Task.checkCancellation()
                guard let output = await chooseDestination(kind) else { return }
                try Task.checkCancellation()
                try await countDown(seconds: kind == .screen ? sessionOptions.screenDelay : sessionOptions.audioDelay)
                try await beginRecording(kind, to: output, region: region, settings: sessionOptions)
                started = true
            } catch is CancellationError {
                discardEmptySession()
            } catch {
                discardEmptySession()
                report(error.localizedDescription)
            }
        }
    }

    private func chooseDestination(_ kind: Kind) async -> URL? {
        let ext = kind == .screen ? sessionOptions.format.rawValue : "m4a"
        let name = L10n.text(kind == .screen ? "录屏" : "录音")
        if let folder = sessionOptions.folder {
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
            return folder.appendingPathComponent(name + " " + stamp.string(from: Date())).appendingPathExtension(ext)
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind == .microphone ? .mpeg4Audio : (sessionOptions.format == .mp4 ? .mpeg4Movie : .quickTimeMovie)]
        panel.nameFieldStringValue = name + "." + ext
        savePanel = panel
        NSApp.activate(ignoringOtherApps: true)
        defer { savePanel = nil }
        return await panel.begin() == .OK ? panel.url : nil
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.level = max(.floating, NSApp.keyWindow?.level ?? .normal)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = options.folder
        if panel.runModal() == .OK { options.folder = panel.url }
    }

    func beginRecording(_ kind: Kind, to output: URL, region: CGRect?, settings: Options? = nil) async throws {
        sessionOptions = settings ?? options
        let directory = output.deletingLastPathComponent().appendingPathComponent(".nooklet-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        movieDirectory = directory
        destination = output
        movieRegion = region
        capturedTime = .zero
        lastKind = kind
        try await startSegment(kind)
        startedAt = .now
        active = kind
        scheduleLimit()
    }

    var levels: RecordingSegment.Levels { segment?.currentLevels ?? .init() }
    func microphoneLevel() -> Double { paused ? 0 : levels.mic ?? 0 }

    private func startSegment(_ kind: Kind) async throws {
        guard let movieDirectory else { throw CocoaError(.fileNoSuchFile) }
        let file = movieDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        let capture = RecordingSegment { [weak self] reason in
            Task { @MainActor in
                guard let self, self.segmentFile == file else { return }
                self.interruption = reason
                if self.active != nil { self.stop() }
            }
        }
        interruption = nil
        segment = capture
        segmentFile = file
        do {
            if kind == .screen {
                let quartz = movieRegion ?? CGDisplayBounds(sessionOptions.displayID ?? CGMainDisplayID())
                let bounds = CGRect(x: quartz.minX, y: CGDisplayBounds(CGMainDisplayID()).height - quartz.maxY,
                                    width: quartz.width, height: quartz.height)
                var clickOverlay = sessionOptions.showClicks
                if #available(macOS 15, *) { clickOverlay = false }
                assistant.recording(keys: sessionOptions.showKeys == true, clicks: clickOverlay, bounds: bounds)
                if let id = sessionOptions.cameraID {
                    let preview = RecordingCamera()
                    camera = preview
                    try await preview.show(deviceID: id, in: bounds)
                }
            }
            try Task.checkCancellation()
            try await capture.start(file: file, screen: kind == .screen, region: movieRegion,
                                    sound: sessionOptions.sound(for: kind), options: sessionOptions)
            try Task.checkCancellation()
            if let interruption { throw RecordingError.message(interruption) }
        } catch {
            await capture.cancel()
            try? FileManager.default.removeItem(at: file)
            clearSegment()
            throw error
        }
    }

    private func clearSegment() {
        segment = nil
        segmentFile = nil
        camera?.stop()
        camera = nil
        assistant.recording(keys: false, clicks: false, bounds: nil)
    }

    private func endSegment() async {
        if let segment, let file = segmentFile {
            do {
                try await segment.finish()
                movieSegments.append(file)
            } catch {
                // A pause or stop during startup can produce an empty final segment.
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size > 0 || movieSegments.isEmpty { failSession(error); return }
            }
        }
        clearSegment()
        changingSegment = false
        if stopping { await completeMovie() }
    }

    private func completeMovie() async {
        guard let first = movieSegments.first, let destination, let movieDirectory else {
            discardEmptySession()
            report(L10n.text("录制已结束，未生成文件。"))
            return
        }
        let failure = interruption
        do {
            if movieSegments.count == 1, destination.pathExtension.lowercased() == "mov", sessionOptions.screenAudio != .both {
                try commit(first)
            } else {
                let file = movieDirectory.appendingPathComponent("export." + destination.pathExtension.lowercased())
                try await RecordingMovie.render(movieSegments, to: file)
                try commit(file)
            }
            if let failure { report([failure, message].compactMap { $0 }.joined(separator: "\n")) }
        } catch { failSession(error) }
    }

    private func scheduleLimit() {
        limitTask?.cancel()
        guard sessionOptions.durationLimit > 0 else { return }
        let remaining = Duration.seconds(sessionOptions.durationLimit) - capturedTime
        limitTask = Task {
            do { try await Task.sleep(for: max(.zero, remaining)); stop() }
            catch { }
        }
    }

    private func freezeClock() {
        limitTask?.cancel()
        capturedTime += startedAt.duration(to: .now)
    }

    func countDown(seconds: Int) async throws {
        remaining = seconds
        defer { remaining = 0 }
        while remaining > 0 {
            try await Task.sleep(for: .seconds(1))
            remaining -= 1
        }
        try Task.checkCancellation()
    }

    func togglePause() {
        guard let active, !stopping, !changingSegment else { return }
        changingSegment = true
        if paused {
            Task {
                do {
                    try await startSegment(active)
                    if stopping { await endSegment(); return }
                    startedAt = .now
                    paused = false
                    changingSegment = false
                    scheduleLimit()
                } catch {
                    changingSegment = false
                    if stopping { await completeMovie() } else { report(error.localizedDescription) }
                }
            }
        } else {
            freezeClock()
            paused = true
            Task { await endSegment() }
        }
    }

    func stop() {
        if selectingRegion || preparing {
            preparation?.cancel()
            savePanel?.cancel(nil)
            regionPicker.finish()
        }
        guard active != nil, !stopping else { return }
        if !paused { freezeClock() }
        stopping = true
        guard !changingSegment else { return }
        changingSegment = true
        Task { await endSegment() }
    }

    private func commit(_ file: URL) throws {
        guard var output = destination, let directory = movieDirectory,
              (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else { throw CocoaError(.fileWriteUnknown) }
        let files = FileManager.default
        if autoNamed, files.fileExists(atPath: output.path) {
            let base = output.deletingPathExtension()
            var index = 2
            repeat {
                output = base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + " (\(index))")
                    .appendingPathExtension(file.pathExtension)
                index += 1
            } while files.fileExists(atPath: output.path)
        }
        if !autoNamed && files.fileExists(atPath: output.path) { _ = try files.replaceItemAt(output, withItemAt: file) }
        else { try files.moveItem(at: file, to: output) }
        try? files.removeItem(at: directory)
        resetSession()
        savedURL = output
        message = L10n.text("已保存 %@", output.lastPathComponent)
    }

    private func failSession(_ error: Error) {
        let dir = movieDirectory
        resetSession()
        report([error.localizedDescription, dir.map { L10n.text("录制文件位于 %@", $0.path) }]
            .compactMap { $0 }.joined(separator: "\n"))
    }

    private func report(_ text: String) {
        message = text
        onFailure?(text)
    }

    private func discardEmptySession() {
        if let dir = movieDirectory, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]),
           files.allSatisfy({ (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0 }) {
            try? FileManager.default.removeItem(at: dir)
        }
        resetSession()
    }

    private func resetSession() {
        limitTask?.cancel()
        limitTask = nil
        clearSegment()
        interruption = nil
        movieSegments.removeAll()
        movieDirectory = nil
        destination = nil
        active = nil
        changingSegment = false
        paused = false
        stopping = false
        autoNamed = false
    }

}
