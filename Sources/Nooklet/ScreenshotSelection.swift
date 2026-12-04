import AppKit
import NookletCore
import UniformTypeIdentifiers

@MainActor
final class ScreenshotSelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private var doubleClickDown: NSEvent?

    override func sendEvent(_ event: NSEvent) {
        guard attachedSheet == nil, let surface = contentView as? ScreenshotSelectionView else {
            doubleClickDown = nil
            super.sendEvent(event)
            return
        }
        switch event.type {
        case .leftMouseDown:
            doubleClickDown = surface.startsConfirmation(event) ? event : nil
            if doubleClickDown != nil { return }
        case .leftMouseDragged:
            if let down = doubleClickDown {
                let point = event.locationInWindow
                guard hypot(point.x - down.locationInWindow.x, point.y - down.locationInWindow.y) >= 3 else { return }
                doubleClickDown = nil
                super.sendEvent(down)
            }
        case .leftMouseUp where doubleClickDown != nil:
            doubleClickDown = nil
            surface.finishDoubleClick()
            return
        default: break
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, !(firstResponder is NSTextView),
           event.modifierFlags.contains(.command), let surface = contentView as? ScreenshotSelectionView,
           surface.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    init(screen: NSScreen, image: CGImage, fixedSize: CGSize?, initialRegion: CGRect? = nil,
         windows: [(CGWindowID, CGRect)] = [], captureWindow: ((CGWindowID) async throws -> CGImage)? = nil,
         pasteboard: NSPasteboard = .general, onRecord: ((CGRect) -> Bool)? = nil, onRegion: @escaping (CGRect) -> Void = { _ in }, onFinish: @escaping () -> Void) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        isOpaque = true
        backgroundColor = .black
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        let selection = ScreenshotSelectionView(image: image, fixedSize: fixedSize, pasteboard: pasteboard, onFinish: onFinish)
        selection.windows = windows
        selection.captureWindow = captureWindow
        selection.configureRecording(onRecord)
        selection.onRegion = onRegion
        contentView = selection
        initialFirstResponder = selection
        if let initialRegion { selection.beginEditing(region: initialRegion) }
    }
}

