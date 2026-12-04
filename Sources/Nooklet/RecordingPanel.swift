import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class RecordingPanel: ToolPanel {
    let recorder: CaptureRecorder
    let kind: CaptureRecorder.Kind

    init(heading: String, detail: String, recorder: CaptureRecorder, kind: CaptureRecorder.Kind) {
        self.recorder = recorder
        self.kind = kind
        super.init(heading: heading, detail: detail)
    }
    required init?(coder: NSCoder) { nil }

    override func makeBody() -> NSView {
        hostPanel(ScrollView {
            if kind == .screen {
                ScreenRecordingHome(recorder: recorder) { [weak self] in
                    guard let self else { return }
                    recorder.start(.screen, hiding: view.window)
                }.padding(1)
            } else {
                RecordingSetup(recorder: recorder, kind: .microphone) { [weak self] in self?.recorder.start(.microphone) }
                    .padding(1)
            }
        })
    }

    override func setVisible(_ visible: Bool) {
        guard kind == .microphone, !recorder.selectingRegion else { return }
        if visible { recorder.sounds.refresh() } else { recorder.sounds.cancel() }
    }
}

struct RecordingSetup: View {
    @ObservedObject var recorder: CaptureRecorder
    @ObservedObject private var sounds: RecordingSoundCheck
    let kind: CaptureRecorder.Kind
    let cancel: (() -> Void)?
    let start: () -> Void
    private var screen: Bool { kind == .screen }
    private var busy: Bool { recorder.preparing || recorder.active != nil || (recorder.selectingRegion && kind != .screen) }
    private var source: CaptureRecorder.ScreenAudio { recorder.options.sound(for: kind) }
    private var inputChoice: Binding<String> {
        Binding(get: { source.mic ? recorder.options.microphoneID ?? "" : "off" }, set: { choice in
            if choice != "off" { recorder.options.microphoneID = choice.isEmpty ? nil : choice }
            setSources(mic: choice != "off", system: source.system)
            sounds.resetMic()
        })
    }

    init(recorder: CaptureRecorder, kind: CaptureRecorder.Kind, cancel: (() -> Void)? = nil, start: @escaping () -> Void) {
        self.recorder = recorder
        self.sounds = recorder.sounds
        self.kind = kind
        self.cancel = cancel
        self.start = start
    }

