import AppKit
import NookletCore

@MainActor
final class ToolboxWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private final class SidebarScroller: NSScroller {
        override class var isCompatibleWithOverlayScrollers: Bool { true }

        override func drawKnob() {
            let knob = rect(for: .knob)
            guard !knob.isEmpty else { return }
            let stroke = NSRect(x: floor(knob.midX - 2), y: knob.minY, width: 4, height: knob.height)
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            NSColor.labelColor.withAlphaComponent(highContrast ? 0.65 : 0.36).setFill()
            NSBezierPath(roundedRect: stroke, xRadius: 2, yRadius: 2).fill()
        }

        // Keep the native drag target and scrolling behavior with a transparent track.
        override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    }

    private final class NavigationRow: NSTableRowView {
        var accent: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override func drawSelection(in dirtyRect: NSRect) {
            accent.withAlphaComponent(isEmphasized ? 0.20 : 0.13).setFill()
            let rect = bounds.insetBy(dx: 6, dy: 1)
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
    }

    private enum SidebarRow: Equatable {
        case tool(Entry)
        case heading(String)

        var tool: Entry? {
            guard case let .tool(entry) = self else { return nil }
            return entry
        }

        var isSelectable: Bool { tool?.isEnabled == true }
    }

    private struct Entry: Equatable {
        let id: String?
        let name: String
        let details: String
        let kind: PluginTemplate?

        var isEnabled: Bool { kind?.isEnabledInToolbox ?? true }

        var icon: String {
            switch kind {
            case .systemStatus: "chart.bar.xaxis"
            case .quickActions: "wrench.fill"
            case .ipLookup: "network"
            case .storageAnalysis: "internaldrive"
            case .lanShare: "arrow.up.right.square"
            case .menuBar: "menubar.rectangle"
            case .presentationAssistant: "cursorarrow.rays"
            case .screenshot: "viewfinder.rectangular"
            case .screenRecording: "video"
            case .audioRecording: "mic"
            case .clipboardHistory: "list.clipboard"
            case .finderTools: "cursorarrow.click.2"
            case .appDiagnostics: "checkmark.shield"
            case .island: "capsule.portrait"
            case .diskEject: "eject.circle"
            case .homebrew: "shippingbox"
            case .runningApps: "power"
            case .zshConfiguration: "terminal"
            case .countdown: "timer"
            case nil: "gearshape"
            }
        }
    }

    private let model: ToolboxModel
    private let statusSampler: StatusSampler
    private let tools = NSTableView()
    private let sidebar = NSView()
    private let classicSidebar = NSVisualEffectView()
    private let glassSidebar = ToolboxGlassBackground()
    private let backdrop = ToolboxBackdrop()
    private let detailView = NSView()
    private var rows: [SidebarRow] = []
    private var entry: Entry?
    private(set) var activePanel: ToolPanel?
    private var observers: [NSObjectProtocol] = []
    var onStatusPreview: ((NSView) -> Void)?
    var onIslandDemo: ((IslandDemo, NSScreen?) -> Void)?
    var onLivePreviewVisibility: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    var onQuit: (() -> Void)?

    init(model: ToolboxModel, statusSampler: StatusSampler) {
        self.model = model
        self.statusSampler = statusSampler
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L10n.text("Nooklet 设置")
        window.backgroundColor = ToolboxAppearance.window
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 740, height: 525)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        updateAppearance()
        observeVisibility()
        render()
    }

    required init?(coder: NSCoder) { nil }

    private func buildContent() {
        guard let window else { return }
        tools.style = .plain
        tools.floatsGroupRows = false
        tools.backgroundColor = .clear
        tools.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tools.intercellSpacing = NSSize(width: 0, height: 1)
        tools.headerView = nil
        tools.rowHeight = 30
        tools.usesAlternatingRowBackgroundColors = false
        tools.allowsEmptySelection = false
        tools.dataSource = self
        tools.delegate = self
        tools.setAccessibilityLabel(L10n.text("设置分类"))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tool"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        tools.addTableColumn(column)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        let scroller = SidebarScroller(frame: NSRect(x: 0, y: 0, width: 13, height: 100))
        scroller.controlSize = .mini
        scroll.verticalScroller = scroller
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = tools
        let heading = shareLabel("Nooklet", size: 19, weight: .semibold)
        let mark = NSImageView(image: NSApp.applicationIconImage)
        mark.setAccessibilityElement(false)
        mark.widthAnchor.constraint(equalToConstant: 30).isActive = true
        mark.heightAnchor.constraint(equalTo: mark.widthAnchor).isActive = true
        let brand = makeStack([mark, heading], axis: .horizontal, spacing: 8)

        classicSidebar.material = .sidebar
        classicSidebar.blendingMode = .behindWindow
        pinShareView(classicSidebar, to: sidebar)
        pinShareView(glassSidebar, to: sidebar, horizontal: 5, vertical: 5)
        for child in [brand, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            brand.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            brand.topAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -8),
        ])

        let navigator = NSViewController()
        navigator.view = sidebar
        let navigationItem = NSSplitViewItem(viewController: navigator)
        navigationItem.minimumThickness = 184
        navigationItem.maximumThickness = 260
        navigationItem.preferredThicknessFraction = 0.21
        navigationItem.canCollapse = false
        let detail = NSViewController()
        detail.view = detailView
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 540
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.addSplitViewItem(navigationItem)
        split.addSplitViewItem(detailItem)
        let initialFrame = window.frame
        let root = NSViewController()
        root.view = NSView()
        root.addChild(split)
        pinShareView(backdrop, to: root.view)
        pinShareView(split.view, to: root.view)
        window.contentViewController = root
        window.setFrame(initialFrame, display: false)
        window.center()
        window.setFrameAutosaveName("NookletToolbox")
        window.layoutIfNeeded()
        split.splitView.setPosition(min(216, window.frame.width - detailItem.minimumThickness - 1), ofDividerAt: 0)
    }

    func updateAppearance() {
        let glass = model.general.usesLiquidGlass
        classicSidebar.isHidden = glass
        glassSidebar.configure(enabled: glass, radius: 18)
        activePanel?.usesLiquidGlass = glass
        for index in rows.indices {
            (tools.rowView(atRow: index, makeIfNecessary: false) as? NavigationRow)?.accent = model.general.accent ?? .controlAccentColor
        }
        backdrop.isHidden = !glass
        window?.isOpaque = !glass
        window?.backgroundColor = glass ? .clear : model.general.tint(ToolboxAppearance.window, amount: 0.045)
    }

    func render() {
        let general = Entry(id: nil, name: L10n.text("基础信息"), details: "", kind: nil)
        var updated: [SidebarRow] = [.tool(general)]
        let groups: [(String, [PluginTemplate])] = [
            ("桌面与菜单栏", [.systemStatus, .island, .menuBar, .quickActions]),
            ("截取与记录", [.screenshot, .screenRecording, .audioRecording, .presentationAssistant, .clipboardHistory]),
            ("文件与网络", [.finderTools, .lanShare, .storageAnalysis, .diskEject, .ipLookup]),
            ("应用与开发", [.runningApps, .homebrew, .zshConfiguration]),
            ("暂未开放", [.appDiagnostics]),
        ]
        for (title, kinds) in groups {
            let entries = kinds.flatMap { kind in
                model.plugins.filter { $0.kind == kind }.map { plugin in
                    let bundled = plugin.id.hasPrefix("local.nooklet.")
                    let name = plugin.id == "local.nooklet.menu-bar" ? "菜单栏管理" : plugin.name
                    return Entry(id: plugin.id, name: bundled ? L10n.text(name) : name,
                                 details: bundled ? L10n.text(plugin.description) : plugin.description, kind: kind)
                }
            }
            if !entries.isEmpty {
                updated.append(.heading(L10n.text(title)))
                updated.append(contentsOf: entries.map(SidebarRow.tool))
            }
        }
        if updated != rows {
            let previousID = entry?.id
            rows = updated
            tools.reloadData()
            if let row = rows.firstIndex(where: { $0.isSelectable && $0.tool?.id == previousID })
                ?? rows.firstIndex(where: \.isSelectable),
               let tool = rows[row].tool {
                tools.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                select(tool)
            }
        }
        (activePanel as? MenuBarPanel)?.render()
    }

    func showTool(_ kind: PluginTemplate) {
        guard kind.isEnabledInToolbox, let row = rows.firstIndex(where: { $0.tool?.kind == kind }),
              let tool = rows[row].tool else { return }
        tools.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        select(tool)
        tools.scrollRowToVisible(row)
        (activePanel as? SystemStatusPanel)?.showDashboardSettings()
    }

    func showGeneralSettings() {
        guard let tool = rows.first?.tool else { return }
        tools.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        select(tool)
        tools.scrollRowToVisible(0)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        rows[row].tool == nil
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows[row].tool == nil ? 26 : tableView.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].isSelectable
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case let .heading(name) = rows[row] {
            let title = shareLabel(name, size: 11, weight: .semibold, color: ToolboxAppearance.secondary)
            let section = makeStack([title], axis: .horizontal)
            section.edgeInsets = NSEdgeInsets(top: 8, left: 17, bottom: 0, right: 8)
            return section
        }
        guard let item = rows[row].tool else { return nil }
        let enabled = item.isEnabled
        let icon = shareIcon(item.icon, size: 13, color: enabled ? ToolboxAppearance.blue : .tertiaryLabelColor)
        icon.setAccessibilityElement(false)
        let title = listLabel(item.name)
        title.toolTip = item.name
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: 13, weight: .medium)
        if !enabled {
            title.textColor = ToolboxAppearance.secondary
            title.setAccessibilityLabel(L10n.text("%@，暂未开放", item.name))
            title.toolTip = L10n.text("暂未开放")
        }
        let row = makeStack([icon, title], axis: .horizontal, spacing: 8)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 19, bottom: 0, right: 8)
        return row
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = NavigationRow()
        view.accent = model.general.accent ?? .controlAccentColor
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if rows.indices.contains(tools.selectedRow), let tool = rows[tools.selectedRow].tool { select(tool) }
    }

    private func select(_ selected: Entry) {
        guard selected.isEnabled, selected != entry else { return }
        activePanel?.endUse()
        activePanel?.view.removeFromSuperview()
        entry = selected

        let next: ToolPanel
        switch selected.kind {
        case nil: next = GeneralSettingsPanel(model: model)
        case .systemStatus:
            let settings = SystemStatusPanel(model: model, sampler: statusSampler)
            settings.onPreview = { [weak self] anchor in self?.onStatusPreview?(anchor) }
            settings.onLivePreviewVisibility = { [weak self] visible in self?.onLivePreviewVisibility?(visible) }
            next = settings
        case .quickActions: next = QuickActionsPanel(heading: selected.name, detail: selected.details, model: model)
        case .island:
            let settings = DisplaySettingsPanel(model: model)
            settings.onDemo = { [weak self] demo, screen in self?.onIslandDemo?(demo, screen) }
            next = settings
        case .menuBar: next = MenuBarPanel(model: model)
        case .lanShare: next = LANSharePanel(heading: selected.name, controller: model.lanShare)
        case .finderTools: next = FinderToolsPanel(heading: selected.name, detail: selected.details)
        case .ipLookup: next = IPPanel(heading: selected.name, paths: model.paths)
        case .storageAnalysis: next = StoragePanel(heading: selected.name, browser: model.storageBrowser)
        case .diskEject: next = DiskEjectPanel(heading: selected.name, detail: selected.details, model: model.disks)
        case .homebrew: next = HomebrewPanel(heading: selected.name, detail: selected.details, model: model.homebrew)
        case .runningApps:
            next = RunningAppsPanel(heading: selected.name, detail: selected.details) { [weak self] in self?.onQuit?() }
        case .zshConfiguration: next = ZshConfigurationPanel(heading: selected.name, detail: selected.details, model: model.zsh)
        case .screenRecording, .audioRecording:
            next = RecordingPanel(heading: selected.name, detail: selected.details, recorder: model.recorder,
                                  kind: selected.kind == .screenRecording ? .screen : .microphone)
        case .clipboardHistory: next = ClipboardPanel(heading: selected.name, detail: selected.details, history: model.clipboard)
        case .presentationAssistant: next = PresentationPanel(heading: selected.name, detail: selected.details, assistant: model.recorder.assistant)
        case .screenshot: next = ScreenshotPanel(heading: selected.name, detail: selected.details, model: model.screenshots)
        case .countdown, .appDiagnostics: return
        }
        next.usesLiquidGlass = model.general.usesLiquidGlass
        next.symbol = selected.icon
        let view = next.view
        view.translatesAutoresizingMaskIntoConstraints = false
        detailView.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: detailView.safeAreaLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: detailView.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
        ])
        activePanel = next
        updateVisibility()
    }

    func updateVisibility() {
        let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
        activePanel?.setVisible(visible)
    }

    private func observeVisibility() {
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            })
        }
    }

    func windowWillClose(_ notification: Notification) {
        activePanel?.endUse()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        onClose?()
    }
}
