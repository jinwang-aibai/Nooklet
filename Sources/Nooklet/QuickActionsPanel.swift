import AppKit
import NookletCore
import SwiftUI

private extension QuickAction {
    var title: String {
        switch self {
        case .ejectDisks: L10n.text("一键推出磁盘")
        case .copyIP: L10n.text("复制本机 IP")
        case .emptyTrash: L10n.text("清空废纸篓")
        case .screenRecording: L10n.text("录屏")
        case .clipboardHistory: L10n.text("剪贴板历史")
        case .quitApps: L10n.text("退出应用")
        }
    }

    var symbol: String {
        switch self {
        case .ejectDisks: "eject.fill"
        case .copyIP: "doc.on.doc.fill"
        case .emptyTrash: "trash.fill"
        case .screenRecording: "video.fill"
        case .clipboardHistory: "list.clipboard"
        case .quitApps: "power.circle.fill"
        }
    }
}

@MainActor
final class QuickActionsPanel: ToolPanel {
    private let model: ToolboxModel

    init(heading: String, detail: String, model: ToolboxModel) {
        self.model = model
        super.init(heading: heading, detail: detail)
    }

    required init?(coder: NSCoder) { nil }

    override func makeBody() -> NSView {
        return hostPanel(QuickActionsSettings(model: model))
    }
}

@MainActor
private struct QuickActionsSettings: View {
    @ObservedObject var model: ToolboxModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { model.preferences.quickActionsMenuVisible },
                    set: { visible in model.updateDisplay { $0.quickActionsMenuVisible = visible } }
                )) {
                    Text(L10n.text("在菜单栏显示扳手图标"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.small)
                .padding(12)
                .toolboxCard()

                ToolSection(title: L10n.text("快捷工具")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 10)], spacing: 10) {
                        ForEach(QuickAction.allCases) { action in
                            Toggle(isOn: Binding(
                                get: { !model.preferences.disabledQuickActions.contains(action.id) },
                                set: { enabled in
                                    model.updateDisplay {
                                        if enabled { $0.disabledQuickActions.remove(action.id) }
                                        else { $0.disabledQuickActions.insert(action.id) }
                                    }
                                }
                            )) {
                                Label(action.title, systemImage: action.symbol)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.switch).controlSize(.small)
                            .padding(14)
                            .toolboxCard()
                        }
                    }
                }
            }
            .padding(1)
        }
        .foregroundStyle(Color(nsColor: ToolboxAppearance.ink))
    }
}

@MainActor
struct QuickActionsPopover: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject var model: ToolboxModel
    var onRecord: () -> Void
    var onSettings: () -> Void
    @State private var showsApps = false
    @State private var currentIP: String?
    @State private var ipCopied = false
    @State private var ipNotice: String?

    var body: some View {
        let enabled = model.preferences.enabledQuickActions
        let selectingApps = showsApps && enabled.contains(.quitApps)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if selectingApps {
                    Button { showsApps = false } label: { Image(systemName: "chevron.left").padding(5) }
                        .buttonStyle(ToolIconButton())
                        .accessibilityLabel(L10n.text("返回快捷操作"))
                }
                Text(selectingApps ? QuickAction.quitApps.title : L10n.text("快捷操作"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Button(action: onSettings) {
                    Image(systemName: "gearshape.fill").frame(width: 24, height: 24)
                }
                .buttonStyle(ToolIconButton())
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityLabel(L10n.text("快捷操作设置…"))
                .help(L10n.text("快捷操作设置…"))
                .foregroundStyle(Color(nsColor: ToolboxAppearance.secondary))
            }
            .padding(.leading, 12)
            .padding(.trailing, 7)
            .padding(.vertical, 6)
            .toolboxGlass(enabled: model.general.usesLiquidGlass, radius: 10)
            Divider().padding(.bottom, 4)
            if selectingApps {
                QuickQuitAppsView().padding(.horizontal, 10).padding(.bottom, 8)
            } else if enabled.isEmpty {
                Text(L10n.text("尚未开启快捷工具"))
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: ToolboxAppearance.secondary))
                    .padding([.horizontal, .bottom], 12)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(enabled) { action in
                        switch action {
                        case .ejectDisks: QuickEjectDisksView(disks: model.disks)
                        case .copyIP:
                            VStack(alignment: .leading, spacing: 3) {
                                QuickActionRow(action: action, detail: ipCopied ? L10n.text("已复制") : currentIP, perform: copyIP)
                                QuickActionNote(text: ipNotice)
                            }
                        case .emptyTrash: QuickEmptyTrashView(trash: model.trash)
                        case .screenRecording:
                            QuickRecordingControls(recorder: model.recorder, start: onRecord)
                        case .clipboardHistory:
                            QuickActionRow(action: action, detail: model.clipboard.shortcut.label) { model.clipboard.onShow?() }
                        case .quitApps:
                            QuickActionRow(action: action, showsDetails: true) { showsApps = true }
                        }
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 6)
            }
        }
        .frame(width: 242)
        .foregroundStyle(Color(nsColor: ToolboxAppearance.ink))
        .toolboxPopoverAppearance(model.general, reduceTransparency: reduceTransparency)
        .task(id: enabled.contains(.copyIP)) {
            if enabled.contains(.copyIP) { currentIP = try? IPAddresses.primaryLocal()?.address }
        }
    }

    private func copyIP() {
        ipCopied = false
        currentIP = nil
        do {
            guard let address = try IPAddresses.primaryLocal()?.address else {
                ipNotice = L10n.text("没有可用的本机 IP 地址")
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            currentIP = address
            ipCopied = pasteboard.setString(address, forType: .string)
            ipNotice = ipCopied ? nil : L10n.text("无法写入剪贴板")
        } catch {
            ipNotice = L10n.text("无法读取本机 IP 地址。%@", error.localizedDescription)
        }
    }
}