    private func setSources(mic: Bool, system: Bool) {
        let choice: CaptureRecorder.ScreenAudio = mic ? (system ? .both : .microphone) : (system ? .system : .none)
        if screen { recorder.options.screenAudio = choice } else { recorder.options.audioSource = choice }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if busy { RecordingTransport(recorder: recorder) }
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    field("麦克风", "mic") {
                        Picker(L10n.text("麦克风"), selection: inputChoice) {
                            Text(L10n.text("关闭")).tag("off")
                            Text(L10n.text("系统默认")).tag("")
                            ForEach(sounds.microphones, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                            if let id = recorder.options.microphoneID, !sounds.microphones.contains(where: { $0.uniqueID == id }) {
                                Text(L10n.text("已断开的麦克风")).tag(id)
                            }
                        }
                    }
                    if screen {
                        field("清晰度", "rectangle.inset.filled") {
                            Picker(L10n.text("清晰度"), selection: $recorder.options.quality) {
                                ForEach(RecordingQuality.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                        }
                        field("帧率", "film.stack") {
                            Picker(L10n.text("帧率"), selection: Binding(get: { recorder.options.fps }, set: { recorder.options.frameRate = $0 })) {
                                ForEach([24, 30, 60], id: \.self) { Text(verbatim: "\($0) fps").tag($0) }
                            }
                        }
                        field("导出格式", "film") {
                            Picker(L10n.text("导出格式"), selection: $recorder.options.format) {
                                Text("MOV").tag(CaptureRecorder.Format.mov)
                                Text("MP4").tag(CaptureRecorder.Format.mp4)
                            }
                        }
                        field("摄像头", "web.camera") {
                            Picker(L10n.text("摄像头"), selection: $recorder.options.cameraID) {
                                Text(L10n.text("关闭")).tag(String?.none)
                                ForEach(sounds.cameras, id: \.uniqueID) { Text($0.localizedName).tag(Optional($0.uniqueID)) }
                                if let id = recorder.options.cameraID, !sounds.cameras.contains(where: { $0.uniqueID == id }) {
                                    Text(L10n.text("已断开的摄像头")).tag(Optional(id))
                                }
                            }
                        }
                    }
                    field("自动停止", "stopwatch") {
                        Picker(L10n.text("自动停止"), selection: $recorder.options.durationLimit) {
                            Text(L10n.text("手动停止")).tag(0)
                            ForEach([1, 5, 15, 30, 60], id: \.self) { Text(L10n.text("%@ 分钟", $0)).tag($0 * 60) }
                        }
                    }
                }.frame(maxWidth: .infinity)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    field("开始延时", "timer") {
                        Picker(L10n.text("开始延时"), selection: screen ? $recorder.options.screenDelay : $recorder.options.audioDelay) {
                            Text(L10n.text("立即")).tag(0)
                            ForEach([3, 5, 10], id: \.self) { Text(L10n.text("%@ 秒", $0)).tag($0) }
                        }
                    }
                    Toggle(L10n.text("录制电脑声音"), isOn: Binding(get: { source.system }, set: { setSources(mic: source.mic, system: $0) }))
                    if screen {
                        Toggle(L10n.text("显示鼠标点击"), isOn: $recorder.options.showClicks)
                        Toggle(L10n.text("显示光标"), isOn: Binding(get: { recorder.options.cursorVisible }, set: { recorder.options.showCursor = $0 }))
                        Toggle(L10n.text("显示快捷键"), isOn: Binding(get: { recorder.options.showKeys ?? false }, set: { recorder.options.showKeys = $0 }))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !busy {
                    Divider()
                    VStack(spacing: 12) {
                        Button(action: start) {
                            VStack(spacing: 5) {
                                Image(systemName: "record.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .red).font(.system(size: 34))
                                Text(L10n.text("开始")).font(.caption)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(L10n.text(screen ? "开始录屏" : "开始录音"))
                            .disabled(!screen && source == .none)
                        if let cancel {
                            Button(L10n.text("取消"), action: cancel).buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .controlSize(.small).font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(busy)
            Divider()
            HStack {
                Label(L10n.text("保存位置"), systemImage: "folder")
                Spacer()
                Menu {
                    Button(L10n.text("每次询问")) { recorder.options.folder = nil }
                    Button(L10n.text("选择文件夹…")) { recorder.chooseFolder() }
                } label: { Text(recorder.options.folder?.lastPathComponent ?? L10n.text("每次询问")).lineLimit(1) }
                .fixedSize().help(recorder.options.folder?.path ?? L10n.text("每次询问"))
            }.disabled(busy)
            Divider()
            soundRow(.system, enabled: source.system)
            soundRow(.mic, enabled: source.mic)
            if !screen && source == .none { Text(L10n.text("请至少选择一种声音来源。")).font(.caption).foregroundStyle(.secondary) }
            if kind == .microphone { RecordingResult(recorder: recorder, kind: kind) }
        }
        .padding(14).controlSize(.small).font(.callout)
        .onAppear { sounds.refresh() }
        .onDisappear { sounds.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in sounds.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in sounds.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in sounds.refresh() }
    }

    private func field(_ name: String, _ symbol: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).frame(width: 15).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(L10n.text(name)).lineLimit(1)
            Spacer(minLength: 3)
            picker().labelsHidden().frame(maxWidth: 132)
        }
    }

    private func soundRow(_ input: RecordingSoundCheck.Source, enabled: Bool) -> some View {
        let title = L10n.text(input == .mic ? "麦克风" : "电脑声音")
        let reading = input == .mic ? sounds.mic : sounds.system
        let status = sounds.status(input, id: recorder.options.microphoneID)
        let denied = input == .mic ? sounds.micAccess == .denied || sounds.micAccess == .restricted : !sounds.screenAllowed
        return HStack(spacing: 8) {
            Image(systemName: input == .mic ? "mic" : "speaker.wave.2").frame(width: 16)
            Text(title).fontWeight(.medium)
            Text(L10n.text(enabled ? "已选" : "未选")).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 3)
            if recorder.active == kind, enabled {
                TimelineView(.periodic(from: .now, by: 0.15)) { _ in
                    ProgressView(value: recorder.paused ? 0 : (input == .mic ? recorder.levels.mic : recorder.levels.system) ?? 0)
                        .frame(width: 65).accessibilityLabel(title)
                }
            } else {
                if sounds.testing == input { ProgressView(value: reading.level).frame(width: 48).accessibilityLabel(title) }
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Button(L10n.text("检测")) { sounds.check(input, options: recorder.options) }
                    .disabled(busy || sounds.testing != nil)
                if denied {
                    Button { if input == .system { ScreenshotController.openPermissionSettings() }
                        else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
                    } label: { Image(systemName: "gearshape") }.accessibilityLabel(L10n.text("打开权限设置"))
                }
            }
        }
    }
}

private struct ScreenRecordingHome: View {
    @ObservedObject var recorder: CaptureRecorder
    let chooseArea: () -> Void
    @State private var screens = NSScreen.screens

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if recorder.busy {
                RecordingTransport(recorder: recorder).padding(14).toolboxCard()
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Label(L10n.text("录制范围"), systemImage: "viewfinder")
                        Spacer()
                        Picker(L10n.text("录制范围"), selection: $recorder.options.selectRegion) {
                            Text(L10n.text("显示器")).tag(false)
                            Text(L10n.text("自选区域")).tag(true)
                        }.labelsHidden().fixedSize()
                        if !recorder.options.selectRegion {
                            Picker(L10n.text("显示器"), selection: $recorder.options.displayID) {
                                Text(L10n.text("主显示器")).tag(UInt32?.none)
                                ForEach(screens, id: \.self) { display in
                                    if let id = display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                                        Text(display.localizedName).tag(Optional(id.uint32Value))
                                    }
                                }
                                if let id = recorder.options.displayID, CGDisplayIsActive(id) == 0 {
                                    Text(L10n.text("已断开的显示器")).tag(Optional(id))
                                }
                            }.labelsHidden().fixedSize()
                        }
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Text(L10n.text("选好范围后，在选区下方配置并开始录制。"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(action: chooseArea) {
                            Label(L10n.text(recorder.options.selectRegion ? "选择录屏区域…" : "确认显示器范围…"), systemImage: "viewfinder")
                        }.buttonStyle(.borderedProminent)
                    }
                }.padding(14).toolboxCard()
            }
            RecordingResult(recorder: recorder, kind: .screen)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in screens = NSScreen.screens }
    }
}

private struct RecordingTransport: View {
    @ObservedObject var recorder: CaptureRecorder
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(recorder.paused ? Color.orange : Color.red).frame(width: 8, height: 8)
            Text(L10n.text(recorder.selectingRegion ? "正在选择录屏区域" : recorder.stopping ? "正在保存…" : recorder.preparing ? "准备录制…" : recorder.paused ? "已暂停" :
                        recorder.active == .screen ? "正在录屏" : "正在录音"))
            if recorder.remaining > 0 { Text(L10n.text("%@ 秒", recorder.remaining)) }
            else if recorder.active != nil { RecordingClock(recorder: recorder) }
            Spacer()
            if recorder.active != nil {
                Button(L10n.text(recorder.paused ? "继续录制" : "暂停录制")) { recorder.togglePause() }
                    .disabled(recorder.changingSegment)
            }
            Button(L10n.text(recorder.active == nil ? "取消录制" : "停止并保存")) { recorder.stop() }
        }.disabled(recorder.stopping)
    }
}

private struct RecordingResult: View {
    @ObservedObject var recorder: CaptureRecorder
    let kind: CaptureRecorder.Kind
    var body: some View {
        if let url = recorder.savedURL, recorder.lastKind == kind {
            HStack {
                Text(verbatim: url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L10n.text("播放")) { NSWorkspace.shared.open(url) }
                Button(L10n.text("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        } else if let message = recorder.message {
            Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

struct RecordingAudioPicker: View {
    @ObservedObject var recorder: CaptureRecorder
    var body: some View {
        Picker(L10n.text("声音来源"), selection: $recorder.options.screenAudio) {
            Text(L10n.text("无声")).tag(CaptureRecorder.ScreenAudio.none)
            Text(L10n.text("麦克风")).tag(CaptureRecorder.ScreenAudio.microphone)
            Text(L10n.text("系统声音")).tag(CaptureRecorder.ScreenAudio.system)
            Text(L10n.text("电脑声音和麦克风")).tag(CaptureRecorder.ScreenAudio.both)
        }.labelsHidden().fixedSize()
    }
}

private struct RecordingClock: View {
    @ObservedObject var recorder: CaptureRecorder
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let seconds = recorder.elapsed
            Text(verbatim: String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                .monospacedDigit()
        }
    }
}

