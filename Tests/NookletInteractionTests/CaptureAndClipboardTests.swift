import AppKit
import Carbon.HIToolbox
import AVFoundation
@testable import Nooklet
import NookletCore

extension InteractionTests {
    static func clickingAWindowOrDraggingARegion() async throws {
        _ = NSApplication.shared
        let screen = try require(NSScreen.main)
        let context = try require(CGContext(data: nil, width: Int(screen.frame.width), height: Int(screen.frame.height),
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try require(context.makeImage())
        let front = CGRect(x: 20, y: 50, width: 90, height: 80)
        let rear = CGRect(x: 35, y: 65, width: 150, height: 150)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for click in [false, true] {
            var picked: [CGWindowID] = []
            var recordingArea: CGRect?
            let window = ScreenshotSelectionWindow(screen: screen, image: image, fixedSize: nil, windows: [(1, front), (2, rear)],
                captureWindow: { id in
                    picked.append(id)
                    return try require(image.cropping(to: front))
                }, pasteboard: board, onRecord: { recordingArea = $0; return true }, onFinish: {})
            window.setFrameOrigin(CGPoint(x: screen.frame.minX - screen.frame.width - 200, y: screen.frame.minY))
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            let view = try require(window.contentView)
            func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 0))
            }
            let point = CGPoint(x: 55, y: 80)
            view.mouseMoved(with: try event(.mouseMoved, CGPoint(x: 170, y: 200)))
            view.mouseMoved(with: try event(.mouseMoved, point))
            view.mouseDown(with: try event(.leftMouseDown, point))
            let end = click ? CGPoint(x: 56, y: 81) : CGPoint(x: 180, y: 210)
            view.mouseDragged(with: try event(.leftMouseDragged, end))
            precondition(picked.isEmpty)
            view.mouseUp(with: try event(.leftMouseUp, end))
            await Task.yield()
            let canvas = try require(view.subviews.compactMap { $0 as? ScreenshotCanvas }.first)
            precondition(picked == (click ? [1] : []))
            precondition(canvas.frame == (click ? front : CGRect(x: 55, y: 80, width: 125, height: 130)))
            view.mouseMoved(with: try event(.mouseMoved, .zero))
            let palette = try require(view.subviews.compactMap { $0 as? ScreenshotPalette }.first)
            palette.record?()
            precondition(recordingArea == canvas.frame)
            precondition(canvas.frame.size == (click ? front.size : CGSize(width: 125, height: 130)))
        }
        print("PASS click the frontmost window or drag across it")
    }

    static func legacyScreenshotShortcuts() throws {
        let key = #"{"keyCode":9,"modifiers":256,"keyLabel":"V"}"#
        let data = Data(#"{"width":1200,"height":800,"shortcuts":[4,"#.utf8) + Data(key.utf8) + Data("]}".utf8)
        var prefs = try JSONDecoder().decode(ScreenshotPreferences.self, from: data)
        prefs.mergeWindowShortcut()
        precondition(prefs.width == 1200 && prefs.shortcut(for: .region).keyCode == 9 && prefs.shortcuts[4] == nil)
        prefs.shortcuts[4] = ScreenshotMode.full.defaultShortcut
        prefs.mergeWindowShortcut()
        precondition(prefs.shortcut(for: .region).keyCode == 9)
        print("PASS legacy window shortcut migration")
    }

    static func clipboardShortcutAndRecordingPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try AppPaths(rootDirectory: root)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let held = GlobalHotKeys(signature: 0x4e546573)
        defer { held.stop() }
        let mods = UInt32(optionKey | controlKey | shiftKey)
        let first = ScreenshotShortcut(keyCode: UInt32(kVK_F17), modifiers: mods, keyLabel: "F17")
        let occupied = ScreenshotShortcut(keyCode: UInt32(kVK_F18), modifiers: mods, keyLabel: "F18")
        precondition(held.register(occupied, for: 1))
        var history = ClipboardHistory(paths: paths, pasteboard: board)
        history.setShortcut(first)
        precondition(history.hotKeyAvailable && history.shortcut == first)
        history.setShortcut(occupied)
        precondition(history.shortcut == first && history.hotKeyAvailable && history.shortcutMessage != nil)
        history.stop()
        history = ClipboardHistory(paths: paths, pasteboard: board)
        history.registerShortcut()
        precondition(history.hotKeyAvailable && history.shortcut == first)
        history.stop()
        let recorder = CaptureRecorder(paths: paths)
        recorder.options.folder = root
        recorder.options.format = .mp4
        recorder.options.quality = .hd720
        recorder.options.durationLimit = 60
        precondition(CaptureRecorder(paths: paths).options == recorder.options)
        print("PASS shortcut assignment, conflict recovery and reloading recording preferences")
    }

    static func clipboardHistoryAndPicker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try AppPaths(rootDirectory: root)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var history = ClipboardHistory(paths: paths, pasteboard: board)
        await history.load()
        history.enable(true)
        func copy(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
            history.readChanges()
        }
        copy("first")
        copy("second")
        precondition(history.archive.entries.map(\.previewTitle) == ["second", "first"])
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 240, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = FixturePasteView(frame: window.contentView!.bounds)
        field.board = board
        field.string = "left [old] right"
        window.contentView = field
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<50 where NSApp.keyWindow !== window { try await Task.sleep(for: .milliseconds(20)) }
        precondition(NSApp.keyWindow === window, "The fixture window must own keyboard focus")
        window.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: 5, length: 5))

        let picker = ClipboardPicker(history: history)
        func openPicker() throws -> NSWindow {
            picker.show(returningTo: ClipboardPasteTarget(application: .current))
            return try require(NSApp.windows.first { $0.isVisible && $0.title == L10n.text("剪贴板历史") })
        }
        func press(_ key: UInt16, on panel: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
            panel.sendEvent(try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)))
        }

        let panel = try openPicker()
        precondition(picker.canPaste, "The local input must be a paste target")
        try press(125, on: panel)
        try press(36, on: panel)
        try await Task.sleep(for: .milliseconds(40))
        precondition(!panel.isVisible && board.string(forType: .string) == "first")
        precondition(field.string == "left first right", "Expected replacement, got \(field.string); key window: \(window.isKeyWindow), first responder: \(String(describing: window.firstResponder))")
        history.readChanges()
        precondition(history.archive.entries.map(\.previewTitle) == ["first", "second"])

        let copyPanel = try openPicker()
        try press(125, on: copyPanel)
        try press(36, on: copyPanel, modifiers: .option)
        try await Task.sleep(for: .milliseconds(40))
        precondition(!copyPanel.isVisible && field.string == "left first right" && board.string(forType: .string) == "second")
        field.paste(nil)
        precondition(field.string == "left firstsecond right", "The restored clipboard should also work with a subsequent manual paste")

        let escapePanel = try openPicker()
        try press(53, on: escapePanel)
        precondition(field.string == "left firstsecond right" && board.string(forType: .string) == "second")
        let secret = NSPasteboardItem()
        secret.setString("private fixture", forType: .string)
        secret.setString("1", forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        board.writeObjects([secret])
        history.readChanges()
        precondition(history.archive.entries.count == 2)
        let files = ["a.txt", "b.txt"].map { root.appendingPathComponent($0) as NSURL }
        board.clearContents()
        precondition(board.writeObjects(files))
        history.readChanges()
        let fileEntry = try require(history.archive.entries.first)
        precondition(fileEntry.items.count == 2)
        copy("replaced files")
        precondition(history.restore(fileEntry))
        precondition(board.readObjects(forClasses: [NSURL.self]) as? [NSURL] == files)
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let imageData = try require(bitmap.representation(using: .png, properties: [:]))
        board.clearContents()
        board.setData(imageData, forType: .png)
        history.readChanges()
        history.stop()
        history = ClipboardHistory(paths: paths, pasteboard: board)
        await history.load()
        precondition(history.archive.enabled)
        let image = try require(history.archive.entries.first)
        copy("replaced image")
        precondition(history.restore(image) && board.data(forType: .png) == imageData)
        history.clear()
        history.readChanges()
        precondition(history.archive.entries.isEmpty && board.data(forType: .png) == imageData)
        history.stop()
        let saved = try ClipboardArchive.load(from: root.appendingPathComponent("clipboard-history.plist"))
        precondition(saved.entries.isEmpty)
        print("PASS direct paste into the original text selection, copy only, manual paste, Escape, file/image reuse, restart and clear")
    }

    static func adjustRecordingArea() throws {
        let window = NSWindow(contentRect: CGRect(x: -2200, y: -1200, width: 600, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let surface = RegionSurface(frame: CGRect(x: 0, y: 0, width: 600, height: 400), recorder: CaptureRecorder())
        window.contentView = surface
        var confirmed: CGRect?
        surface.finish = { confirmed = $0 }
        func drag(_ from: CGPoint, _ to: CGPoint) throws {
            for (type, point) in [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, to), (.leftMouseUp, to)] {
                let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
                switch type {
                case .leftMouseDown: surface.mouseDown(with: event)
                case .leftMouseDragged: surface.mouseDragged(with: event)
                default: surface.mouseUp(with: event)
                }
            }
        }
        try drag(CGPoint(x: 110, y: 100), CGPoint(x: 310, y: 260))
        try drag(CGPoint(x: 180, y: 150), CGPoint(x: 200, y: 190))
        try drag(CGPoint(x: 330, y: 300), CGPoint(x: 365, y: 325))
        precondition(confirmed == nil && surface.region == CGRect(x: 130, y: 140, width: 235, height: 185))
        surface.keyDown(with: try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
        precondition(confirmed == surface.region)
        window.close()
        print("PASS recording area draw, move, resize and confirm")
    }

    static func recordingDelayAndArguments() async throws {
        let recorder = CaptureRecorder()
        let countdown = Task { try await recorder.countDown(seconds: 3) }
        await Task.yield()
        precondition(recorder.remaining == 3)
        countdown.cancel()
        do { try await countdown.value; preconditionFailure("Cancelled countdown completed") } catch is CancellationError {}
        precondition(recorder.remaining == 0 && recorder.active == nil)
        let clock = ContinuousClock.now
        try await recorder.countDown(seconds: 1)
        precondition(clock.duration(to: .now) >= .seconds(1))
        let legacy = Data(#"{"screenDelay":3,"audioDelay":0,"selectRegion":true,"screenAudio":"system","showClicks":true,"durationLimit":0,"format":"mov","quality":"original"}"#.utf8)
        var options = try JSONDecoder().decode(CaptureRecorder.Options.self, from: legacy)
        precondition(options.fps == 30 && options.cursorVisible && options.sound(for: .screen) == .system)
        precondition(options.sound(for: .microphone) == .microphone)
        options.audioSource = .both
        precondition(options.sound(for: .microphone).mic && options.sound(for: .microphone).system)
        precondition(options.sound(for: .screen) == .system)
        func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: UInt16(kVK_ANSI_C)))
        }
        let copy = try key(.command), plain = try key([]), capital = try key(.shift)
        precondition(PresentationAssistant.shortcutLabel(copy) == "⌘C")
        precondition(PresentationAssistant.shortcutLabel(plain) == nil && PresentationAssistant.shortcutLabel(capital) == nil)
        print("PASS recording countdown, cancellation, legacy audio options and presentation shortcut filtering")
    }

    // Optional live backend check. The specified capture area is inside an opaque test window.
    static func recordTestWindow() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            print("SKIP live movie fixture: screen capture permission unavailable")
            return
        }
        let screen = try require(NSScreen.screens.first)
        let frame = CGRect(x: screen.frame.midX - 80, y: screen.frame.midY - 70, width: 160, height: 140)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = .systemBlue
        window.orderFrontRegardless()
        defer { window.close() }
        let rect = CGRect(x: frame.minX + 16, y: screen.frame.maxY - frame.maxY + 16, width: 128, height: 108)
        let recorder = CaptureRecorder()
        let status = RecordingStatusItem()
        status.observe(recorder)
        func pressStatus(_ label: String) throws {
            let button = try require(status.item?.button)
            let action = try require(button.accessibilityCustomActions()?.first { $0.name == label })
            precondition(action.handler?() == true)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("fixture.mov")
        try Data("old destination".utf8).write(to: url)
        try await recorder.countDown(seconds: 1)
        try await recorder.beginRecording(.screen, to: url, region: rect)
        for color in [NSColor.systemGreen, .systemRed, .systemOrange] {
            try await Task.sleep(for: .milliseconds(700))
            window.backgroundColor = color
        }
        try pressStatus(CaptureRecorder.Kind.screen.stopTitle)
        for _ in 0..<100 where recorder.active != nil { try await Task.sleep(for: .milliseconds(100)) }
        precondition(recorder.savedURL == url, recorder.message ?? "No recording saved")
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        let track = try require(tracks.first(where: { $0.mediaType == .video }))
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration)
        precondition(duration.seconds > 0 && size.width >= rect.width && size.width <= rect.width * screen.backingScaleFactor)
        print("PASS saved a playable MOV of the generated window (\(size), \(duration.seconds) seconds)")
        recorder.options.folder = root
        recorder.start(.screen, region: rect)
        try await Task.sleep(for: .milliseconds(150))
        let selection = try require(NSApp.windows.filter(\.isVisible).compactMap { $0.contentView as? RegionSurface }
            .first { $0.region.size == rect.size })
        precondition(recorder.selectingRegion && !recorder.preparing && recorder.active == nil)
        recorder.options.format = .mp4
        recorder.options.durationLimit = 5
        let picker = try require(selection.window)
        selection.keyDown(with: try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: picker.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
        for _ in 0..<100 where recorder.active == nil && recorder.busy { try await Task.sleep(for: .milliseconds(50)) }
        precondition(recorder.active == .screen && !picker.isVisible)
        try await Task.sleep(for: .seconds(2))
        try pressStatus(L10n.text("暂停录制"))
        for _ in 0..<40 where recorder.changingSegment { try await Task.sleep(for: .milliseconds(100)) }
        precondition(recorder.paused && !recorder.changingSegment && recorder.active == .screen)
        let elapsed = recorder.elapsed
        try await Task.sleep(for: .seconds(3))
        precondition(recorder.paused && recorder.elapsed == elapsed)
        try pressStatus(L10n.text("继续录制"))
        for _ in 0..<50 where recorder.changingSegment { try await Task.sleep(for: .milliseconds(100)) }
        precondition(!recorder.paused)
        window.backgroundColor = .systemTeal
        for _ in 0..<120 where recorder.active != nil { try await Task.sleep(for: .milliseconds(100)) }
        let movie = try require(recorder.savedURL)
        precondition(movie.pathExtension == "mp4" && movie.deletingLastPathComponent().path == root.path, recorder.message ?? "MP4 was not saved")
        let joined = AVURLAsset(url: movie)
        let joinedDuration = try await joined.load(.duration).seconds
        let joinedTracks = try await joined.load(.tracks)
        precondition(joinedDuration > 2 && joinedDuration < 6 && joinedTracks.contains(where: { $0.mediaType == .video }))
        print("PASS menu bar pause, resume, stop and automatic stop with paused intervals omitted from MP4 (\(joinedDuration) seconds)")
        try await mixBothSources(video: url)
    }
}

/// Exercise the native responder action using an isolated pasteboard.
private final class FixturePasteView: NSTextView {
    var board: NSPasteboard?
    override func paste(_ sender: Any?) {
        if let string = board?.string(forType: .string) { insertText(string, replacementRange: selectedRange()) }
    }
}