@MainActor
private final class ScreenshotSelectionView: NSView {
    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Self(rawValue: 1)
        static let right = Self(rawValue: 2)
        static let top = Self(rawValue: 4)
        static let bottom = Self(rawValue: 8)
    }
    private enum Drag {
        case pending(CGPoint)
        case draw(CGPoint)
        case move(CGPoint, CGRect)
        case resize(Edges, CGRect)
    }

    private let image: CGImage
    private let background: NSImage
    private let fixedSize: CGSize?
    private let pasteboard: NSPasteboard
    private let onFinish: () -> Void
    private var firstClickMarkCount: Int?
    var windows: [(CGWindowID, CGRect)] = []
    var captureWindow: ((CGWindowID) async throws -> CGImage)?
    var onRegion: ((CGRect) -> Void)?
    private var pickingWindow = false
    private var canvas: ScreenshotCanvas?
    private var activeTool: ScreenshotMarkupTool?
    private var ink = NSColor.systemRed
    private var thickness: CGFloat = 3
    private var windowImage: CGImage?
    private var windowFrame: CGRect?
    private var captureBounds: CGRect { windowFrame ?? bounds }
    private let outline = SelectionOutline()
    private var holdingSpace = false
    private var drag: Drag?
    private var selection = CGRect.zero
    private var confirmed = false
    private var pixels: CGSize { CGSize(width: windowImage?.width ?? image.width, height: windowImage?.height ?? image.height) }
    private var crop: CGRect { ScreenshotGeometry.pixelRect(selection, in: captureBounds, pixels: pixels, fixedSize: fixedSize) }
    private lazy var actions: ScreenshotPalette = {
        let palette = ScreenshotPalette()
        palette.choose = { [weak self] tool in
            guard let self else { return }
            canvas?.commitText()
            activeTool = activeTool == tool ? nil : tool
            canvas?.drawingEnabled = activeTool != nil
            if let tool { canvas?.tool = tool }
            window?.makeFirstResponder(activeTool == nil ? self : canvas)
            refreshTools()
        }
        palette.undo = { [weak self] in self?.canvas?.undo(nil) }
        palette.redo = { [weak self] in self?.canvas?.redo(nil) }
        palette.widthChanged = { [weak self] width in self?.thickness = width; self?.canvas?.strokeWidth = width }
        palette.colorChanged = { [weak self] color in self?.ink = color; self?.canvas?.color = color }
        palette.finish = { [weak self] in self?.copySelection() }
        palette.save = { [weak self] in self?.saveSelection() }
        palette.cancel = { [weak self] in self?.cancelSelection() }
        return palette
    }()

    func configureRecording(_ start: ((CGRect) -> Bool)?) {
        guard let start else { return }
        actions.record = { [weak self] in
            guard let self, confirmed else { return }
            if start(selection) { onFinish() } else { NSSound.beep() }
        }
    }

    init(image: CGImage, fixedSize: CGSize?, pasteboard: NSPasteboard, onFinish: @escaping () -> Void) {
        self.image = image
        background = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        self.fixedSize = fixedSize
        self.pasteboard = pasteboard
        self.onFinish = onFinish
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved], owner: self, userInfo: nil))
        addSubview(outline)
        addSubview(actions)
        actions.isHidden = true
        setAccessibilityLabel(L10n.text("截图选区"))
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard confirmed, let hit, hit !== actions, !hit.isDescendant(of: actions) else { return hit }
        let local = convert(point, from: superview)
        if holdingSpace || (!resizeEdges(at: local).isEmpty && fixedSize == nil) { return self }
        return hit
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        guard confirmed else { return }
        if activeTool == nil || holdingSpace { addCursorRect(selection, cursor: .openHand) }
        if fixedSize == nil {
            for x in [selection.minX, selection.maxX] {
                addCursorRect(CGRect(x: x - 5, y: selection.minY, width: 10, height: selection.height), cursor: .resizeLeftRight)
            }
            for y in [selection.minY, selection.maxY] {
                addCursorRect(CGRect(x: selection.minX, y: y - 5, width: selection.width, height: 10), cursor: .resizeUpDown)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { holdingSpace = false; refreshTools() }
        else { super.keyUp(with: event) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window, fixedSize != nil || captureWindow != nil {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.selection.isEmpty, self.drag == nil, !self.confirmed else { return }
                self.updateHover(at: self.convert(window.mouseLocationOutsideOfEventStream, from: nil))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        background.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let mask = NSBezierPath(rect: bounds)
        mask.windingRule = .evenOdd
        if !selection.isEmpty { mask.appendRect(selection) }
        NSColor.black.withAlphaComponent(0.48).setFill()
        mask.fill()

        if captureWindow != nil, drag == nil, !confirmed, !selection.isEmpty {
            NSColor.systemBlue.setStroke()
            NSBezierPath.stroke(selection.insetBy(dx: 0.5, dy: 0.5))
        }
        if !selection.isEmpty {
            let size = crop.size
            drawBadge("\(Int(size.width)) × \(Int(size.height)) px", x: selection.minX, y: max(5, selection.minY - 27))
        } else {
            drawBadge(L10n.text(captureWindow == nil ? "拖动选取区域 · Esc 取消" : "单击选择窗口 · 拖动选取区域 · Esc 取消"), x: 18, y: 18)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: pointer(event))
    }

    private func updateHover(at point: CGPoint) {
        guard !confirmed, drag == nil, !pickingWindow else { return }
        if captureWindow != nil {
            selection = windows.first { $0.1.contains(point) }?.1.intersection(bounds) ?? .zero
            needsDisplay = true
        } else if fixedSize != nil, !confirmed { placeFixed(around: point) }
    }

    func startsConfirmation(_ event: NSEvent) -> Bool {
        let local = convert(event.locationInWindow, from: nil)
        let target = hitTest(convert(local, to: superview))
        if event.clickCount == 1 {
            // A double-click starting in a text field or toolbar belongs to that control.
            let hitImage = target === self || (canvas != nil && target === canvas)
            firstClickMarkCount = hitImage && (!confirmed || selection.contains(local)) ? canvas?.markCount ?? 0 : nil
            return false
        }
        guard let target else { return false }
        return event.clickCount == 2 && confirmed && selection.contains(local) && firstClickMarkCount != nil
            && target !== actions && !target.isDescendant(of: actions)
    }

    func finishDoubleClick() {
        guard let count = firstClickMarkCount else { return }
        firstClickMarkCount = nil
        canvas?.discardConfirmationTap(after: count)
        copySelection()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = pointer(event)
        if captureWindow != nil, !confirmed, canvas == nil {
            guard !pickingWindow else { return }
            updateHover(at: point)
            drag = .pending(point)
            return
        }
        guard captureBounds.insetBy(dx: -6, dy: -6).contains(convert(event.locationInWindow, from: nil)) else { return }
        canvas?.commitText()
        let edges = confirmed && fixedSize == nil ? resizeEdges(at: point) : []
        if !edges.isEmpty {
            drag = .resize(edges, selection)
        } else if confirmed, selection.contains(point) {
            drag = .move(point, selection)
        } else if fixedSize != nil {
            placeFixed(around: point)
            drag = .move(point, selection)
        } else {
            guard canvas == nil else { return }
            selection = CGRect(origin: point, size: .zero)
            drag = .draw(point)
        }
        confirmed = false
        updatePresentation()
    }

    private func pickWindow(at point: CGPoint) {
        guard let captureWindow, !pickingWindow, let (id, frame) = windows.first(where: { $0.1.contains(point) }) else { return }
        pickingWindow = true
        Task {
            defer { pickingWindow = false }
            do {
                let result = try await captureWindow(id)
                guard self.window?.isVisible == true else { return }
                self.captureWindow = nil
                self.windowImage = result
                let visible = frame.intersection(bounds)
                // Keep the entire window in the export, including any offscreen portion.
                if visible == frame {
                    selection = frame
                } else {
                    let scale = min(visible.width / CGFloat(result.width), visible.height / CGFloat(result.height))
                    selection = CGRect(origin: visible.origin, size: CGSize(width: CGFloat(result.width) * scale,
                                                                           height: CGFloat(result.height) * scale))
                }
                windowFrame = selection
                beginEditing(region: selection)
            } catch { self.showError(error) }
        }
    }

    override func mouseDragged(with event: NSEvent) { updateDrag(to: pointer(event)) }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        updateDrag(to: pointer(event))
        if case let .pending(start) = drag {
            drag = nil
            pickWindow(at: start)
            return
        }
        drag = nil
        confirmed = crop.width >= 1 && crop.height >= 1
        if confirmed { beginEditing(region: selection) }
        else { selection = .zero; updatePresentation(); updateHover(at: pointer(event)) }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    fileprivate func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 49: holdingSpace = true; window?.makeFirstResponder(self); refreshTools()
        case 53: cancelSelection()
        case 13 where event.modifierFlags.contains(.command): cancelSelection()
        case 36, 76: copySelection()
        case 8 where event.modifierFlags.contains(.command): copySelection()
        case 1 where event.modifierFlags.contains(.command): saveSelection()
        case 6 where event.modifierFlags.contains(.command):
            if event.modifierFlags.contains(.shift) { canvas?.redo(nil) } else { canvas?.undo(nil) }
        default: return false
        }
        return true
    }

    private func cancelSelection() { onFinish() }

    func beginEditing(region: CGRect) {
        selection = region.intersection(captureBounds)
        guard !crop.isEmpty else { return }
        confirmed = true
        captureWindow = nil
        if windowImage == nil { onRegion?(selection) }
        if canvas == nil {
            let editor = ScreenshotCanvas(image: windowImage ?? image)
            editor.strokeWidth = thickness
            editor.color = ink
            editor.onChange = { [weak self] in self?.refreshTools() }
            editor.onKey = { [weak self] event in self?.handleKey(event) ?? false }
            canvas = editor
            addSubview(editor, positioned: .below, relativeTo: outline)
        }
        window?.makeFirstResponder(activeTool == nil ? self : canvas)
        updatePresentation()
        refreshTools()
    }

    private func refreshTools() {
        canvas?.drawingEnabled = activeTool != nil && !holdingSpace
        actions.update(tool: activeTool, canUndo: canvas?.canUndo == true, canRedo: canvas?.canRedo == true)
        positionPalette()
        window?.invalidateCursorRects(for: self)
        if let canvas { window?.invalidateCursorRects(for: canvas) }
    }

    private func copySelection() {
        guard let data = canvas?.pngData() else { return }
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        pasteboard.clearContents()
        if pasteboard.writeObjects([item]) { onFinish() }
        else { showError(CocoaError(.fileWriteUnknown)) }
    }

    private func saveSelection() {
        guard let window, let data = canvas?.pngData() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = L10n.text("截图.png")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic); self?.onFinish() }
            catch { self?.showError(error) }
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    private func pointer(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(point.x, captureBounds.minX), captureBounds.maxX),
                       y: min(max(point.y, captureBounds.minY), captureBounds.maxY))
    }

    private func placeFixed(around point: CGPoint) {
        guard let fixedSize, !bounds.isEmpty else { return }
        let width = fixedSize.width * bounds.width / pixels.width
        let height = fixedSize.height * bounds.height / pixels.height
        let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
        selection = ScreenshotGeometry.moved(rect, by: .zero, in: bounds)
        updatePresentation()
    }

    private func resizeEdges(at point: CGPoint) -> Edges {
        guard selection.insetBy(dx: -6, dy: -6).contains(point) else { return [] }
        var result: Edges = []
        if abs(point.x - selection.minX) <= 6 { result.insert(.left) }
        else if abs(point.x - selection.maxX) <= 6 { result.insert(.right) }
        if abs(point.y - selection.minY) <= 6 { result.insert(.top) }
        else if abs(point.y - selection.maxY) <= 6 { result.insert(.bottom) }
        return result
    }

    private func updateDrag(to point: CGPoint) {
        switch drag {
        case let .pending(start):
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            drag = .draw(start)
            updateDrag(to: point)
            return
        case let .draw(start):
            selection = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y).standardized
        case let .move(start, rect):
            selection = ScreenshotGeometry.moved(rect, by: CGPoint(x: point.x - start.x, y: point.y - start.y), in: captureBounds)
        case let .resize(edges, rect):
            let left = edges.contains(.left) ? min(point.x, rect.maxX - 1) : rect.minX
            let top = edges.contains(.top) ? min(point.y, rect.maxY - 1) : rect.minY
            let right = edges.contains(.right) ? max(point.x, rect.minX + 1) : rect.maxX
            let bottom = edges.contains(.bottom) ? max(point.y, rect.minY + 1) : rect.maxY
            selection = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        case nil: return
        }
        updatePresentation()
    }

    private func updatePresentation() {
        if let canvas, !crop.isEmpty {
            canvas.frame = selection
            canvas.region = crop
        }
        outline.frame = bounds
        outline.region = selection
        outline.showsHandles = fixedSize == nil && (confirmed || canvas != nil)
        outline.needsDisplay = true
        actions.isHidden = !confirmed
        positionPalette()
        needsDisplay = true
    }

    private func positionPalette() {
        guard confirmed else { return }
        let size = actions.fittingSize
        let x = max(0, min(max(6, selection.maxX - size.width), bounds.maxX - size.width - 6))
        let gap: CGFloat = 13
        let below = selection.maxY + gap
        let above = selection.minY - gap - size.height
        let y = below + size.height <= bounds.maxY ? below : (above >= 0 ? above : max(0, selection.maxY - size.height - gap))
        actions.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    private func drawBadge(_ label: String, x: CGFloat, y: CGFloat) {
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        let frame = CGRect(x: min(x, bounds.width - size.width - 18), y: y, width: size.width + 14, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: frame.minX + 7, y: frame.minY + 4))
    }
}


private final class SelectionOutline: NSView {
    var region = CGRect.zero
    var showsHandles = false
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !region.isEmpty else { return }
        NSColor.systemBlue.setStroke()
        NSBezierPath.stroke(region.insetBy(dx: 0.5, dy: 0.5))
        guard showsHandles else { return }
        NSColor.white.setFill()
        for x in [region.minX, region.midX, region.maxX] {
            for y in [region.minY, region.midY, region.maxY] where x != region.midX || y != region.midY {
                let handle = NSBezierPath(ovalIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                handle.fill()
                handle.stroke()
            }
        }
    }
}
