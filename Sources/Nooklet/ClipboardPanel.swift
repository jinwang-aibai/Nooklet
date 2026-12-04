import AppKit
import NookletCore
import SwiftUI

@MainActor
final class ClipboardPanel: ToolPanel {
    private let history: ClipboardHistory
    init(heading: String, detail: String, history: ClipboardHistory) {
        self.history = history
        super.init(heading: heading, detail: detail)
    }
    required init?(coder: NSCoder) { nil }

    override func setVisible(_ visible: Bool) { if !visible { history.cancelShortcut() } }

    override func makeBody() -> NSView {
        return hostPanel(ClipboardSettings(history: history, window: { [weak self] in self?.view.window }))
    }
}

private struct ClipboardSettings: View {
    @ObservedObject var history: ClipboardHistory
    let window: () -> NSWindow?
    @State private var copied: UUID?
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.text("最近复制")).font(.headline)
                    Text(verbatim: String(history.archive.entries.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("打开历史列表"), systemImage: "rectangle.on.rectangle") { history.onShow?() }
                        .buttonStyle(.borderless)
                    Button { history.clear() } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help(L10n.text("清空历史")).accessibilityLabel(L10n.text("清空历史"))
                        .disabled(history.archive.entries.isEmpty)
                }.padding(12)
                ClipboardSearch(query: $query).padding(.horizontal, 12).padding(.bottom, 10)
                Divider()
                let entries = history.matches(query)
                if entries.isEmpty {
                    ClipboardEmpty(searching: !query.isEmpty)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(entries) { entry in
                                Button {
                                    if history.restore(entry) { copied = entry.id }
                                } label: {
                                    HStack {
                                        ClipboardRow(entry: entry)
                                        Image(systemName: copied == entry.id ? "checkmark" : "doc.on.doc")
                                            .foregroundStyle(.secondary)
                                    }.padding(.horizontal, 11).padding(.vertical, 5)
                                }.buttonStyle(ToolIconButton()).help(L10n.text("复制到剪贴板"))
                            }
                        }.padding(5)
                    }
                }
            }.frame(maxHeight: .infinity, alignment: .top).toolboxCard()
            VStack(spacing: 0) {
                CaptureOptionRow(name: L10n.text("记录剪贴板历史"), symbol: "clock.arrow.circlepath") {
                    Toggle(L10n.text("记录剪贴板历史"), isOn: Binding(get: { history.archive.enabled }, set: { history.enable($0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!history.ready)
                }
                Divider()
                CaptureOptionRow(name: L10n.text("全局快捷键"), symbol: "keyboard") {
                    Button { history.beginShortcut(in: window()) } label: {
                        ShortcutKeys(shortcut: history.shortcut, listening: history.editingShortcut)
                    }
                    .buttonStyle(.plain).help(L10n.text("点击后按下新的快捷键，Esc 取消"))
                    .accessibilityLabel(L10n.text("更改%@的快捷键", L10n.text("剪贴板历史")))
                    Button { history.setShortcut(ClipboardHistory.defaultShortcut) } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.borderless).help(L10n.text("恢复默认")).accessibilityLabel(L10n.text("恢复默认"))
                        .disabled(history.hotKeyAvailable && history.shortcut == ClipboardHistory.defaultShortcut)
                }
            }.toolboxCard()
            if let text = history.shortcutMessage ?? (history.hotKeyAvailable ? nil : L10n.text("此快捷键未能注册。")) {
                Text(text).font(.callout).foregroundStyle(.red)
            }
            if let message = history.message { Text(message).foregroundStyle(.red) }
        }
        .padding(1)
    }
}

