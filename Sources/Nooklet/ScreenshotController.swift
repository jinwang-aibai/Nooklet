import AppKit
import Combine
import NookletCore
@preconcurrency import ScreenCaptureKit

struct ScreenshotPreferences: Codable, Equatable {
    var previousRegion: CGRect?
    var previousDisplay: UInt32?
    var previousScreenSize: CGSize?
    var width = 1280
    var height = 720
    var shortcuts: [UInt32: ScreenshotShortcut] = [:]

    mutating func mergeWindowShortcut() {
        // Key 4 was the separate window action in earlier builds.
        if let old = shortcuts.removeValue(forKey: 4) {
            let region = UInt32(ScreenshotMode.region.rawValue)
            if shortcuts[region] == nil { shortcuts[region] = old }
        }
    }

    func shortcut(for mode: ScreenshotMode) -> ScreenshotShortcut {
        shortcuts[UInt32(mode.rawValue)] ?? mode.defaultShortcut
    }
}

@MainActor
final class ScreenshotController: ObservableObject {
    @Published private(set) var preferences = ScreenshotPreferences()
    @Published private(set) var recording: ScreenshotMode?
    @Published private(set) var shortcutMessage: String?
    @Published private(set) var unavailable: Set<ScreenshotMode> = []
    @Published private(set) var capturing = false
    var onError: ((Error) -> Void)?
    var onRecord: ((CGRect, NSRunningApplication?) -> Bool)?
    var onCapture: (() -> Void)?

    private let store: LocalJSONStore<ScreenshotPreferences>
    private let hotKeys = GlobalHotKeys(signature: 0x4e6f6f6b)
    private var selection: ScreenshotSelectionWindow?
    @Published private(set) var secondsRemaining = 0
    private var previousApp: NSRunningApplication?

    init(paths: AppPaths) {
        store = LocalJSONStore(url: paths.rootDirectory.appendingPathComponent("screenshot.json"))
    }

    func start() {
        do { preferences = try store.load() ?? preferences }
        catch { shortcutMessage = error.localizedDescription }
        var migrated = preferences
        migrated.mergeWindowShortcut()
        _ = save(migrated)
        hotKeys.onPress = { [weak self] id in
            if let mode = ScreenshotMode(rawValue: Int(id)) { self?.capture(mode) }
        }
        registerShortcuts()
    }

    func stop() {
        cancelRecording()
        hotKeys.stop()
        selection?.orderOut(nil)
        selection = nil
    }

    @discardableResult
    func setDimensions(width: String, height: String) -> Bool {
        guard let width = Int(width.trimmingCharacters(in: .whitespaces)),
              let height = Int(height.trimmingCharacters(in: .whitespaces)),
              (1...16_384).contains(width), (1...16_384).contains(height) else {
            return false
        }
        var next = preferences
        next.width = width
        next.height = height
        return save(next)
    }

    func beginRecording(_ mode: ScreenshotMode, in window: NSWindow?) {
        guard let window else { return }
        if recording == mode { cancelRecording(); return }
        cancelRecording()
        shortcutMessage = nil
        recording = mode
        ShortcutInput.shared.begin(in: window) { [weak self] in
            self?.shortcutMessage = L10n.text("请同时按下修饰键和另一个键。")
        } completion: { [weak self] shortcut in
            self?.recording = nil
            self?.shortcutMessage = nil
            if let shortcut { self?.setShortcut(shortcut, for: mode) }
        }
    }

    func cancelRecording() {
        if recording != nil { ShortcutInput.shared.finish(nil) }
    }

    func resetShortcut(_ mode: ScreenshotMode) {
        cancelRecording()
        setShortcut(mode.defaultShortcut, for: mode)
    }

