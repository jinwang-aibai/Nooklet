import AppKit
import Carbon.HIToolbox
import ImageIO
import NookletCore

extension ClipboardEntry {
    var kindName: String {
        let item = items.first ?? [:]
        if item[NSPasteboard.PasteboardType.fileURL.rawValue] != nil { return L10n.text("文件") }
        if item[NSPasteboard.PasteboardType.png.rawValue] != nil || item[NSPasteboard.PasteboardType.tiff.rawValue] != nil { return L10n.text("图像") }
        if item[NSPasteboard.PasteboardType.URL.rawValue] != nil { return L10n.text("链接") }
        return L10n.text("文本")
    }

    var previewTitle: String {
        guard let item = items.first else { return "" }
        if let data = item[NSPasteboard.PasteboardType.fileURL.rawValue],
           let file = URL(dataRepresentation: data, relativeTo: nil) {
            return items.count == 1 ? file.lastPathComponent : L10n.text("%@ 等 %@ 项", file.lastPathComponent, items.count)
        }
        if item[NSPasteboard.PasteboardType.png.rawValue] != nil || item[NSPasteboard.PasteboardType.tiff.rawValue] != nil {
            return L10n.text("图像")
        }
        for type in [NSPasteboard.PasteboardType.string, .URL] {
            if let data = item[type.rawValue] {
                return String(decoding: data.prefix(512), as: UTF8.self).split(whereSeparator: \.isNewline).joined(separator: " ")
            }
        }
        return L10n.text("格式化文本")
    }

    var previewImage: NSImage? {
        guard let item = items.first else { return nil }
        if let data = item[NSPasteboard.PasteboardType.png.rawValue] ?? item[NSPasteboard.PasteboardType.tiff.rawValue],
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64,
               kCGImageSourceCreateThumbnailWithTransform: true,
           ] as CFDictionary) {
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        let symbol = item[NSPasteboard.PasteboardType.fileURL.rawValue] == nil ? "text.alignleft" : "doc"
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
}

