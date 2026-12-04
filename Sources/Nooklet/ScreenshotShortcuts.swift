import AppKit
import Carbon.HIToolbox

enum ScreenshotMode: Int, CaseIterable, Codable, Identifiable {
    case full = 1, region = 2, fixed = 3, previous = 5, delayed = 6
    var id: Self { self }
    var title: String {
        switch self {
        case .full: L10n.text("全屏截图")
        case .region: L10n.text("区域或窗口")
        case .fixed: L10n.text("固定尺寸截图")
        case .previous: L10n.text("上次选区")
        case .delayed: L10n.text("延时全屏")
        }
    }
    var symbol: String {
        switch self {
        case .full: "display"
        case .region: "viewfinder"
        case .fixed: "aspectratio"
        case .previous: "selection.pin.in.out"
        case .delayed: "timer"
        }
    }
    var defaultShortcut: ScreenshotShortcut {
        let keys = [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8]
        return ScreenshotShortcut(keyCode: UInt32(keys[rawValue - 1]),
                                  modifiers: UInt32(controlKey | shiftKey), keyLabel: String(rawValue + 2))
    }
}

struct ScreenshotShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + keyLabel
    }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .control, .option]).isEmpty,
              event.keyCode != kVK_Escape, event.keyCode != kVK_Tab else { return nil }
        var modifiers: UInt32 = 0
        for (flag, carbon): (NSEvent.ModifierFlags, Int) in [(.shift, shiftKey), (.command, cmdKey),
                                                           (.control, controlKey), (.option, optionKey)] {
            if flags.contains(flag) { modifiers |= UInt32(carbon) }
        }
        let namedKeys = [kVK_Space: "␣", kVK_Return: "↩", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
                         kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                         kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
                         kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
                         kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]
        let label = namedKeys[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased()
        guard let label, !label.isEmpty, label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyLabel: label)
    }
}

@MainActor
final class ShortcutInput {
    static let shared = ShortcutInput()
    private var monitor: Any?
    private weak var window: NSWindow?
    private var completion: ((ScreenshotShortcut?) -> Void)?

    func begin(in window: NSWindow, invalid: @escaping () -> Void, completion: @escaping (ScreenshotShortcut?) -> Void) {
        finish(nil)
        self.window = window
        self.completion = completion
        window.makeFirstResponder(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            guard event.type == .keyDown, event.window === self.window else { finish(nil); return event }
            if event.keyCode == kVK_Escape { finish(nil) }
            else if !event.isARepeat {
                if let shortcut = ScreenshotShortcut(event: event) { finish(shortcut) } else { invalid() }
            }
            return nil
        }
    }

    // Registered Carbon combinations arrive here instead of as a local key-down.
    func captureRegistered(_ shortcut: ScreenshotShortcut) -> Bool {
        guard completion != nil, window?.isKeyWindow == true else { return false }
        finish(shortcut)
        return true
    }

    func finish(_ shortcut: ScreenshotShortcut?) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        let complete = completion
        completion = nil
        complete?(shortcut)
    }
}

@MainActor
final class GlobalHotKeys {
    private var handler: EventHandlerRef?
    private let signature: OSType
    private var registered: [UInt32: (ref: EventHotKeyRef, shortcut: ScreenshotShortcut)] = [:]
    var onPress: ((UInt32) -> Void)?

    init(signature: OSType) {
        self.signature = signature
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                let keys = Unmanaged<GlobalHotKeys>.fromOpaque(context).takeUnretainedValue()
                guard id.signature == keys.signature else { return OSStatus(eventNotHandledErr) }
                if let registered = keys.registered[id.id], ShortcutInput.shared.captureRegistered(registered.shortcut) { return noErr }
                keys.onPress?(id.id)
                return noErr
            }
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ shortcut: ScreenshotShortcut, for id: UInt32) -> Bool {
        guard handler != nil else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: signature, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else { return false }
        if let previous = registered.updateValue((ref, shortcut), forKey: id) { UnregisterEventHotKey(previous.ref) }
        return true
    }

    func unregisterAll() {
        for entry in registered.values { UnregisterEventHotKey(entry.ref) }
        registered.removeAll()
    }

    func stop() {
        unregisterAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        onPress = nil
    }
}
