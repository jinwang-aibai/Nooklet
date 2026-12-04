import AppKit

@MainActor
final class ScreenshotPalette: NSView {
    var choose: ((ScreenshotMarkupTool?) -> Void)?
    var colorChanged: ((NSColor) -> Void)?
    var widthChanged: ((CGFloat) -> Void)?
    var undo: (() -> Void)?
    var redo: (() -> Void)?
    var record: (() -> Void)? {
        didSet {
            recordButton?.isHidden = record == nil
            recordDivider?.isHidden = record == nil
        }
    }
    private var recordButton: NSButton?
    private var recordDivider: NSView?
    private var hintTask: Task<Void, Never>?
    private var hintView: PaletteHint?
    var save: (() -> Void)?
    var finish: (() -> Void)?
    var cancel: (() -> Void)?
    private let row = NSStackView()
    private var tools: [PaletteButton] = []
    private var history: [NSButton] = []

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.white.cgColor
        row.orientation = .horizontal
        row.spacing = 0
        row.alignment = .centerY
        pinShareView(row, to: self, horizontal: 3, vertical: 5)
        for tool in [ScreenshotMarkupTool.rectangle, .ellipse, .arrow, .pen, .mosaic, .text] {
            let toolButton = button(.markup(tool), tool.title, #selector(selectTool(_:)), tag: tool.rawValue)
            toolButton.hint = tool.hint
            tools.append(toolButton)
        }
        _ = button(.style, "标注样式", #selector(styles(_:)))
        recordDivider = divider()
        recordButton = button(.record, "录制此选区", #selector(recordRegion))
        recordDivider?.isHidden = true
        recordButton?.isHidden = true
        _ = divider()
        history = [button(.undo, "撤销", #selector(undoMark)), button(.redo, "重做", #selector(redoMark))]
        _ = button(.save, "保存…", #selector(saveImage))
        _ = button(.cancel, "取消", #selector(cancelImage))
        let done = button(.done, "复制并完成", #selector(copyImage))
        done.contentTintColor = PaletteButton.blue
        done.hint = L10n.text("复制并完成（也可双击选区）")
        update(tool: nil, canUndo: false, canRedo: false)
    }

    required init?(coder: NSCoder) { nil }

    func update(tool: ScreenshotMarkupTool?, canUndo: Bool, canRedo: Bool) {
        for button in tools {
            let selected = button.tag == tool?.rawValue
            button.selectedTool = selected
            button.contentTintColor = selected ? PaletteButton.blue : PaletteButton.ink
            button.setAccessibilityValue(selected ? 1 : 0)
        }
        history[0].isEnabled = canUndo
        history[1].isHidden = !canRedo
        history[1].isEnabled = canRedo
    }

    private func button(_ glyph: ScreenshotPaletteGlyph, _ title: String, _ action: Selector, tag: Int = 0) -> PaletteButton {
        let name = L10n.text(title)
        let button = PaletteButton(image: glyph.image(label: name), target: self, action: action)
        button.isBordered = false
        button.imageScaling = .scaleNone
        button.hint = name
        button.hover = { [weak self] sender, inside in self?.hover(sender, inside: inside) }
        button.setAccessibilityLabel(name)
        button.tag = tag
        button.contentTintColor = PaletteButton.ink
        button.widthAnchor.constraint(equalToConstant: 38).isActive = true
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        row.addArrangedSubview(button)
        return button
    }

    private func divider() -> NSView {
        let spacer = NSView()
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor(srgbRed: 239/255, green: 239/255, blue: 240/255, alpha: 1).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        spacer.addSubview(line)
        NSLayoutConstraint.activate([
            spacer.widthAnchor.constraint(equalToConstant: 23), spacer.heightAnchor.constraint(equalToConstant: 16),
            line.centerXAnchor.constraint(equalTo: spacer.centerXAnchor), line.centerYAnchor.constraint(equalTo: spacer.centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 16),
        ])
        row.addArrangedSubview(spacer)
        return spacer
    }

    @objc private func selectTool(_ button: NSButton) { choose?(ScreenshotMarkupTool(rawValue: button.tag)) }
    @objc private func undoMark() { undo?() }
    @objc private func redoMark() { redo?() }
    @objc private func copyImage() { finish?() }
    @objc private func recordRegion() { record?() }

    private func hover(_ button: PaletteButton, inside: Bool) {
        clearHint()
        guard inside else { return }
        hintTask = Task { @MainActor [weak self, weak button] in
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            guard let self, let button, let parent = superview, window?.isVisible == true, !isHidden else { return }
            let label = PaletteHint(button.hint)
            let rect = parent.convert(button.bounds, from: button)
            let x = min(max(3, rect.midX - label.frame.width / 2), parent.bounds.maxX - label.frame.width - 3)
            let palette = parent.convert(bounds, from: self)
            let below = palette.maxY + 5
            let y = below + label.frame.height < parent.bounds.maxY ? below : palette.minY - label.frame.height - 5
            label.setFrameOrigin(CGPoint(x: x, y: y))
            parent.addSubview(label)
            hintView = label
        }
    }

    private func clearHint() {
        hintTask?.cancel()
        hintView?.removeFromSuperview()
        hintView = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { clearHint() }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc private func saveImage() { save?() }
    @objc private func cancelImage() { cancel?() }

    private let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]
    private var selectedColor = 0
    private var selectedWidth = 1
    @objc private func styles(_ button: NSButton) {
        let menu = NSMenu()
        for (index, name) in ["红色", "黄色", "绿色", "蓝色", "白色", "黑色"].enumerated() {
            let item = menu.addItem(withTitle: L10n.text(name), action: #selector(color(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = index == selectedColor ? .on : .off
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [colors[index]]))
        }
        menu.addItem(.separator())
        for (index, name) in ["细线", "中线", "粗线"].enumerated() {
            let item = menu.addItem(withTitle: L10n.text(name), action: #selector(width(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = index == selectedWidth ? .on : .off
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: -3), in: button)
    }
    @objc private func color(_ item: NSMenuItem) { selectedColor = item.tag; colorChanged?(colors[item.tag]) }
    @objc private func width(_ item: NSMenuItem) { selectedWidth = item.tag; widthChanged?([1.5, 3, 6][item.tag]) }
}

private final class PaletteButton: NSButton {
    static let ink = NSColor(srgbRed: 18/255, green: 20/255, blue: 25/255, alpha: 1)
    static let blue = NSColor(srgbRed: 48/255, green: 114/255, blue: 233/255, alpha: 1)
    var selectedTool = false { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    var hint = ""

    override func draw(_ dirtyRect: NSRect) {
        if selectedTool || (hovered && isEnabled) {
            let tint = selectedTool ? Self.blue.withAlphaComponent(0.10) : Self.ink.withAlphaComponent(0.05)
            tint.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        super.draw(dirtyRect)
    }

    var hover: ((PaletteButton, Bool) -> Void)?
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = tracking
        addTrackingArea(tracking)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; hover?(self, true) }
    override func mouseExited(with event: NSEvent) { hovered = false; hover?(self, false) }
    override func mouseDown(with event: NSEvent) { hover?(self, false); super.mouseDown(with: event) }
}

private final class PaletteHint: NSView {
    init(_ hint: String) {
        let label = NSTextField(labelWithString: hint)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        super.init(frame: CGRect(x: 0, y: 0, width: label.frame.width + 14, height: label.frame.height + 6))
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        label.setFrameOrigin(CGPoint(x: 7, y: 3))
        addSubview(label)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