private struct ClipboardSearch: View {
    @Binding var query: String
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.text("搜索历史记录"), text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).accessibilityLabel(L10n.text("清除搜索"))
            }
        }.padding(.horizontal, 10).frame(height: 30)
        .background(Color(nsColor: ToolboxAppearance.raised), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct ClipboardEmpty: View {
    let searching: Bool
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: searching ? "magnifyingglass" : "list.clipboard").font(.system(size: 27, weight: .light))
            Text(L10n.text(searching ? "没有匹配的记录" : "暂无剪贴板历史")).font(.callout)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ClipboardRow: View {
    let entry: ClipboardEntry
    var body: some View {
        HStack(spacing: 10) {
            if let image = entry.previewImage {
                Image(nsImage: image).resizable().scaledToFit().padding(6).frame(width: 33, height: 33)
                    .foregroundStyle(Color(nsColor: ToolboxAppearance.teal))
                    .background(Color(nsColor: ToolboxAppearance.raised), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: entry.previewTitle).lineLimit(1).font(.system(size: 13, weight: .medium))
                Text(entry.kindName + "  ·  " + ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle())
    }
}

@MainActor
final class ClipboardPicker: NSObject, ObservableObject, NSWindowDelegate {
    private let history: ClipboardHistory
    private var destination: ClipboardPasteTarget?
    private var pendingPaste: Task<Void, Never>?
    var requiresPermission: Bool { destination?.requiresPermission == true }
    var canPaste: Bool { destination?.canPaste == true }
    private var panel: PickerPanel?
    @Published var query = "" { didSet { selectFirstIfNeeded() } }
    var entries: [ClipboardEntry] { history.matches(query) }
    @Published private(set) var selection: UUID?

    init(history: ClipboardHistory) { self.history = history }

    func show(returningTo source: ClipboardPasteTarget? = nil) {
        if panel?.isVisible == true { dismiss(); return }
        pendingPaste?.cancel()
        destination = source ?? ClipboardPasteTarget.frontmost()
        query = ""
        history.readChanges()
        selection = history.archive.entries.first?.id
        let panel = PickerPanel(contentRect: NSRect(x: 0, y: 0, width: 450, height: 380),
                                styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = L10n.text("剪贴板历史")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.handleKey = { [weak self] event in self?.handleKey(event) ?? false }
        let host = NSHostingView(rootView: ClipboardPickerList(history: history, picker: self))
        host.sizingOptions = []
        panel.contentView = host
        if let frame = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        } else { panel.center() }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) { dismiss() }
    func windowWillClose(_ notification: Notification) { dismiss() }

    func dismiss(restoreFocus: Bool = false) {
        let closing = panel
        panel = nil
        closing?.delegate = nil
        closing?.orderOut(nil)
        closing?.contentView = nil
        if restoreFocus { destination?.returnFocus() }
        destination = nil
    }

    func choose(_ entry: ClipboardEntry, copyOnly: Bool = false) {
        guard panel != nil, history.restore(entry) else { return }
        let target = destination
        let change = history.pasteboardChangeCount
        dismiss(restoreFocus: true)
        guard !copyOnly, let target, target.canPaste else { return }
        pendingPaste = Task { [history] in
            await target.paste { !Task.isCancelled && history.pasteboardChangeCount == change }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let code = event.keyCode
        let entries = self.entries
        switch code {
        case 53: dismiss(restoreFocus: true)
        case 125, 126:
            guard !entries.isEmpty else { break }
            let index = selection.flatMap { id in entries.firstIndex { $0.id == id } } ?? 0
            selection = entries[min(entries.count - 1, max(0, index + (code == 125 ? 1 : -1)))].id
        case 36, 76:
            if let entry = entries.first(where: { $0.id == selection }) { choose(entry, copyOnly: event.modifierFlags.contains(.option)) }
            else { return false }
        default: return false
        }
        return true
    }
}

private final class PickerPanel: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (firstResponder as? NSTextInputClient)?.hasMarkedText() != true, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

private struct ClipboardPickerList: View {
    @ObservedObject var history: ClipboardHistory
    @ObservedObject var picker: ClipboardPicker
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClipboardSearch(query: $picker.query)
            Divider()
            if !history.archive.enabled {
                Button(L10n.text("开始记录剪贴板历史")) { history.enable(true) }.disabled(!history.ready)
            }
            if let message = history.message { Text(message).foregroundStyle(.red) }
            if picker.requiresPermission {
                HStack {
                    Text(L10n.text("开启辅助功能权限后，可直接粘贴到原应用。")).font(.callout)
                    Spacer()
                    Button(L10n.text("打开辅助功能设置")) { ClipboardPasteTarget.requestPermission() }.controlSize(.small)
                }
            }
            if picker.entries.isEmpty {
                ClipboardEmpty(searching: !picker.query.isEmpty)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(picker.entries) { entry in
                                HStack(spacing: 0) {
                                    Button { picker.choose(entry) } label: {
                                        ClipboardRow(entry: entry).padding(6).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.text(picker.canPaste ? "粘贴到原输入框" : "复制到剪贴板"))
                                    Button { picker.choose(entry, copyOnly: true) } label: {
                                        Image(systemName: "doc.on.doc").padding(7)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(L10n.text("仅复制")).accessibilityLabel(L10n.text("仅复制"))
                                }
                                .background(entry.id == picker.selection ? Color.accentColor.opacity(0.18) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .id(entry.id)
                            }
                        }
                    }
                    .onChange(of: picker.selection) { _, selected in
                        if let selected { scroll.scrollTo(selected) }
                    }
                }
                Divider()
                HStack {
                    Text(L10n.text(picker.canPaste ? "↑↓ 选择 · 回车粘贴 · ⌥回车仅复制" : "↑↓ 选择 · 回车复制 · ⌘V 粘贴")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("清空历史"), role: .destructive) { history.clear() }.controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .onChange(of: history.archive.entries.first?.id) { _, _ in
            picker.selectFirstIfNeeded()
        }
    }
}

private extension ClipboardPicker {
    func selectFirstIfNeeded() {
        if !entries.contains(where: { $0.id == selection }) { selection = entries.first?.id }
    }
}