@MainActor
final class ClipboardHistory: ObservableObject {
    static let defaultShortcut = ScreenshotShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), keyLabel: "V")
    @Published private(set) var archive = ClipboardArchive()
    @Published private(set) var ready = false
    @Published private(set) var message: String?
    @Published private(set) var shortcut = ClipboardHistory.defaultShortcut
    @Published private(set) var editingShortcut = false
    @Published private(set) var shortcutMessage: String?
    private let shortcutStore: LocalJSONStore<ScreenshotShortcut>
    @Published private(set) var hotKeyAvailable = false
    var onShow: (() -> Void)?
    var pasteboardChangeCount: Int { pasteboard.changeCount }
    private let pasteboard: NSPasteboard
    private let url: URL
    private let writer = DispatchQueue(label: "dev.local.nooklet.clipboard-storage", qos: .utility)
    private var pendingWrite: DispatchWorkItem?
    private var revision = 0
    private let keys = GlobalHotKeys(signature: 0x4e436c70)
    private var timer: Timer?
    private var lastChange = 0

    init(paths: AppPaths, pasteboard: NSPasteboard = .general) {
        shortcutStore = LocalJSONStore(url: paths.rootDirectory.appendingPathComponent("clipboard-shortcut.json"))
        self.pasteboard = pasteboard
        url = paths.rootDirectory.appendingPathComponent("clipboard-history.plist")
    }

    func matches(_ query: String) -> [ClipboardEntry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return archive.entries }
        return archive.entries.filter { entry in
            if entry.previewTitle.localizedStandardContains(text) { return true }
            return entry.items.contains { item in
                [.string, .fileURL, .URL].contains { (type: NSPasteboard.PasteboardType) in
                    guard let data = item[type.rawValue] else { return false }
                    return String(decoding: data, as: UTF8.self).localizedStandardContains(text)
                }
            }
        }
    }

    func registerShortcut() {
        keys.onPress = { [weak self] _ in self?.onShow?() }
        do { shortcut = try shortcutStore.load() ?? Self.defaultShortcut }
        catch { shortcutMessage = error.localizedDescription }
        hotKeyAvailable = keys.register(shortcut, for: 1)
    }

    func beginShortcut(in window: NSWindow?) {
        guard let window else { return }
        if editingShortcut { cancelShortcut(); return }
        shortcutMessage = nil
        editingShortcut = true
        ShortcutInput.shared.begin(in: window) { [weak self] in
            self?.shortcutMessage = L10n.text("请同时按下修饰键和另一个键。")
        } completion: { [weak self] candidate in
            self?.editingShortcut = false
            self?.shortcutMessage = nil
            if let candidate { self?.setShortcut(candidate) }
        }
    }

    func cancelShortcut() {
        if editingShortcut { ShortcutInput.shared.finish(nil) }
    }

    func setShortcut(_ candidate: ScreenshotShortcut) {
        cancelShortcut()
        shortcutMessage = nil
        if hotKeyAvailable, candidate.keyCode == shortcut.keyCode, candidate.modifiers == shortcut.modifiers { return }
        guard keys.register(candidate, for: 1) else {
            shortcutMessage = L10n.text("这个快捷键已被占用，请换一个组合。")
            return
        }
        do {
            try shortcutStore.save(candidate)
            shortcut = candidate
            hotKeyAvailable = true
        } catch {
            keys.unregisterAll()
            hotKeyAvailable = keys.register(shortcut, for: 1)
            shortcutMessage = error.localizedDescription
        }
    }

    func load() async {
        do {
            let file = url
            archive = try await Task.detached(priority: .utility) { try ClipboardArchive.load(from: file) }.value
            ready = true
            configureMonitoring()
        } catch { message = error.localizedDescription }
    }

    func stop() {
        cancelShortcut()
        timer?.invalidate()
        timer = nil
        keys.stop()
        writer.sync {}
    }

    func enable(_ enabled: Bool) {
        guard ready, archive.enabled != enabled else { return }
        archive.enabled = enabled
        configureMonitoring()
        save()
    }

    private func configureMonitoring() {
        timer?.invalidate()
        timer = nil
        guard archive.enabled else { return }
        lastChange = pasteboard.changeCount
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readChanges() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func readChanges() {
        guard ready, archive.enabled else { return }
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny {
            message = L10n.text("请在系统设置中允许 Nooklet 访问剪贴板。")
            return
        }
        guard let items = pasteboard.pasteboardItems, !items.isEmpty, items.count <= 256 else { return }
        let privateTypes: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                                         "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]
        guard items.allSatisfy({ privateTypes.isDisjoint(with: $0.types.map(\.rawValue)) }) else { return }
        var remaining = ClipboardArchive.itemBytes
        var content: [[String: Data]] = []
        for item in items {
            var representations: [String: Data] = [:]
            var types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .rtf, .html]
            types.append(item.types.contains(.png) ? .png : .tiff)
            for type in types where item.types.contains(type) {
                guard let data = item.data(forType: type), !data.isEmpty else { continue }
                guard data.count <= remaining else { return }
                remaining -= data.count
                representations[type.rawValue] = data
            }
            // A multi-item copy must be restorable as a whole.
            guard !representations.isEmpty else { return }
            content.append(representations)
        }
        guard change == pasteboard.changeCount else { return }
        if archive.remember(ClipboardEntry(items: content)) { save() }
    }

    @discardableResult func restore(_ entry: ClipboardEntry) -> Bool {
        readChanges()
        let items = entry.items.map { data in
            let item = NSPasteboardItem()
            for (type, value) in data { item.setData(value, forType: .init(type)) }
            return item
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else {
            message = L10n.text("无法写入剪贴板")
            return false
        }
        lastChange = pasteboard.changeCount
        if archive.remember(entry) { save() }
        return true
    }

    func clear() {
        lastChange = pasteboard.changeCount
        archive.clear()
        save()
    }

    private func save() {
        revision += 1
        let current = revision
        let snapshot = archive
        let file = url
        pendingWrite?.cancel()
        let write = DispatchWorkItem { @Sendable [weak self] in
            do {
                let backed = try snapshot.saveWithMappedPayloads(to: file)
                Task { @MainActor in
                    guard let self, self.revision == current else { return }
                    self.pendingWrite = nil
                    if let backed { self.archive = backed }
                }
            } catch {
                let reason = error.localizedDescription
                Task { @MainActor in
                    guard let self, self.revision == current else { return }
                    self.pendingWrite = nil
                    self.message = reason
                }
            }
        }
        pendingWrite = write
        writer.async(execute: write)
        message = nil
    }
}
