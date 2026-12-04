import AppKit
import NookletCore
import SwiftUI

@MainActor
final class ScreenshotPanel: ToolPanel {
    private let model: ScreenshotController

    init(heading: String, detail: String, model: ScreenshotController) {
        self.model = model
        super.init(heading: heading, detail: detail)
    }

    required init?(coder: NSCoder) { nil }

    override func makeBody() -> NSView {
        return hostPanel(ScreenshotSettings(model: model) { [weak self] in self?.view.window })
    }

    override func setVisible(_ visible: Bool) {
        if !visible { model.cancelRecording() }
    }
}

private struct ScreenshotSettings: View {
    @ObservedObject var model: ScreenshotController
    let window: () -> NSWindow?
    @State private var width: String
    @State private var height: String
    @State private var invalidSize = false
    @FocusState private var focused: Dimension?
    private enum Dimension { case width, height }

    init(model: ScreenshotController, window: @escaping () -> NSWindow?) {
        self.model = model
        self.window = window
        _width = State(initialValue: String(model.preferences.width))
        _height = State(initialValue: String(model.preferences.height))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ToolSection(title: L10n.text("截图方式")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                        ForEach(ScreenshotMode.allCases) { mode in
                            Button {
                                model.cancelRecording()
                                if mode != .fixed || applySize() {
                                    focused = nil
                                    model.capture(mode, excluding: window()?.windowNumber)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    CaptureGlyph(symbol: mode.symbol)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(mode.title).font(.headline)
                                        Text(hint(for: mode)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(ToolIconButton())
                            .toolboxCard()
                            .disabled(model.capturing)
                        }
                    }
                }
                ToolSection(title: ScreenshotMode.fixed.title) { dimensions }
                ToolSection(title: L10n.text("全局截图快捷键")) {
                    VStack(spacing: 0) {
                        ForEach(ScreenshotMode.allCases) { mode in
                            if mode != ScreenshotMode.allCases.first { Divider() }
                            CaptureOptionRow(name: mode.title, symbol: mode.symbol) {
                                if model.unavailable.contains(mode) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                        .help(L10n.text("此快捷键未能注册。"))
                                        .accessibilityLabel(L10n.text("此快捷键未能注册。"))
                                }
                                Button {
                                    focused = nil
                                    model.beginRecording(mode, in: window())
                                } label: {
                                    ShortcutKeys(shortcut: model.preferences.shortcut(for: mode), listening: model.recording == mode)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.text("更改%@的快捷键", mode.title))
                                .help(L10n.text("点击后按下新的快捷键，Esc 取消"))
                                Button { model.resetShortcut(mode) } label: { Image(systemName: "arrow.counterclockwise") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(L10n.text("恢复默认"))
                                    .help(L10n.text("恢复默认"))
                                    .disabled(model.preferences.shortcut(for: mode) == mode.defaultShortcut && !model.unavailable.contains(mode))
                            }
                        }
                    }
                    .toolboxCard()
                }
                if let message = model.shortcutMessage {
                    Text(message).font(.callout).foregroundStyle(.red)
                }
                Button(L10n.text("打开屏幕录制设置"), systemImage: "gear") { ScreenshotController.openPermissionSettings() }
                    .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(2)
        }
    }

    private func hint(for mode: ScreenshotMode) -> String {
        switch mode {
        case .region: L10n.text("单击窗口，或拖动选择范围")
        case .full: L10n.text("截取指针所在的显示器")
        case .fixed: L10n.text("按指定像素尺寸取景")
        case .previous: L10n.text("复用上次的区域与位置")
        case .delayed: model.secondsRemaining > 0 ? L10n.text("%@ 秒", model.secondsRemaining) : L10n.text("3 秒后截取全屏")
        }
    }

    @ViewBuilder private var dimensions: some View {
        HStack(spacing: 8) {
            TextField(L10n.text("宽度"), text: $width)
                .focused($focused, equals: .width)
                .accessibilityLabel(L10n.text("宽度"))
                .frame(width: 80)
                .monospacedDigit()
            Text("×").foregroundStyle(.secondary)
            TextField(L10n.text("高度"), text: $height)
                .focused($focused, equals: .height)
                .accessibilityLabel(L10n.text("高度"))
                .frame(width: 80)
                .monospacedDigit()
            Text("px").foregroundStyle(.secondary)
            Menu(L10n.text("常用尺寸")) {
                ForEach([[1280, 720], [1920, 1080], [1080, 1080]], id: \.self) { preset in
                    Button("\(preset[0]) × \(preset[1])") {
                        width = String(preset[0])
                        height = String(preset[1])
                        _ = applySize()
                        focused = nil
                    }
                }
            }
            .fixedSize()
        }
        .onChange(of: [width, height]) { _, values in
            if model.setDimensions(width: values[0], height: values[1]) { invalidSize = false }
        }
        .onSubmit {
            if focused == .width { focused = .height }
            else if applySize() { focused = nil }
        }
        .onChange(of: focused) { old, new in
            if new != nil { model.cancelRecording() }
            if old != nil && new == nil { _ = applySize() }
        }
        if invalidSize {
            Text(L10n.text("宽度和高度需为 1 到 16384 之间的整数。"))
                .font(.callout)
                .foregroundStyle(Color(nsColor: ToolboxAppearance.red))
        }
    }

    @discardableResult
    private func applySize() -> Bool {
        guard let w = Int(width.trimmingCharacters(in: .whitespaces)),
              let h = Int(height.trimmingCharacters(in: .whitespaces)),
              (1...16_384).contains(w), (1...16_384).contains(h) else {
            invalidSize = true
            return false
        }
        invalidSize = false
        return model.setDimensions(width: String(w), height: String(h))
    }
}
