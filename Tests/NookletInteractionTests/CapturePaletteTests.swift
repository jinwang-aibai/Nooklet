import AppKit
@testable import Nooklet

extension InteractionTests {
    static func capturePaletteOpensSetup() async throws {
        let recorder = CaptureRecorder()
        let window = NSWindow(contentRect: CGRect(x: 140, y: 200, width: 570, height: 180), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let palette = ScreenshotPalette()
        let display = CGDisplayBounds(CGMainDisplayID())
        let selection = CGRect(x: display.midX - 80, y: display.minY + 100, width: 160, height: 100)
        palette.record = { recorder.start(.screen, region: selection) }
        let view = try require(window.contentView)
        view.addSubview(palette)
        palette.frame = CGRect(origin: CGPoint(x: 20, y: 40), size: palette.fittingSize)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let buttons = descendants(palette).compactMap { $0 as? NSButton }
        let video = try require(buttons.first { $0.accessibilityLabel() == L10n.text("录制此选区") })
        let event = try require(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        let rectangle = try require(buttons.first { $0.accessibilityLabel() == L10n.text("矩形") })
        rectangle.mouseEntered(with: event)
        try await Task.sleep(for: .milliseconds(200))
        precondition(descendants(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == L10n.text("拖动绘制矩形") })
        rectangle.mouseExited(with: event)
        precondition(!descendants(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == L10n.text("拖动绘制矩形") })
        precondition(palette.fittingSize == CGSize(width: 508, height: 44), "Unexpected palette size: \(palette.fittingSize)")
        palette.update(tool: .rectangle, canUndo: true, canRedo: true)
        precondition(palette.fittingSize.width == 546 && buttons.contains { $0.accessibilityLabel() == L10n.text("重做") && !$0.isHidden })
        palette.update(tool: nil, canUndo: false, canRedo: false)

        func surface() throws -> RegionSurface {
            try require(NSApp.windows.filter { $0.isVisible && $0.screen?.frame.origin == .zero }
                .compactMap { $0.contentView as? RegionSurface }.first)
        }
        func configuration(in view: RegionSurface) throws -> NSVisualEffectView {
            try require(view.subviews.compactMap { $0 as? NSVisualEffectView }.first { !$0.isHidden })
        }
        func controls(in root: NSView) -> [AnyObject] {
            var pending = descendants(root).flatMap { $0.accessibilityChildren() ?? [] }.map { $0 as AnyObject }
            var seen = Set<ObjectIdentifier>()
            var result: [AnyObject] = []
            while let element = pending.popLast() {
                guard seen.insert(ObjectIdentifier(element)).inserted else { continue }
                result.append(element)
                if let children = element.accessibilityChildren?() {
                    pending.append(contentsOf: children.map { $0 as AnyObject })
                }
            }
            return result
        }
        func control(_ title: String, in view: NSView) throws -> AnyObject {
            try require(controls(in: view).first { $0.accessibilityLabel?() == L10n.text(title) })
        }
        let status = RecordingStatusItem()
        status.observe(recorder)
        video.performClick(nil)
        try await Task.sleep(for: .milliseconds(180))
        let selected = try surface()
        let card = try configuration(in: selected)
        precondition(selected.region.size == selection.size && card.frame.maxY < selected.region.minY)
        precondition(recorder.selectingRegion && !recorder.preparing && recorder.active == nil && status.item == nil)
        let cancel = try control("取消", in: card)
        precondition(cancel.accessibilityPerformPress?() == true)
        try await Task.sleep(for: .milliseconds(80))
        precondition(!recorder.busy && recorder.savedURL == nil)

        let home = RecordingPanel(heading: L10n.text("录屏"), detail: "", recorder: recorder, kind: .screen)
        window.setContentSize(CGSize(width: 650, height: 360))
        window.contentView = home.view
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let choose = try control("选择录屏区域…", in: home.view)
        let homeControls = controls(in: home.view)
        precondition(!homeControls.contains { $0.accessibilityLabel?() == L10n.text("开始录屏") })
        precondition(choose.accessibilityPerformPress?() == true)
        try await Task.sleep(for: .milliseconds(100))
        let fresh = try surface()
        precondition(!window.isVisible && fresh.region.isEmpty && fresh.subviews.isEmpty && status.item == nil)
        let from = CGPoint(x: 80, y: fresh.bounds.maxY - 160)
        let to = CGPoint(x: 360, y: fresh.bounds.maxY - 80)
        let pickerWindow = try require(fresh.window)
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: pickerWindow.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }
        fresh.mouseDown(with: try mouse(.leftMouseDown, from))
        fresh.mouseDragged(with: try mouse(.leftMouseDragged, to))
        precondition(fresh.subviews.isEmpty)
        fresh.mouseUp(with: try mouse(.leftMouseUp, to))
        let options = try configuration(in: fresh)
        precondition(options.frame.maxY < fresh.region.minY && recorder.selectingRegion && recorder.remaining == 0)
        let sound = try control("录制电脑声音", in: options)
        precondition(sound.accessibilityPerformPress?() == true)
        precondition(recorder.options.screenAudio == .system && recorder.selectingRegion)
        precondition(sound.accessibilityPerformPress?() == true)
        precondition(recorder.options.screenAudio == .none)
        if CGPreflightScreenCaptureAccess() {
            recorder.options.screenDelay = 10
            recorder.options.folder = FileManager.default.temporaryDirectory
            let start = try control("开始录屏", in: options)
            precondition(start.accessibilityPerformPress?() == true)
            for _ in 0..<50 where recorder.remaining == 0 { try await Task.sleep(for: .milliseconds(20)) }
            precondition(recorder.preparing && !recorder.selectingRegion && recorder.remaining == 10 && !pickerWindow.isVisible)
        }
        recorder.stop()
        for _ in 0..<50 where recorder.busy { try await Task.sleep(for: .milliseconds(20)) }
        precondition(window.isVisible && !recorder.busy && recorder.savedURL == nil)
        print("PASS palette layout and hints, screenshot handoff, settings below the finished region, explicit Start and cancellation")
    }
}
