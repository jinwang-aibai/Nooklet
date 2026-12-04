import AppKit
import Carbon.HIToolbox

/// The destination belongs to the invocation, before the picker's search field takes focus.
@MainActor
final class ClipboardPasteTarget {
    let application: NSRunningApplication
    private weak var window: NSWindow?
    private weak var responder: NSResponder?
    private weak var field: NSControl?
    private var selectedRange: NSRange?

    private var isLocal: Bool { application.processIdentifier == ProcessInfo.processInfo.processIdentifier }
    var requiresPermission: Bool { !isLocal && !CGPreflightPostEventAccess() }

    var canPaste: Bool {
        if isLocal { return window != nil && (field != nil || responder?.responds(to: #selector(NSText.paste(_:))) == true) }
        return !application.isTerminated && !requiresPermission
    }

    static func frontmost() -> ClipboardPasteTarget? {
        NSWorkspace.shared.frontmostApplication.map(ClipboardPasteTarget.init(application:))
    }

    init(application: NSRunningApplication) {
        self.application = application
        guard isLocal else { return }
        window = NSApp.keyWindow
        responder = window?.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSControl {
            field = owner
            selectedRange = editor.selectedRange()
        }
    }

    func returnFocus() {
        if isLocal {
            guard let window, window.isVisible else { return }
            window.makeKey()
            if let field, field.window === window {
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
                if let editor = field.currentEditor(), let selectedRange,
                   NSMaxRange(selectedRange) <= (editor.string as NSString).length {
                    editor.selectedRange = selectedRange
                }
            } else if let view = responder as? NSView, view.window === window {
                window.makeFirstResponder(view)
            }
        } else if !application.isTerminated, !application.isActive {
            let front = NSWorkspace.shared.frontmostApplication
            if front == .current || front == nil {
                if NSApp.isActive { NSApp.yieldActivation(to: application) }
                application.activate()
            }
        }
    }

    func paste(whileCurrent: @MainActor () -> Bool) async {
        guard whileCurrent(), !application.isTerminated else { return }
        if isLocal {
            guard let window, window.isKeyWindow else { return }
            let target = field?.currentEditor() ?? responder
            if let target, window.firstResponder === target {
                _ = target.tryToPerform(#selector(NSText.paste(_:)), with: nil)
            }
            return
        }
        guard !requiresPermission else { return }
        // Activation from the menu bar is asynchronous. Never redirect a queued paste
        // into a different app if focus changes or the clipboard is replaced.
        let workspace = NSWorkspace.shared
        let deadline = ContinuousClock.now + .milliseconds(750)
        while workspace.frontmostApplication != application {
            guard whileCurrent(), !application.isTerminated, ContinuousClock.now < deadline,
                  workspace.frontmostApplication == nil || workspace.frontmostApplication == .current else { return }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
        }
        guard whileCurrent(), !application.isTerminated,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(application.processIdentifier)
        up.postToPid(application.processIdentifier)
    }

    static func requestPermission() {
        if !CGRequestPostEventAccess(), let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }
}