@MainActor
private struct QuickActionRow: View {
    let action: QuickAction
    var detail: String?
    var working = false
    var showsDetails = false
    var perform: () -> Void

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Image(systemName: action.symbol).frame(width: 16).accessibilityHidden(true)
                Text(action.title).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 2)
                if working {
                    ProgressView().controlSize(.small)
                } else if let detail {
                    Text(detail).font(.caption.monospacedDigit()).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color(nsColor: ToolboxAppearance.secondary))
                }
                if showsDetails {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolIconButton())
        .accessibilityLabel(action.title)
        .accessibilityValue(detail ?? "")
        .help(detail ?? action.title)
        .disabled(working)
    }
}

@MainActor
struct QuickActionNote: View {
    let text: String?

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.caption)
                .foregroundStyle(Color(nsColor: ToolboxAppearance.secondary))
                .lineLimit(3)
                .help(text)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
        }
    }
}

@MainActor
private struct QuickEjectDisksView: View {
    @ObservedObject var disks: DiskEjectModel
    @State private var requested = false

    var body: some View {
        let notifications = NSWorkspace.shared.notificationCenter
        VStack(alignment: .leading, spacing: 3) {
            QuickActionRow(action: .ejectDisks, detail: detail, working: disks.working) {
                requested = true
                Task { await disks.ejectAll() }
            }
            if requested, !disks.working {
                QuickActionNote(text: disks.errors.joined(separator: "\n"))
            }
        }
        .onAppear { disks.refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didMountNotification)) { _ in disks.refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didUnmountNotification)) { _ in disks.refresh() }
    }

    private var detail: String? {
        if requested, let result = disks.lastEjectCounts {
            return L10n.text("成功 %@ · 失败 %@", result.succeeded, result.failed)
        }
        return disks.pendingCount.map { L10n.text("待推出 %@ 项", $0) }
    }
}

@MainActor
private struct QuickEmptyTrashView: View {
    @ObservedObject var trash: EmptyTrashModel
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if confirming {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("废纸篓中的项目将永久删除。"))
                        .font(.callout)
                    HStack {
                        Spacer()
                        Button(L10n.text("取消")) { confirming = false }
                        Button(QuickAction.emptyTrash.title, role: .destructive) {
                            confirming = false
                            Task { await trash.empty() }
                        }
                    }
                }
                .padding(8)
                .toolboxCard(radius: 7)
            } else {
                QuickActionRow(action: .emptyTrash, detail: status, working: trash.working) { confirming = true }
                if case let .failed(message) = trash.feedback {
                    QuickActionNote(text: message)
                }
            }
        }
    }

    private var status: String? {
        switch trash.feedback {
        case .emptied: L10n.text("废纸篓已清空")
        case .failed: L10n.text("清空失败")
        case nil: nil
        }
    }
}

private struct QuickRecordingControls: View {
    @ObservedObject var recorder: CaptureRecorder
    let start: () -> Void

    var body: some View {
        if recorder.busy {
            HStack {
                Text(L10n.text(recorder.selectingRegion ? "正在选择录屏区域" : recorder.stopping ? "正在保存…" : recorder.paused ? "已暂停" : recorder.preparing ? "准备录制…" : "录制中"))
                    .font(.callout).monospacedDigit()
                Spacer()
                if recorder.active != nil {
                    Button { recorder.togglePause() } label: { Image(systemName: recorder.paused ? "play.fill" : "pause.fill") }
                        .help(L10n.text(recorder.paused ? "继续录制" : "暂停录制"))
                        .disabled(recorder.changingSegment)
                }
                Button { recorder.stop() } label: { Image(systemName: "stop.fill") }
                    .help(L10n.text(recorder.active == nil ? "取消录制" : "停止并保存"))
            }
            .disabled(recorder.stopping)
            .padding(6)
        } else {
            HStack(spacing: 3) {
                QuickActionRow(action: .screenRecording, detail: recorder.options.format.rawValue.uppercased(), perform: start)
                Menu {
                    Picker(L10n.text("录制范围"), selection: $recorder.options.selectRegion) {
                        Text(L10n.text("显示器")).tag(false)
                        Text(L10n.text("自选区域")).tag(true)
                    }
                    Picker(L10n.text("开始延时"), selection: $recorder.options.screenDelay) {
                        Text(L10n.text("立即")).tag(0)
                        ForEach([3, 5, 10], id: \.self) { Text(L10n.text("%@ 秒", $0)).tag($0) }
                    }
                    RecordingAudioPicker(recorder: recorder)
                    if let url = recorder.savedURL {
                        Divider()
                        Button(L10n.text("播放上次录制")) { NSWorkspace.shared.open(url) }
                        Button(L10n.text("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26)
                    .accessibilityLabel(L10n.text("录屏选项")).help(L10n.text("录屏选项"))
            }
            if recorder.savedURL == nil { QuickActionNote(text: recorder.message) }
        }
    }
}
