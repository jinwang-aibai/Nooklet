@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import os

enum RecordingError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case let .message(text): text } }
}

enum RecordingDevices {
    static func devices(_ type: AVMediaType) -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = type == .audio ? [.microphone, .external] : [.builtInWideAngleCamera, .external, .continuityCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: type, position: .unspecified).devices
    }

    static func microphone(_ id: String?) -> AVCaptureDevice? {
        if let id { return devices(.audio).first { $0.uniqueID == id && $0.isConnected } }
        return AVCaptureDevice.default(for: .audio)
    }
}

/// Writer inputs and sample timestamps are confined to one queue for both capture APIs.
final class RecordingSegment: NSObject, SCStreamDelegate, SCStreamOutput, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.local.Nooklet.capture-samples", qos: .userInitiated)
    private let session = AVCaptureSession()
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var origin: CMTime?
    private var hasVideoFrame = false
    private var ending = false
    private let interruption: @Sendable (String) -> Void
    private var runtimeObserver: NSObjectProtocol?
    private var micDisconnect: NSObjectProtocol?
    private var reportedError = false

    struct Levels: Sendable {
        var system: Double?
        var mic: Double?
        fileprivate var systemAt = ContinuousClock.now
        fileprivate var micAt = ContinuousClock.now
    }
    private let levels = OSAllocatedUnfairLock(initialState: Levels())
    var currentLevels: Levels {
        var reading = levels.withLock { $0 }
        if reading.system != nil && reading.systemAt.duration(to: .now) > .milliseconds(350) { reading.system = 0 }
        if reading.mic != nil && reading.micAt.duration(to: .now) > .milliseconds(350) { reading.mic = 0 }
        return reading
    }

    init(interruption: @escaping @Sendable (String) -> Void) {
        self.interruption = interruption
    }

    func start(file: URL?, screen: Bool, region: CGRect?, sound: CaptureRecorder.ScreenAudio,
               options: CaptureRecorder.Options) async throws {
        let config = SCStreamConfiguration()
        if screen || sound.system {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let id = options.displayID ?? CGMainDisplayID()
            let display = content.displays.first { display in
                if let region { return display.frame.contains(CGPoint(x: region.midX, y: region.midY)) }
                return display.displayID == (screen ? id : CGMainDisplayID())
            }
            guard let display else { throw RecordingError.message(L10n.text("所选显示器已断开，请重新选择显示器。")) }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let crop = region.map { $0.intersection(display.frame) } ?? display.frame
            guard !crop.isEmpty else { throw RecordingError.message(L10n.text("找不到要截图的显示器。")) }
            config.sourceRect = crop.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let scale = CGFloat(filter.pointPixelScale)
            let maxHeight: CGFloat = switch options.quality {
            case .original: crop.height * scale
            case .hd1080: 1080
            case .hd720: 720
            }
            let ratio = min(scale, maxHeight / crop.height)
            config.width = screen ? max(2, Int(crop.width * ratio) / 2 * 2) : 2
            config.height = screen ? max(2, Int(crop.height * ratio) / 2 * 2) : 2
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.minimumFrameInterval = CMTime(value: 1, timescale: screen ? Int32(options.fps) : 1)
            config.showsCursor = screen && options.cursorVisible
            if #available(macOS 15, *) { config.showMouseClicks = screen && options.showClicks }
            config.capturesAudio = sound.system
            config.sampleRate = 48_000
            config.channelCount = 2
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            self.stream = stream
            // Register the screen output even for audio-only streams. No frames are written without a video input.
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if sound.system { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        }
        if let file {
            let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
            self.writer = writer
            if screen {
                videoInput = try addInput(.video, settings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: config.width, AVVideoHeightKey: config.height,
                    AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: options.fps],
                ], to: writer)
            }
            if sound.system { systemInput = try audioInput(channels: 2, writer: writer) }
            if sound.mic { micInput = try audioInput(channels: 1, writer: writer) }
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        if sound.mic {
            guard let mic = RecordingDevices.microphone(options.microphoneID) else {
                throw RecordingError.message(L10n.text("所选麦克风不可用，请重新选择。"))
            }
            let input = try AVCaptureDeviceInput(device: mic)
            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                                    AVLinearPCMBitDepthKey: 32, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1]
            guard session.canAddInput(input) else { throw RecordingError.message(L10n.text("无法打开麦克风。")) }
            session.addInput(input)
            guard session.canAddOutput(output) else { throw RecordingError.message(L10n.text("无法打开麦克风。")) }
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: queue)
            runtimeObserver = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                    object: session, queue: nil) { [weak self] note in
                self?.failed((note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? L10n.text("无法打开麦克风。"))
            }
            micDisconnect = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                    object: mic, queue: nil) { [weak self] _ in self?.failed(L10n.text("所选麦克风不可用，请重新选择。")) }
            session.startRunning()
            guard session.isRunning else { throw RecordingError.message(L10n.text("无法打开麦克风。")) }
        }
        try await stream?.startCapture()
    }

    private func addInput(_ type: AVMediaType, settings: [String: Any], to writer: AVAssetWriter) throws -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        return input
    }

    private func audioInput(channels: Int, writer: AVAssetWriter) throws -> AVAssetWriterInput {
        try addInput(.audio, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                     AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels * 96_000], to: writer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { failed(error.localizedDescription) }

    private func failed(_ message: String) {
        queue.async {
            guard !self.ending, !self.reportedError else { return }
            self.reportedError = true
            self.interruption(message)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !ending, sample.isValid, sample.dataReadiness == .ready else { return }
        switch type {
        case .screen:
            guard videoInput != nil, sample.imageBuffer != nil,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            append(sample, to: videoInput)
        case .audio:
            let level = Self.power(sample)
            levels.withLock { reading in
                reading.system = level
                reading.systemAt = .now
            }
            append(sample, to: systemInput)
        default: break
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !ending, sample.isValid else { return }
        let level = Self.power(sample)
        levels.withLock { reading in
            reading.mic = level
            reading.micAt = .now
        }
        guard micInput != nil, let clock = session.synchronizationClock else { return }
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample),
            presentationTimeStamp: CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        if sample.numSamples > 1, let format = sample.formatDescription?.audioStreamBasicDescription {
            timing.duration = CMTime(value: 1, timescale: Int32(format.mSampleRate))
        }
        var synced: CMSampleBuffer?
        if CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &synced) == noErr, let synced {
            append(synced, to: micInput)
        }
    }

    private func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard let writer, let input, writer.status == .writing else { return }
        let time = sample.presentationTimeStamp
        if origin == nil {
            writer.startSession(atSourceTime: time)
            origin = time
        }
        guard let origin, time >= origin, input.isReadyForMoreMediaData else { return }
        if input.append(sample) {
            if input === videoInput { hasVideoFrame = true }
        } else { failed(writer.error?.localizedDescription ?? L10n.text("无法写入录制文件。")) }
    }

    private static func power(_ sample: CMSampleBuffer) -> Double {
        // Both audio outputs deliver floating point PCM. Sample both channels on interleaved inputs.
        let peak: Float = (try? sample.withAudioBufferList { list, _ in
            var peak: Float = 0
            for buffer in UnsafeMutableAudioBufferListPointer(list.unsafeMutablePointer) {
                guard let data = buffer.mData else { continue }
                let values = data.assumingMemoryBound(to: Float.self)
                let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                for i in stride(from: 0, to: count, by: 3) { peak = max(peak, abs(values[i])) }
            }
            return peak
        }) ?? 0
        return max(0, min(1, (20 * log10(Double(max(0.0001, peak))) + 60) / 60))
    }

    private func stopInputs() async {
        queue.sync { ending = true }
        for observer in [runtimeObserver, micDisconnect].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        if session.isRunning { session.stopRunning() }
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
    }

    func cancel() async {
        await stopInputs()
        if writer?.status == .writing { writer?.cancelWriting() }
    }

    func finish() async throws {
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        await stopInputs()
        guard let writer else { return }
        guard writer.status == .writing, let origin, end > origin else {
            if writer.status == .writing { writer.cancelWriting() }
            throw writer.error ?? RecordingError.message(L10n.text("录制已结束，未生成文件。"))
        }
        writer.endSession(atSourceTime: end)
        for input in writer.inputs { input.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        if videoInput != nil && !hasVideoFrame { throw RecordingError.message(L10n.text("未收到屏幕画面。")) }
    }
}
