import AppKit
import Combine
@testable import Nooklet
import NookletCore

@main @MainActor
enum InteractionTests {
    static func main() async throws {
        if CommandLine.arguments.contains("--record-fixture") {
            runWithAppKit { try await recordTestWindow() }
            return
        }
        if CommandLine.arguments.contains("--recording-menu") {
            runWithAppKit {
                try await recordingOptionsMenu()
                try await capturePaletteOpensSetup()
            }
            return
        }
        if CommandLine.arguments.contains("--clipboard-input") {
            runWithAppKit { try await clipboardHistoryAndPicker() }
            return
        }
        try switchingGlassRestoresWindowOpacity()
        try adjustingMarkedSelectionPreservesSourcePixelsAndUndo()
        try await messagesWaitForMenusAndKeepTheirOrderAcrossDisplays()
        accessoryReportsKeepComponentBatteriesAndIgnoreMissingValues()
        print("Screenshot dragging and double-click export, centered island alert replacement, menu priority and accessory details passed.")
        try await clickingAWindowOrDraggingARegion()
        try legacyScreenshotShortcuts()
        try clipboardShortcutAndRecordingPreferences()
        try adjustRecordingArea()
        try await recordingDelayAndArguments()
        try await mixBothSources()
    }

    // Native window focus and menu tracking both need the AppKit event loop.
    private static func runWithAppKit(_ check: @escaping @MainActor () async throws -> Void) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await check()
                exit(EXIT_SUCCESS)
            } catch {
                print("AppKit interaction check failed: \(error)")
                exit(EXIT_FAILURE)
            }
        }
        app.run()
    }

    static func require<T>(_ value: T?, line: UInt = #line) throws -> T {
        guard let value else { throw NSError(domain: "Missing test fixture at line \(line)", code: 1) }
        return value
    }

    static func switchingGlassRestoresWindowOpacity() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try ToolboxModel(paths: AppPaths(rootDirectory: directory))
        let controller = ToolboxWindowController(model: model, statusSampler: StatusSampler())
        let window = try require(controller.window)
        defer { window.close() }
        model.onAppearanceChange = { [weak controller] in controller?.updateAppearance() }
        let panel = try require(controller.activePanel)

        model.updateGeneral { $0.interfaceStyle = .liquidGlass }
        let glass = GeneralPreferences.supportsLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        precondition(window.isOpaque == !glass && panel.usesLiquidGlass == glass)
        if glass { precondition(window.backgroundColor.alphaComponent == 0) }

        model.updateGeneral { $0.interfaceStyle = .classic }
        precondition(window.isOpaque && window.backgroundColor.alphaComponent == 1)
        precondition(controller.activePanel === panel && !panel.usesLiquidGlass)
        print("PASS switching Liquid Glass updates window transparency in place and restores the classic surface")
    }

    static func adjustingMarkedSelectionPreservesSourcePixelsAndUndo() throws {
        _ = NSApplication.shared
        let screen = try require(NSScreen.main)
        let size = screen.frame.size
        let context = try require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try require(context.makeImage())
        let start = CGRect(x: 40, y: 40, width: 160, height: 120)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var finished = 0
        let window = ScreenshotSelectionWindow(screen: screen, image: image, fixedSize: nil, initialRegion: start, pasteboard: pasteboard) {
            finished += 1
        }
        let view = try require(window.contentView)
        let canvas = try require(view.subviews.compactMap { $0 as? ScreenshotCanvas }.first)
        let palette = try require(view.subviews.compactMap { $0 as? ScreenshotPalette }.first)
        func drag(_ from: CGPoint, _ to: CGPoint) throws {
            let target = try require(view.hitTest(view.convert(from, to: view.superview)))
            for (type, point) in [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, to), (.leftMouseUp, to)] {
                let event = try require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 0))
                switch type {
                case .leftMouseDown: target.mouseDown(with: event)
                case .leftMouseDragged: target.mouseDragged(with: event)
                default: target.mouseUp(with: event)
                }
            }
        }
        try drag(CGPoint(x: 70, y: 70), CGPoint(x: 80, y: 90))
        precondition(canvas.region == start.offsetBy(dx: 10, dy: 20))
        palette.choose?(.rectangle)
        try drag(CGPoint(x: 85, y: 85), CGPoint(x: 130, y: 115))
        let original = try require(canvas.pngData())
        precondition(canvas.canUndo)
        try drag(CGPoint(x: 50, y: 100), CGPoint(x: 58, y: 100))
        precondition(canvas.region == CGRect(x: 58, y: 60, width: 152, height: 120))
        precondition(canvas.canUndo)
        try drag(CGPoint(x: 58, y: 100), CGPoint(x: 50, y: 100))
        precondition(canvas.pngData() == original)
        palette.undo?()
        precondition(canvas.canRedo && !canvas.canUndo)
        palette.redo?()
        palette.choose?(.pen)
        window.setFrameOrigin(CGPoint(x: screen.frame.minX - size.width - 200, y: screen.frame.minY - size.height - 200))
        window.makeKeyAndOrderFront(nil)
        func click(_ count: Int, at point: CGPoint) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: count, pressure: 0)))
            }
        }
        try click(1, at: CGPoint(x: 20, y: 20))
        try click(2, at: CGPoint(x: 20, y: 20))
        precondition(finished == 0 && pasteboard.data(forType: .png) == nil)
        try click(1, at: CGPoint(x: 92, y: 90))
        precondition(finished == 0 && canvas.markCount == 2, "Pen count \(canvas.markCount), drawing \(canvas.drawingEnabled), key \(window.isKeyWindow)")
        try click(2, at: CGPoint(x: 92, y: 90))
        precondition(finished == 1 && pasteboard.data(forType: .png) == original)
        palette.choose?(.pen)
        try click(1, at: CGPoint(x: 81, y: 72))
        try click(2, at: CGPoint(x: 81, y: 72))
        precondition(finished == 2 && pasteboard.data(forType: .png) == original)
        window.close()
    }

    static func messagesWaitForMenusAndKeepTheirOrderAcrossDisplays() async throws {
        _ = NSApplication.shared
        let controller = IslandController()
        controller.place()
        defer { controller.close() }
        let screen = try require(NSScreen.main)
        let display = try require(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).uint32Value
        let islands = NSApp.windows.filter { $0.contentView is IslandHostingView<IslandView> }
        let island = try require(islands.first { $0.screen == screen })
        let host = try require(island.contentView as? IslandHostingView<IslandView>)
        let state = host.rootView.presentation
        var changes: [String?] = []
        let observation = state.$notice.map { $0?.notice.id }.removeDuplicates().sink { changes.append($0) }
        defer { observation.cancel() }
        let first = IslandNotification(id: "1", title: "WeChat", body: "One")
        let second = IslandNotification(id: "2", title: "WeCom", body: "Two")
        let original = island.frame
        let islandWindows = Set(islands.map(\.windowNumber))
        controller.updateMenuBarPlacement(revealsIcons: false, items: [:], interacting: true)
        controller.acceptBanners([first, second])
        precondition(state.notice == nil)
        controller.updateMenuBarPlacement(revealsIcons: false, items: [:])
        let showing = try require(state.notice)
        precondition(showing.notice.id == first.id)
        controller.acceptBanners([first, second]) // The next poll returns the same live banners.
        controller.updateMenuBarPlacement(revealsIcons: true, items: [:])
        precondition(state.notice == nil)
        controller.updateMenuBarPlacement(revealsIcons: false, items: [:])
        precondition(state.notice?.notice.id == first.id)
        try await Task.sleep(for: .milliseconds(1100))
        precondition(changes == [nil, first.id, nil, first.id, second.id])
        precondition(state.notice?.display == showing.display)

        controller.preview(.power, on: screen)
        controller.preview(.device, on: screen)
        controller.preview(.notification, on: screen)
        try await Task.sleep(for: .milliseconds(1050))
        precondition(state.notice?.notice.id == "power-demo" && state.notice?.display == display)
        precondition(island.frame.width > original.width && island.frame.height > original.height)
        precondition(abs(island.frame.midX - original.midX) <= 1 && island.frame.maxY == original.maxY)
        try await Task.sleep(for: .milliseconds(2000))
        precondition(changes.suffix(4) == [second.id, "power-demo", "island-device-demo", "island-demo"])
        precondition(NSApp.windows.filter(\.isVisible).allSatisfy { islandWindows.contains($0.windowNumber) })
        precondition(island.frame.height > original.height && island.frame.maxY == original.maxY)

        // Giving the menu the whole center defers even the active notice.
        controller.updateMenuBarPlacement(revealsIcons: false, items: [display: [original]])
        precondition(state.notice == nil && !island.isVisible)
        controller.updateMenuBarPlacement(revealsIcons: false, items: [:])
        precondition(state.notice?.notice.id == "island-demo" && island.isVisible)
        try await Task.sleep(for: .milliseconds(420))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            island.sendEvent(try require(NSEvent.mouseEvent(with: type, location: CGPoint(x: host.bounds.midX, y: 14),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: island.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0)))
        }
        try await Task.sleep(for: .milliseconds(600))
        precondition(state.notice == nil && island.frame == original && island.isVisible)

        controller.preview(.device, on: screen)
        try await Task.sleep(for: .milliseconds(1400))
        controller.preview(.notification, on: screen)
        let replacement = try require(state.notice)
        precondition(replacement.notice.id == "island-demo")
        try await Task.sleep(for: .milliseconds(7100))
        precondition(state.notice?.sequence == replacement.sequence, "The previous alert's timer dismissed its replacement")
        try await Task.sleep(for: .milliseconds(1550))
        precondition(state.notice == nil && island.frame == original)
    }

    static func accessoryReportsKeepComponentBatteriesAndIgnoreMissingValues() {
        let data = Data(#"{"SPBluetoothDataType":[{"device_connected":[{"Pods":{"device_address":"AA:BB:CC:DD:EE:FF","device_vendorID":"0x004C (Apple)","device_productID":"0x2014","device_batteryLevelLeft":"80%","device_batteryLevelRight":"76%","device_batteryLevelCase":"unknown"}}]}]}"#.utf8)
        let device = IslandDeviceConnection(source: .bluetooth, key: "AA-BB-CC-DD-EE-FF", name: "My headphones",
                                            transport: .bluetooth, kind: .headphones)
        let notice = IslandAccessoryDetails.enrich(device, with: IslandAccessoryDetails.reports(data)).notice
        precondition(notice.appearance == .airPods(.pro2))
        precondition(notice.body.contains("80%") && notice.body.contains("76%"))
        precondition(!notice.body.contains("unknown"))
    }
}
