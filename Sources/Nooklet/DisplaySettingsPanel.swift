import AppKit
import ApplicationServices
import NookletCore
import SwiftUI

@MainActor
final class DisplaySettingsPanel: ToolPanel {
    private let model: ToolboxModel
    var onDemo: ((IslandDemo, NSScreen?) -> Void)?

    init(model: ToolboxModel) {
        self.model = model
        super.init(heading: L10n.text("灵动岛"), detail: L10n.text("在屏幕顶部显示声音活动、通知横幅和系统指标。"))
    }

    required init?(coder: NSCoder) { nil }

    override func makeBody() -> NSView {
        return hostPanel(IslandSettingsView(model: model) { [weak self] demo in
            self?.onDemo?(demo, self?.view.window?.screen)
        })
    }
}

@MainActor
private struct IslandSettingsView: View {
    @ObservedObject var model: ToolboxModel
    var onDemo: (IslandDemo) -> Void
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: binding(\.islandEnabled)) {
                        Label(L10n.text("显示灵动岛"), systemImage: "capsule.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    Divider()
                    HStack {
                        Text(L10n.text("显示在"))
                        Spacer()
                        Picker(L10n.text("显示在"), selection: binding(\.islandDisplayMode)) {
                            Text(L10n.text("所有屏幕")).tag(IslandDisplayMode.all)
                            Text(L10n.text("仅主屏幕")).tag(IslandDisplayMode.primary)
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                .padding(14)
                .toolboxCard()
                metricSettings
                ToolSection(title: L10n.text("活动与提醒")) { activitySettings }
                ToolSection(title: L10n.text("预览")) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { previewButtons }
                        VStack(alignment: .leading, spacing: 8) { previewButtons }
                    }
                }
            }
            .padding(1)
        }
        .foregroundStyle(Color(nsColor: ToolboxAppearance.ink))
        .onAppear { trusted = AXIsProcessTrusted() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AXIsProcessTrusted()
        }
    }

    private var activitySettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: binding(\.islandShowsAudio)) {
                Label(L10n.text("显示系统音频与媒体"), systemImage: "waveform")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            if model.preferences.islandShowsAudio {
                if IslandOutputMeter.supported {
                    HStack(alignment: .firstTextBaseline) {
                        subtitle("显示应用上报的播放信息。普通声音以声波提示，首次使用声波检测需允许系统音频录制。")
                        Spacer(minLength: 0)
                        Button(L10n.text("音频权限设置…")) { openPrivacy("Privacy_ScreenCapture") }.fixedSize()
                    }
                } else {
                    subtitle("系统音频监听需要 macOS 14.2 或更新版本。")
                }
            }
            Divider()
            Toggle(isOn: binding(\.islandShowsNotifications)) {
                Label(L10n.text("显示通知预览"), systemImage: "bell.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            if model.preferences.islandShowsNotifications {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    subtitle(trusted ? "微信、企业微信等应用需在系统通知设置中开启横幅。" : "读取通知横幅需要辅助功能权限。")
                    Spacer(minLength: 0)
                    if trusted {
                        Button(L10n.text("系统通知设置")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .fixedSize()
                    } else {
                        Button(L10n.text("打开辅助功能设置")) { model.menuBar.requestAccessibility() }
                            .fixedSize()
                    }
                }
            }
            Divider()
            Toggle(isOn: binding(\.islandShowsDeviceConnections)) {
                Label(L10n.text("显示设备连接提醒"), systemImage: "cable.connector")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            if model.preferences.islandShowsDeviceConnections {
                subtitle("Apple 配件显示产品卡片和可读电量；其他设备显示名称与连接方式。")
            }
            Divider()
            Toggle(isOn: binding(\.islandShowsPower)) {
                Label(L10n.text("显示电源切换提醒"), systemImage: "powerplug")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            DisclosureGroup(L10n.text("提醒清单")) {
                VStack(alignment: .leading, spacing: 6) {
                    subtitle("消息横幅 · 应用提供的标题与预览正文")
                    subtitle("Apple 配件 · AirPods、妙控配件及有线连接的 iPhone、iPad 等")
                    subtitle("其他设备 · 蓝牙、USB、雷雳和有线音频")
                    subtitle("电源 · 接入或拔出适配器、电池百分比与可读功率")
                    subtitle("提醒从灵动岛中央展开。连续收到提醒时，下一条在原位接替。操作菜单或播放器时暂缓。")
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        }
        .padding(12)
        .toolboxCard()
    }

    @ViewBuilder private var previewButtons: some View {
        Button(L10n.text("模拟通知"), systemImage: "bell.fill") { onDemo(.notification) }
        Button(L10n.text("模拟音频"), systemImage: "waveform") { onDemo(.audio) }
        Button(L10n.text("模拟设备连接"), systemImage: "headphones") { onDemo(.device) }
        Button(L10n.text("模拟接电"), systemImage: "powerplug") { onDemo(.power) }
    }

    private var metricSettings: some View {
        ToolSection(title: L10n.text("状态指标")) {
            VStack(spacing: 0) {
                metricPicker(.left, title: "左侧圆环")
                Divider().padding(.horizontal, 12)
                metricPicker(.right, title: "右侧圆环")
            }
            .toolboxCard()
        }
    }

    private func metricPicker(_ side: IslandMetricSlots.Side, title: String) -> some View {
        HStack {
            Text(L10n.text(title))
            Spacer()
            Picker(L10n.text(title), selection: Binding(
                get: { model.preferences.islandMetrics[side] },
                set: { value in model.updateDisplay { $0.islandMetrics[side] = value } }
            )) {
                Text(L10n.text("不显示")).tag(StatusMetric?.none)
                ForEach(IslandMetricSlots.available, id: \.self) { metric in
                    Label(metric.title, systemImage: metric.symbol).tag(Optional(metric))
                }
            }
            .labelsHidden()
            .frame(minWidth: 118)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func subtitle(_ source: String) -> some View {
        Text(L10n.text(source)).font(.caption).foregroundStyle(Color(nsColor: ToolboxAppearance.secondary))
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<DisplayPreferences, Value>) -> Binding<Value> {
        Binding(get: { model.preferences[keyPath: key] }, set: { value in model.updateDisplay { $0[keyPath: key] = value } })
    }
}
