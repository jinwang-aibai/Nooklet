import AppKit
import NookletCore
import SwiftUI

@main
enum NookletMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var model: ToolboxModel?
    private var statusItem: NSStatusItem?
    private var popoverSource: ClipboardPasteTarget?
    private var clipboardPicker: ClipboardPicker?
    private var quickActionsItem: NSStatusItem?
    private let recordingSetup = RecordingSetupWindow()
    private let recordingStatus = RecordingStatusItem()
    private let catIcon = RunningCatStatusIcon()
    private let liveStatusItem = LiveStatusItem()
    private var windowController: ToolboxWindowController?
    private var popover: NSPopover?
    private weak var popoverAnchor: NSView?
    private var trackedMenus = Set<ObjectIdentifier>()
    private var livePreviewVisible = false
    private var island: IslandController?
    private var demoIsland: IslandController?
    private var activeIsland: IslandController? { island ?? demoIsland }
    private let sampler = StatusSampler()
    private var startupError: Error?
    private var startupURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(placeIsland), name: name, object: nil)
        }
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(menuTracking(_:)), name: name, object: nil)
        }
        NSApp.servicesProvider = self
        sampler.onUpdate = { [weak self] in self?.renderReadings() }
        do {
            let environment = ProcessInfo.processInfo.environment
            let override = environment["NOOKLET_DATA_DIR"] ?? environment["LITEBOX_DATA_DIR"]
            let paths = try AppPaths(rootDirectory: override.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let instance = try ToolboxModel(paths: paths)
            instance.onChange = { [weak self] in self?.refresh() }
            instance.onAppearanceChange = { [weak self] in self?.applyAppearance() }
            instance.onError = { [weak self] error in self?.showError(error) }
            model = instance
            applyAppearance()
            try instance.restore()
            instance.screenshots.onError = { [weak self] error in self?.showError(error) }
            instance.screenshots.onCapture = { [weak self] in self?.closePopover() }
            instance.recorder.onFailure = { [weak self] message in self?.showError(RecordingError.message(message)) }
            instance.screenshots.onRecord = { [weak recorder = instance.recorder] rect, previousApp in
                guard let recorder, !recorder.busy else { return false }
                recorder.start(.screen, region: rect, returningTo: previousApp)
                return true
            }
            instance.screenshots.start()
            recordingStatus.observe(instance.recorder)
            clipboardPicker = ClipboardPicker(history: instance.clipboard)
            instance.clipboard.onShow = { [weak self] in
                guard let self else { return }
                let source = popover?.isShown == true ? popoverSource : ClipboardPasteTarget.frontmost()
                closePopover()
                clipboardPicker?.show(returningTo: source)
            }
            instance.clipboard.registerShortcut()
            Task { await instance.clipboard.load() }
            instance.menuBar.onSettings = { [weak self] in self?.show(.menuBar) }
            instance.menuBar.onIslandPlacementChange = { [weak self] in self?.updateIslandMenuBarPlacement() }
        } catch {
            startupError = error
        }
        makeMainMenu()
        makeStatusItem()
        if startupError == nil {
            makeQuickActionsItem()
            refresh()
            model?.menuBar.start()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if startupURLs.isEmpty || CommandLine.arguments.contains("--show-window") || model?.preferences.menuIconVisible == false {
            showToolbox()
        }
        let urls = startupURLs
        startupURLs.removeAll()
        handleFinderURLs(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) { model?.recorder.assistant.checkPermission() }

    func applicationDidResignActive(_ notification: Notification) { ShortcutInput.shared.finish(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.zsh.saving { return .terminateCancel }
        if model.zsh.hasDrafts || model.homebrew.changingSystem {
            let alert = NSAlert()
            alert.messageText = L10n.text("退出 Nooklet？")
            var details: [String] = []
            if model.zsh.hasDrafts { details.append(L10n.text("未保存的 Zsh 配置修改将被舍弃。")) }
            if model.homebrew.changingSystem { details.append(L10n.text("正在执行的 Homebrew 操作将被取消。")) }
            alert.informativeText = details.joined(separator: "\n")
            alert.addButton(withTitle: L10n.text("继续使用"))
            alert.addButton(withTitle: L10n.text("退出 Nooklet")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let media = model.recorder
        guard model.homebrew.busy || media.busy else { return .terminateNow }
        Task {
            media.stop()
            await model.homebrew.cancelAndWait()
            while media.busy { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if model == nil, startupError == nil {
            startupURLs.append(contentsOf: urls)
            return
        }
        handleFinderURLs(urls)
    }

    private func handleFinderURLs(_ urls: [URL]) {
        for url in urls {
            do {
                if let request = try FinderRequest.take(at: url) { try performFinderRequest(request) }
            } catch {
                showError(error)
            }
        }
    }

    private func performFinderRequest(_ request: FinderRequest) throws {
        switch request {
        case .newFolder(let directory):
            NSWorkspace.shared.activateFileViewerSelecting([try FinderNewFile.createFolder(in: directory)])
        case .newFile(let format, let directory):
            NSWorkspace.shared.activateFileViewerSelecting([try format.create(in: directory)])
        case .openTerminal(let directory):
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "Terminal.app"])
            }
            openFinderItems([directory], with: terminal)
        case .openWith(let app, let urls):
            guard !urls.isEmpty, let settings = try FinderToolsSettings.store.load(),
                  settings.enabled.contains(.openWith), settings.applications.contains(app) else { return }
            openFinderItems(urls, with: app.url)
        }
    }

    private func openFinderItems(_ urls: [URL], with app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in self?.showError(error) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(model?.preferences.menuIconVisible == false ? .menuBar : nil)
        return false
    }

    private func makeMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Nooklet")
        let settings = appMenu.addItem(withTitle: L10n.text("设置…"), action: #selector(showToolbox), keyEquivalent: ",")
        settings.target = self
        let updates = appMenu.addItem(withTitle: L10n.text("检查更新…"), action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        updates.isEnabled = model != nil
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: L10n.text("退出 Nooklet"), action: #selector(quitApplication), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: L10n.text("编辑"))
        for (title, selector, key) in [
            (L10n.text("撤销"), "undo:", "z"), (L10n.text("重做"), "redo:", "Z"),
            (L10n.text("剪切"), "cut:", "x"), (L10n.text("复制"), "copy:", "c"), (L10n.text("粘贴"), "paste:", "v"), (L10n.text("全选"), "selectAll:", "a"),
        ] {
            edit.addItem(NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: key))
        }
        editItem.submenu = edit
        menu.addItem(editItem)
        let windowItem = NSMenuItem()
        let windows = NSMenu(title: L10n.text("窗口"))
        let close = NSMenuItem(title: L10n.text("关闭窗口"), action: #selector(closeToolbox), keyEquivalent: "w")
        close.target = self
        windows.addItem(close)
        windowItem.submenu = windows
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
    }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: max(32, NSStatusBar.system.thickness))
        catIcon.attach(to: item.button)
        item.button?.setAccessibilityLabel(L10n.text("Nooklet 系统状态"))
        item.button?.toolTip = L10n.text("Nooklet 系统状态 · 右键打开菜单")
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    private func makeQuickActionsItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "Nooklet.QuickActions"
        let title = L10n.text("快捷操作")
        let image = NSImage(systemSymbolName: "wrench.fill", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        image?.isTemplate = true
        item.button?.image = image
        item.button?.setAccessibilityLabel(title)
        item.button?.toolTip = title
        item.button?.target = self
        item.button?.action = #selector(quickActionsClicked(_:))
        item.button?.sendAction(on: .leftMouseUp)
        quickActionsItem = item
    }

    @objc private func statusItemClicked(_ button: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let source = popover?.isShown == true ? popoverSource : ClipboardPasteTarget.frontmost()
            closePopover()
            let menu = NSMenu()
            let tools = menu.addItem(withTitle: L10n.text("打开 Nooklet 设置…"), action: #selector(showToolbox), keyEquivalent: ",")
            tools.target = self
            if let model {
                let updates = menu.addItem(withTitle: L10n.text("检查更新…"), action: #selector(checkForUpdates), keyEquivalent: "")
                updates.target = self
                let eject = menu.addItem(withTitle: L10n.text("一键推出磁盘"), action: #selector(ejectAllDisks), keyEquivalent: "")
                eject.target = self
                let islandItem = menu.addItem(withTitle: L10n.text("显示灵动岛"), action: #selector(toggleIsland), keyEquivalent: "")
                islandItem.target = self
                islandItem.state = model.preferences.islandEnabled ? .on : .off
                let demo = menu.addItem(withTitle: L10n.text("演示助手"), action: #selector(togglePresentation), keyEquivalent: "")
                demo.target = self
                demo.state = model.recorder.assistant.enabled ? .on : .off
                let screenshots = NSMenuItem(title: L10n.text("截图"), action: nil, keyEquivalent: "")
                let captureMenu = NSMenu()
                for mode in ScreenshotMode.allCases {
                    let item = captureMenu.addItem(withTitle: mode.title, action: #selector(captureScreen(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = mode.rawValue
                }
                screenshots.submenu = captureMenu
                menu.addItem(screenshots)
                let clipboard = menu.addItem(withTitle: L10n.text("剪贴板历史"), action: #selector(showClipboard(_:)), keyEquivalent: "")
                clipboard.target = self
                clipboard.representedObject = source
                for (index, kind) in [CaptureRecorder.Kind.screen, .microphone].enumerated() {
                    let recording = model.recorder.active == kind
                    let pending = (model.recorder.selectingRegion || model.recorder.preparing) && model.recorder.lastKind == kind
                    let title = pending ? L10n.text("取消录制") : (recording ? kind.stopTitle : kind.title)
                    let item = menu.addItem(withTitle: title, action: recording || pending ? #selector(stopMedia) : #selector(recordMedia(_:)), keyEquivalent: "")
                    item.tag = index
                    item.target = self
                    if model.recorder.stopping || (!recording && !pending && model.recorder.busy) { item.action = nil }
                }
                menu.addItem(.separator())
                for (title, kind) in [
                    (L10n.text("磁盘推出…"), PluginTemplate.diskEject), (L10n.text("Homebrew 管理…"), .homebrew),
                    (L10n.text("退出应用…"), .runningApps), (L10n.text("Zsh 配置…"), .zshConfiguration),
                ] {
                    let tool = menu.addItem(withTitle: title, action: #selector(showQuickTool(_:)), keyEquivalent: "")
                    tool.target = self
                    tool.representedObject = kind.rawValue
                }
            }
            menu.addItem(.separator())
            let quit = menu.addItem(withTitle: L10n.text("退出 Nooklet"), action: #selector(quitApplication), keyEquivalent: "")
            quit.target = self
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
            return
        }
        showStatus(from: button, edge: .minY)
    }

    private func showStatus(from anchor: NSView, edge: NSRectEdge, showsSettingsLink: Bool = true) {
        if let startupError { showError(startupError); return }
        guard let model else { return }
        let openSettings: (() -> Void)? = showsSettingsLink ? { [weak self] in self?.show(.systemStatus) } : nil
        let view = StatusDashboard(model: model, sampler: sampler, onSettings: openSettings)
        let size = dashboardSize(model.preferences, on: anchor.window?.screen, showsSettingsLink: showsSettingsLink)
        presentPopover(view, from: anchor, edge: edge, size: size)
        renderReadings()
    }

    @objc private func quickActionsClicked(_ button: NSStatusBarButton) {
        guard let model, model.preferences.quickActionsMenuVisible else { return }
        let view = QuickActionsPopover(model: model, onRecord: { [weak self] in
            self?.closePopover()
            model.recorder.start(.screen)
        }, onSettings: { [weak self] in self?.show(.quickActions) })
        presentPopover(view, from: button, edge: .minY)
    }

    private func presentPopover<Content: View>(_ view: Content, from anchor: NSView, edge: NSRectEdge, size: NSSize? = nil) {
        guard anchor.window != nil else { return }
        let source = popover?.isShown == true ? popoverSource : ClipboardPasteTarget.frontmost()
        if popover?.isShown == true {
            let sameAnchor = popoverAnchor === anchor
            closePopover()
            if sameAnchor { return }
        }
        let popover = NSPopover()
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = size == nil ? .preferredContentSize : []
        popover.contentViewController = hosting
        popover.appearance = NSApp.appearance
        let availableSize = anchor.window?.screen?.visibleFrame.size ?? NSSize(width: 400, height: 400)
        popover.contentSize = size ?? hosting.sizeThatFits(in: availableSize)
        popoverSource = source
        popoverAnchor = anchor
        self.popover = popover
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
        updateIslandMenuBarPlacement()
        configureSampling()
    }

    private func closePopover() {
        let closing = popover
        popoverSource = nil
        popover = nil
        popoverAnchor = nil
        closing?.close()
        updateIslandMenuBarPlacement()
    }

    private func applyAppearance() {
        NSApp.appearance = model?.general.appearance
        popover?.appearance = NSApp.appearance
        windowController?.updateAppearance()
    }

    private func dashboardSize(_ preferences: DisplayPreferences, on screen: NSScreen?, showsSettingsLink: Bool) -> NSSize {
        let visibleHeight = screen?.visibleFrame.height ?? 790
        let height = StatusDashboard.preferredHeight(preferences, showsSettingsLink: showsSettingsLink)
        return NSSize(width: StatusDashboard.width,
                      height: min(max(160, visibleHeight - 35), height))
    }

    func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed === popover {
            popover = nil
            popoverAnchor = nil
            popoverSource = nil
        }
        updateIslandMenuBarPlacement()
        configureSampling()
    }

    private func refresh() {
        guard let model else { return }
        let preferences = model.preferences
        if let popover, popover.isShown,
           let view = (popover.contentViewController as? NSHostingController<StatusDashboard>)?.rootView {
            popover.contentSize = dashboardSize(preferences, on: popoverAnchor?.window?.screen,
                                                showsSettingsLink: view.onSettings != nil)
        }
        statusItem?.isVisible = preferences.menuIconVisible
        if !preferences.quickActionsMenuVisible, let button = quickActionsItem?.button, popoverAnchor === button {
            closePopover()
        }
        quickActionsItem?.isVisible = preferences.quickActionsMenuVisible
        updateCatAnimation()
        liveStatusItem.configure(enabled: preferences.liveMenuEnabled && !preferences.menuBarMetrics.isEmpty) { [weak self] anchor in
            self?.statusItemClicked(anchor)
        }
        model.menuBar.watchIslandPlacement(preferences.islandEnabled)
        if preferences.islandEnabled {
            removeDemoIsland()
            if island == nil {
                let instance = IslandController()
                instance.onOpen = { [weak self] in self?.show(.island) }
                island = instance
            }
            island?.configure(preferences)
        } else {
            island?.close()
            island = nil
            if let demoIsland { demoIsland.configure(demoPreferences(preferences)) }
        }
        updateIslandMenuBarPlacement()
        configureSampling()
        renderReadings()
        windowController?.render()
    }

    private func configureSampling() {
        guard let preferences = model?.preferences else { return }
        let dashboardVisible = popover?.isShown == true && popover?.contentViewController is NSHostingController<StatusDashboard>
        let dashboard = dashboardVisible ? preferences.menu : []
        let live = preferences.liveMenuEnabled || livePreviewVisible ? Set(preferences.menuBarMetrics) : []
        let cat: Set<StatusMetric> = animatesCat ? [.cpu] : []
        let cadence: TimeInterval = !live.isEmpty ? 1 : (!dashboard.isEmpty || !cat.isEmpty ? 2 : 5)
        let canOpenDashboard = preferences.menuIconVisible || (preferences.liveMenuEnabled && !preferences.menuBarMetrics.isEmpty)
        sampler.configure(metrics: dashboard.union(activeIsland?.samplingMetrics ?? []).union(live).union(cat),
                          backgroundMetrics: canOpenDashboard ? preferences.menu : [],
                          interval: cadence, dashboardVisible: dashboardVisible)
    }

    private var animatesCat: Bool {
        statusItem?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func updateCatAnimation() { catIcon.setAnimating(animatesCat) }

    @objc private func accessibilityDisplayChanged() {
        windowController?.updateAppearance()
        updateCatAnimation()
        configureSampling()
    }

    private func renderReadings() {
        let readings = sampler.snapshot.readings
        catIcon.update(cpuUsage: readings[.cpu]?.point)
        activeIsland?.render(readings)
        if let preferences = model?.preferences, preferences.liveMenuEnabled {
            liveStatusItem.render(LiveStatusMetric.items(preferences: preferences, readings: readings))
        }
    }

    @objc private func menuTracking(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        if notification.name == NSMenu.didBeginTrackingNotification { trackedMenus.insert(ObjectIdentifier(menu)) }
        else { trackedMenus.remove(ObjectIdentifier(menu)) }
        updateIslandMenuBarPlacement()
    }

    private func updateIslandMenuBarPlacement() {
        guard let activeIsland, let menuBar = model?.menuBar else { return }
        activeIsland.updateMenuBarPlacement(revealsIcons: menuBar.islandClearsMenuBar, items: menuBar.islandMenuBarItems,
                                          interacting: !trackedMenus.isEmpty || popover?.isShown == true)
    }

    @objc private func placeIsland() { activeIsland?.place() }

    @objc private func screensChanged() {
        placeIsland()
        model?.menuBar.screenConfigurationChanged()
    }

    func applicationWillTerminate(_ notification: Notification) {
        clipboardPicker?.dismiss()
        model?.clipboard.stop()
        model?.recorder.assistant.setEnabled(false)
        model?.screenshots.stop()
        island?.close()
        removeDemoIsland()
        model?.menuBar.stop()
    }

    private func showIslandDemo(_ demo: IslandDemo, on screen: NSScreen?) {
        if let island { island.preview(demo, on: screen); return }
        guard let model else { return }
        let controller = demoIsland ?? IslandController()
        if demoIsland == nil {
            demoIsland = controller
            updateIslandMenuBarPlacement()
            controller.onOpen = { [weak self] in self?.show(.island) }
            controller.onDemoFinished = { [weak self, weak controller] in
                guard let self, let controller, self.demoIsland === controller else { return }
                self.removeDemoIsland()
                self.configureSampling()
            }
        }
        controller.configure(demoPreferences(model.preferences))
        controller.render(sampler.snapshot.readings)
        configureSampling()
        controller.preview(demo, on: screen)
    }

    private func demoPreferences(_ preferences: DisplayPreferences) -> DisplayPreferences {
        var preview = preferences
        preview.islandShowsAudio = false
        preview.islandShowsNotifications = false
        preview.islandShowsDeviceConnections = false
        preview.islandShowsPower = false
        return preview
    }

    private func removeDemoIsland() {
        demoIsland?.close()
        demoIsland = nil
    }

    @objc private func toggleIsland() { model?.updateDisplay { $0.islandEnabled.toggle() } }
    @objc private func showToolbox() { show(nil) }

    private func show(_ kind: PluginTemplate?) {
        closePopover()
        if let startupError { showError(startupError); return }
        guard let model else { return }
        if windowController == nil {
            let controller = ToolboxWindowController(model: model, statusSampler: sampler)
            controller.onStatusPreview = { [weak self] anchor in
                self?.showStatus(from: anchor, edge: .maxX, showsSettingsLink: false)
            }
            controller.onIslandDemo = { [weak self] demo, screen in self?.showIslandDemo(demo, on: screen) }
            controller.onLivePreviewVisibility = { [weak self] visible in
                self?.livePreviewVisible = visible
                self?.configureSampling()
            }
            controller.onClose = { [weak self] in self?.windowController = nil }
            controller.onQuit = { [weak self] in self?.quitApplication() }
            windowController = controller
        }
        if let kind { windowController?.showTool(kind) }
        windowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        windowController?.window?.makeKeyAndOrderFront(nil)
        windowController?.updateVisibility()
    }

    @objc private func showClipboard(_ item: NSMenuItem) { clipboardPicker?.show(returningTo: item.representedObject as? ClipboardPasteTarget) }
    @objc private func recordMedia(_ item: NSMenuItem) {
        guard let recorder = model?.recorder else { return }
        if item.tag == 0 { recorder.start(.screen) } else { recordingSetup.showAudio(recorder: recorder) }
    }
    @objc private func togglePresentation() {
        guard let assistant = model?.recorder.assistant else { return }
        assistant.setEnabled(!assistant.enabled)
    }
    @objc private func stopMedia() { model?.recorder.stop() }

    @objc private func captureScreen(_ item: NSMenuItem) {
        guard let mode = ScreenshotMode(rawValue: item.tag) else { return }
        model?.screenshots.capture(mode)
    }

    @objc private func showQuickTool(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let kind = PluginTemplate(rawValue: value) else { return }
        show(kind)
    }

    @objc private func ejectAllDisks() {
        guard let disks = model?.disks, !disks.working else { return }
        Task {
            await disks.ejectAll()
            if !disks.errors.isEmpty || !disks.didEject { show(.diskEject) }
        }
    }

    @objc private func closeToolbox() { windowController?.window?.close() }
    @objc private func checkForUpdates() {
        guard let model else { return }
        show(nil)
        windowController?.showGeneralSettings()
        model.softwareUpdate.check()
    }

    @objc private func quitApplication() { NSApp.terminate(nil) }

    @objc func copySelectedPaths(_ pasteboard: NSPasteboard, userData: String?,
                                 error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = serviceURLs(pasteboard)
        guard !urls.isEmpty else { error.pointee = L10n.text("请在 Finder 中选中文件。") as NSString; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    @objc func shareSelectedFile(_ pasteboard: NSPasteboard, userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = serviceURLs(pasteboard)
        guard !urls.isEmpty, let model else {
            error.pointee = L10n.text("请选择要共享的文件或文件夹。") as NSString
            return
        }
        show(.lanShare)
        model.lanShare.add(urls)
    }

    private func serviceURLs(_ pasteboard: NSPasteboard) -> [URL] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty { return urls }
        let paths = pasteboard.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] ?? []
        return paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
    }

    private func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert(error: error)
        alert.runModal()
    }
}
