import AppKit
import NookletCore
import SwiftUI
@testable import Nooklet

extension InteractionTests {
    static func recordingOptionsMenu() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try ToolboxModel(paths: AppPaths(rootDirectory: root))
        model.updateDisplay { $0.disabledQuickActions = Set(QuickAction.allCases.filter { $0 != .screenRecording }.map(\.id)) }
        let host = NSHostingView(rootView: QuickActionsPopover(model: model, onRecord: {
            preconditionFailure("Opening options must not start recording")
        }, onSettings: {}))
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 242, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        window.layoutIfNeeded()

        func popup(in view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton { return button }
            return view.subviews.lazy.compactMap { popup(in: $0) }.first
        }
        let button = try require(popup(in: host))
        let menu = try require(button.menu)
        for _ in 0..<3 {
            var opened = false
            let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                object: menu, queue: .main) { _ in
                    MainActor.assumeIsolated { opened = true }
                }
            // End native menu tracking without sending system-wide mouse or keyboard input.
            let dismiss = Timer(timeInterval: 0.12, repeats: true) { _ in
                MainActor.assumeIsolated { button.menu?.cancelTracking() }
            }
            RunLoop.main.add(dismiss, forMode: .common)
            button.performClick(nil)
            try await Task.sleep(for: .milliseconds(200))
            dismiss.invalidate()
            NotificationCenter.default.removeObserver(observer)
            precondition(opened && menu.numberOfItems > 1, "The recording options menu must open with options")
        }
        let audio = try require(menu.item(withTitle: L10n.text("声音来源"))?.submenu)
        let delay = try require(menu.item(withTitle: L10n.text("开始延时"))?.submenu)
        precondition(audio.item(withTitle: L10n.text("系统声音")) != nil)
        precondition(audio.item(withTitle: L10n.text("电脑声音和麦克风")) != nil)
        let microphone = try require(audio.item(withTitle: L10n.text("麦克风")))
        audio.performActionForItem(at: audio.index(of: microphone))
        let fiveSeconds = try require(delay.item(withTitle: L10n.text("%@ 秒", 5)))
        delay.performActionForItem(at: delay.index(of: fiveSeconds))
        precondition(model.recorder.options.screenAudio == .microphone && model.recorder.options.screenDelay == 5)
        precondition(model.recorder.active == nil)
        print("PASS cold and repeated opens of recording options, audio source and delay selection")
    }
}