    func capture(_ mode: ScreenshotMode, excluding windowNumber: Int? = nil) {
        if let selection { selection.makeKeyAndOrderFront(nil); return }
        guard !capturing, recording == nil else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showPermission()
            return
        }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main,
              let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
            onError?(ScreenshotError.display)
            return
        }
        let fixed = mode == .fixed ? CGSize(width: preferences.width, height: preferences.height) : nil
        let exclusions = [windowNumber].compactMap { $0 }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        if mode == .previous, preferences.previousDisplay != displayID || preferences.previousScreenSize != bounds.size || preferences.previousRegion == nil {
            onError?(ScreenshotError.noPrevious)
            return
        }
        previousApp = NSWorkspace.shared.frontmostApplication
        onCapture?()
        capturing = true
        Task {
            defer { capturing = false }
            do {
                if mode == .delayed {
                    for seconds in (1...3).reversed() {
                        secondsRemaining = seconds
                        try await Task.sleep(for: .seconds(1))
                    }
                    secondsRemaining = 0
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw ScreenshotError.display }
                let excludedWindows = content.windows.filter { exclusions.contains(Int($0.windowID)) }
                let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
                let configuration = SCStreamConfiguration()
                let pixels = CGSize(width: (filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded(),
                                    height: (filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
                if let fixed, fixed.width > pixels.width || fixed.height > pixels.height {
                    throw ScreenshotError.fixedTooLarge(pixels)
                }
                configuration.width = Int(pixels.width)
                configuration.height = Int(pixels.height)
                configuration.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                if let fixed, fixed.width > CGFloat(image.width) || fixed.height > CGFloat(image.height) {
                    throw ScreenshotError.fixedTooLarge(CGSize(width: image.width, height: image.height))
                }
                guard NSScreen.screens.contains(where: {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
                }) else {
                    throw ScreenshotError.display
                }
                var initial: CGRect?
                if mode == .full || mode == .delayed { initial = bounds }
                if mode == .previous { initial = preferences.previousRegion }
                var windows: [(CGWindowID, CGRect)] = []
                var picker: ((CGWindowID) async throws -> CGImage)?
                if mode == .region {
                    let ids = Set(content.windows.map(\.windowID))
                    let ordered = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                    for entry in ordered {
                        guard let id = entry[kCGWindowNumber as String] as? UInt32, ids.contains(id),
                              entry[kCGWindowLayer as String] as? Int == 0, !exclusions.contains(Int(id)),
                              let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                              let frame = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
                        let local = frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                        if local.intersects(bounds) { windows.append((id, local)) }
                    }
                    picker = { id in
                        guard let target = content.windows.first(where: { $0.windowID == id }) else { throw ScreenshotError.display }
                        let filter = SCContentFilter(desktopIndependentWindow: target)
                        let config = SCStreamConfiguration()
                        config.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
                        config.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    }
                }
                let overlay = ScreenshotSelectionWindow(screen: screen, image: image, fixedSize: fixed, initialRegion: initial,
                                                        windows: windows, captureWindow: picker,
                                                        onRecord: onRecord.map { start in
                    { [weak self] rect in
                        let region = rect.offsetBy(dx: display.frame.minX, dy: display.frame.minY).integral
                        guard let self, start(region, previousApp) else { return false }
                        // The recording picker owns focus until the user starts or cancels.
                        previousApp = nil
                        return true
                    }
                }, onRegion: { [weak self] region in
                    guard let self, [.region, .fixed, .previous].contains(mode) else { return }
                    var next = preferences
                    next.previousRegion = region
                    next.previousScreenSize = bounds.size
                    next.previousDisplay = displayID
                    _ = save(next)
                }) { [weak self] in
                    guard let self else { return }
                    selection?.orderOut(nil)
                    selection = nil
                    if let previousApp, previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                        previousApp.activate()
                    }
                    previousApp = nil
                }
                selection = overlay
                NSApp.activate(ignoringOtherApps: true)
                overlay.makeKeyAndOrderFront(nil)
            } catch let error as ScreenshotError {
                onError?(error)
            } catch {
                onError?(ScreenshotError.capture(error.localizedDescription))
            }
        }
    }

    static func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showPermission() {
        let alert = NSAlert()
        alert.messageText = L10n.text("截图需要屏幕录制权限")
        alert.informativeText = L10n.text("请在系统设置中允许 Nooklet 录制屏幕，再重新截图。")
        alert.addButton(withTitle: L10n.text("打开屏幕录制设置"))
        alert.addButton(withTitle: L10n.text("取消"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { Self.openPermissionSettings() }
    }

    private func registerShortcuts() {
        var failed: Set<ScreenshotMode> = []
        for mode in ScreenshotMode.allCases {
            if !hotKeys.register(preferences.shortcut(for: mode), for: UInt32(mode.rawValue)) { failed.insert(mode) }
        }
        unavailable = failed
    }

    private func setShortcut(_ shortcut: ScreenshotShortcut, for mode: ScreenshotMode) {
        let previous = preferences.shortcut(for: mode)
        if previous.keyCode == shortcut.keyCode, previous.modifiers == shortcut.modifiers, !unavailable.contains(mode) { return }
        guard !ScreenshotMode.allCases.contains(where: {
            let existing = preferences.shortcut(for: $0)
            return $0 != mode && existing.keyCode == shortcut.keyCode && existing.modifiers == shortcut.modifiers
        }), hotKeys.register(shortcut, for: UInt32(mode.rawValue)) else {
            shortcutMessage = L10n.text("这个快捷键已被占用，请换一个组合。")
            return
        }
        var next = preferences
        next.shortcuts[UInt32(mode.rawValue)] = shortcut == mode.defaultShortcut ? nil : shortcut
        if save(next) {
            unavailable.remove(mode)
            shortcutMessage = nil
        } else {
            hotKeys.unregisterAll()
            registerShortcuts()
        }
    }

    private func save(_ next: ScreenshotPreferences) -> Bool {
        if next == preferences { return true }
        do {
            try store.save(next)
            preferences = next
            return true
        } catch {
            shortcutMessage = error.localizedDescription
            return false
        }
    }
}

private enum ScreenshotError: LocalizedError {
    case display, noPrevious, fixedTooLarge(CGSize), capture(String)

    var errorDescription: String? {
        switch self {
        case .noPrevious: L10n.text("请先在当前显示器选择一次截图区域。")
        case .display: L10n.text("找不到要截图的显示器。")
        case let .fixedTooLarge(size):
            L10n.text("固定尺寸超过当前显示器的 %@ × %@ 像素。", String(Int(size.width)), String(Int(size.height)))
        case let .capture(message): L10n.text("无法截图。%@", message)
        }
    }
}
