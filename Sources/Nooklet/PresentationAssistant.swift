import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The two owners may overlap. Ending a recording must leave an ongoing presentation intact.
@MainActor
final class PresentationAssistant: ObservableObject {
    @Published private(set) var enabled = false
    @Published var highlight = true { didSet { refresh() } }
    @Published var shortcuts = true { didSet { refresh() } }
    @Published private(set) var keyboardAllowed = CGPreflightListenEventAccess()
    private var recordingKeys = false
    private var recordingClicks = false
    private var recordingBounds: CGRect?
    private var monitors: [Any] = []
    private var keyTap: CFMachPort?
    private var keySource: CFRunLoopSource?
    private var positionTimer: Timer?
    private var keyTimer: Timer?
    private var clickTimer: Timer?
    private var halo: NSPanel?
    private var keyBadge: NSPanel?
    private var clickRing: NSPanel?

    func setEnabled(_ value: Bool) {
        enabled = value
        if value && shortcuts { requestKeyboard() } else { refresh() }
    }

    func requestKeyboard() {
        keyboardAllowed = CGPreflightListenEventAccess() || CGRequestListenEventAccess()
        refresh()
    }

    func checkPermission() {
        let granted = CGPreflightListenEventAccess()
        if keyboardAllowed != granted { keyboardAllowed = granted; refresh() }
    }

    func recording(keys: Bool, clicks: Bool, bounds: CGRect?) {
        recordingKeys = keys
        recordingClicks = clicks
        recordingBounds = bounds
        refresh()
    }

    static func shortcutLabel(_ event: NSEvent) -> String? {
        guard event.type == .keyDown, !event.isARepeat else { return nil }
        if let shortcut = ScreenshotShortcut(event: event) { return shortcut.label }
        let navigation = [kVK_Escape: "⎋", kVK_Tab: "⇥", kVK_Return: "↩", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                          kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘"]
        guard !event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let key = navigation[Int(event.keyCode)] else { return nil }
        let modifiers: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return modifiers.filter { event.modifierFlags.contains($0.0) }.map(\.1).joined() + key
    }

    private func refresh() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let keySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), keySource, .commonModes) }
        if let keyTap { CFMachPortInvalidate(keyTap) }
        keyTap = nil
        keySource = nil
        positionTimer?.invalidate()
        keyTimer?.invalidate()
        clickTimer?.invalidate()
        for panel in [halo, clickRing, keyBadge] { panel?.orderOut(nil) }
        if enabled && highlight {
            if halo == nil { halo = ring(diameter: 43, color: .systemYellow) }
            moveHalo()
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.moveHalo() }
            }
            RunLoop.main.add(timer, forMode: .common)
            positionTimer = timer
        }
        var mask: NSEvent.EventTypeMask = []
        if (enabled && shortcuts || recordingKeys) && keyboardAllowed { observeShortcuts() }
        if recordingClicks { mask.formUnion([.leftMouseDown, .rightMouseDown, .otherMouseDown]) }
        guard !mask.isEmpty else { return }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) { monitors.append(monitor) }
    }

    private func observeShortcuts() {
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            MainActor.assumeIsolated {
                let assistant = Unmanaged<PresentationAssistant>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = assistant.keyTap { CGEvent.tapEnable(tap: tap, enable: true) }
                } else if type == .keyDown, !IsSecureEventInputEnabled(),
                          !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty,
                          let key = NSEvent(cgEvent: event) {
                    assistant.handle(key)
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            keyboardAllowed = false
            return
        }
        keyTap = tap
        keySource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), keySource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func moveHalo() {
        guard let halo else { return }
        let mouse = NSEvent.mouseLocation
        let origin = CGPoint(x: mouse.x - halo.frame.width / 2, y: mouse.y - halo.frame.height / 2)
        if halo.frame.origin != origin { halo.setFrameOrigin(origin) }
        if !halo.isVisible { halo.orderFrontRegardless() }
    }

    private func handle(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        if event.type != .keyDown {
            guard recordingClicks, recordingBounds?.contains(point) == true else { return }
            if clickRing == nil { clickRing = ring(diameter: 33, color: .systemRed) }
            clickRing?.setFrameOrigin(CGPoint(x: point.x - 16.5, y: point.y - 16.5))
            clickRing?.orderFrontRegardless()
            clickTimer?.invalidate()
            clickTimer = hideTimer(clickRing, after: 0.28)
            return
        }
        guard let label = Self.shortcutLabel(event),
              let bounds = recordingBounds ?? NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame else { return }
        let badge = keyBadge ?? overlay()
        keyBadge = badge
        let field = NSTextField(labelWithString: label)
        field.font = .systemFont(ofSize: 24, weight: .semibold)
        field.textColor = .white
        field.alignment = .center
        field.sizeToFit()
        let size = CGSize(width: min(bounds.width, field.frame.width + 28), height: min(bounds.height, field.frame.height + 12))
        badge.setFrame(CGRect(x: bounds.midX - size.width / 2, y: bounds.minY + min(24, max(0, bounds.height - size.height)),
                              width: size.width, height: size.height), display: false)
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        view.layer?.cornerRadius = 9
        field.frame = CGRect(x: 0, y: (size.height - field.frame.height) / 2, width: size.width, height: field.frame.height)
        view.addSubview(field)
        badge.contentView = view
        badge.orderFrontRegardless()
        keyTimer?.invalidate()
        keyTimer = hideTimer(badge, after: 1.35)
    }

    private func hideTimer(_ panel: NSPanel?, after seconds: Double) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak panel] _ in
            MainActor.assumeIsolated { panel?.orderOut(nil) }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func overlay() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        return panel
    }

    private func ring(diameter: CGFloat, color: NSColor) -> NSPanel {
        let panel = overlay()
        panel.setContentSize(CGSize(width: diameter, height: diameter))
        let ring = NSView(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        ring.wantsLayer = true
        ring.layer?.cornerRadius = diameter / 2
        ring.layer?.borderWidth = 3
        ring.layer?.borderColor = color.cgColor
        ring.layer?.backgroundColor = color.withAlphaComponent(0.15).cgColor
        panel.contentView = ring
        return panel
    }
}

struct PresentationSettings: View {
    @ObservedObject var assistant: PresentationAssistant

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(L10n.text("演示助手"), isOn: Binding(get: { assistant.enabled }, set: { assistant.setEnabled($0) }))
                .toggleStyle(.switch)
            Divider()
            Toggle(L10n.text("高亮鼠标"), isOn: $assistant.highlight)
            Toggle(L10n.text("显示快捷键"), isOn: $assistant.shortcuts)
            if assistant.enabled && assistant.shortcuts && !assistant.keyboardAllowed {
                Button(L10n.text("允许输入监控以显示快捷键")) {
                    assistant.requestKeyboard()
                    if !assistant.keyboardAllowed, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).toolboxCard()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in assistant.checkPermission() }
    }
}

@MainActor
final class PresentationPanel: ToolPanel {
    let assistant: PresentationAssistant
    init(heading: String, detail: String, assistant: PresentationAssistant) {
        self.assistant = assistant
        super.init(heading: heading, detail: detail)
    }
    required init?(coder: NSCoder) { nil }
    override func makeBody() -> NSView {
        hostPanel(VStack { PresentationSettings(assistant: assistant); Spacer() })
    }
}
