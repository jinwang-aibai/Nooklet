import AppKit
import Combine

/// Keep the system status button as the event target. The clock and both controls travel together
/// when macOS mirrors the menu bar on another display.
@MainActor
final class RecordingStatusItem: NSObject {
    private(set) var item: NSStatusItem?
    private weak var recorder: CaptureRecorder?
    private var observation: AnyCancellable?
    private var timer: Timer?
    private var lastTitle: NSAttributedString?
    private let stopIcon = iconText(controlIcon("stop.fill", color: .systemRed))
    private let pauseIcon = iconText(controlIcon("pause.fill", color: .systemRed))
    private let playIcon = iconText(controlIcon("play.fill", color: .systemOrange))

    func observe(_ recorder: CaptureRecorder) {
        self.recorder = recorder
        observation = recorder.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.update() }
        update()
    }

    private func update() {
        guard let recorder, recorder.preparing || recorder.active != nil else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            lastTitle = nil
            timer?.invalidate()
            timer = nil
            return
        }
        if item == nil {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item?.button?.target = self
            item?.button?.action = #selector(clicked(_:))
            item?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        guard let button = item?.button else { return }
        let live = recorder.active != nil
        if live && !recorder.paused && !recorder.stopping {
            if timer == nil {
                let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.renderTime() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        } else { timer?.invalidate(); timer = nil }
        renderTime()
        let stop = recorder.active?.stopTitle ?? L10n.text("取消录制")
        let toggle = L10n.text(recorder.paused ? "继续录制" : "暂停录制")
        let state = L10n.text(recorder.stopping ? "正在保存…" : recorder.paused ? "已暂停" :
                              recorder.preparing ? "准备录制…" : recorder.active == .screen ? "正在录屏" : "正在录音")
        button.isEnabled = !recorder.stopping
        button.toolTip = [state, stop, live ? toggle : nil].compactMap { $0 }.joined(separator: " · ")
        button.setAccessibilityLabel(state)
        var actions = [NSAccessibilityCustomAction(name: stop) { [weak self] in self?.stopRecording() ?? false }]
        if live && !recorder.changingSegment {
            actions.append(NSAccessibilityCustomAction(name: toggle) { [weak self] in self?.pauseRecording() ?? false })
        }
        button.setAccessibilityCustomActions(actions)
    }

    private func renderTime() {
        guard let button = item?.button, let recorder else { return }
        let seconds = recorder.elapsed
        let text = recorder.preparing ? (recorder.remaining > 0 ? L10n.text("%@ 秒", recorder.remaining) : L10n.text("准备中"))
            : String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        let title = NSMutableAttributedString(attributedString: stopIcon)
        title.append(NSAttributedString(string: " " + text + " ", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)]))
        if recorder.active != nil { title.append(recorder.paused ? playIcon : pauseIcon) }
        guard lastTitle?.isEqual(to: title) != true else { return }
        lastTitle = title
        button.attributedTitle = title
        button.setAccessibilityValue(text)
    }

    private static func iconText(_ image: NSImage) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -3, width: 15, height: 15)
        return NSAttributedString(attachment: attachment)
    }

    private static func controlIcon(_ glyph: String, color: NSColor) -> NSImage {
        let size = CGSize(width: 15, height: 15)
        let mark = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.white]))
        return NSImage(size: size, flipped: false) { bounds in
            color.setFill()
            NSBezierPath(ovalIn: bounds).fill()
            mark?.draw(in: bounds.insetBy(dx: 4, dy: 4))
            return true
        }
    }

    @objc private func clicked(_ button: NSStatusBarButton) {
        guard let recorder, !recorder.stopping else { return }
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, let window = button.window {
            let point = event.window === window ? event.locationInWindow : window.mouseLocationOutsideOfEventStream
            let x = button.convert(point, from: nil).x
            if x <= button.bounds.minX + 24 { _ = stopRecording(); return }
            if recorder.active != nil, x >= button.bounds.maxX - 24 { _ = pauseRecording(); return }
        }
        let menu = NSMenu()
        if recorder.active != nil {
            let pause = menu.addItem(withTitle: L10n.text(recorder.paused ? "继续录制" : "暂停录制"), action: #selector(toggle), keyEquivalent: "")
            pause.target = self
            if recorder.changingSegment { pause.action = nil }
        }
        menu.addItem(withTitle: recorder.active?.stopTitle ?? L10n.text("取消录制"), action: #selector(stop), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.minY - 3), in: button)
    }

    private func stopRecording() -> Bool {
        guard let recorder, !recorder.stopping, recorder.active != nil || recorder.preparing else { return false }
        recorder.stop()
        return true
    }

    private func pauseRecording() -> Bool {
        guard let recorder, recorder.active != nil, !recorder.changingSegment, !recorder.stopping else { return false }
        recorder.togglePause()
        return true
    }

    @objc private func stop() { _ = stopRecording() }
    @objc private func toggle() { _ = pauseRecording() }
}
