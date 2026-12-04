import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

enum ScreenshotMarkupTool: Int, CaseIterable {
    case rectangle, ellipse, arrow, pen, text, mosaic

    var title: String {
        switch self {
        case .rectangle: L10n.text("矩形")
        case .ellipse: L10n.text("椭圆")
        case .arrow: L10n.text("箭头")
        case .pen: L10n.text("画笔")
        case .text: L10n.text("文字")
        case .mosaic: L10n.text("马赛克")
        }
    }

    var hint: String {
        switch self {
        case .rectangle: L10n.text("拖动绘制矩形")
        case .ellipse: L10n.text("拖动绘制椭圆")
        case .arrow: L10n.text("拖动绘制箭头")
        case .pen: L10n.text("拖动自由画线")
        case .text: L10n.text("点选位置添加文字")
        case .mosaic: L10n.text("拖动遮盖敏感内容")
        }
    }
}

@MainActor
final class ScreenshotCanvas: NSView, NSTextFieldDelegate {
    var drawingEnabled = true
    var onKey: ((NSEvent) -> Bool)?
    private var textField: NSTextField?
    private var pendingText: Mark?

    override func hitTest(_ point: NSPoint) -> NSView? { drawingEnabled ? super.hitTest(point) : nil }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    private struct Mark {
        let tool: ScreenshotMarkupTool
        let color: NSColor
        let lineWidth: CGFloat
        var points: [CGPoint]
        var text = ""

        var rect: CGRect {
            guard let start = points.first, let end = points.last else { return .zero }
            return CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        }
    }

    private let image: CGImage
    private let source: NSImage
    private var pixelated: NSImage?
    private var marks: [Mark] = []
    private var redoMarks: [Mark] = []
    private var draft: Mark?
    var tool = ScreenshotMarkupTool.rectangle
    var color = NSColor(srgbRed: 0.90, green: 0.16, blue: 0.24, alpha: 1)
    var strokeWidth: CGFloat = 3
    var onChange: (() -> Void)?
    var markCount: Int { marks.count }
    var canUndo: Bool { !marks.isEmpty }

    // The pen draws a dot on the first click. A double-click finishes the existing image.
    func discardConfirmationTap(after count: Int) {
        guard marks.count == count + 1, let last = marks.last, last.tool == .pen,
              let start = last.points.first, last.points.allSatisfy({ $0 == start }) else { return }
        marks.removeLast()
        changed()
    }
    var canRedo: Bool { !redoMarks.isEmpty }
    private var imageSize: CGSize { CGSize(width: image.width, height: image.height) }

    var region: CGRect { didSet { needsDisplay = true } }
    private var imageFrame: CGRect { bounds }

    init(image: CGImage) {
        region = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        self.image = image
        source = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        super.init(frame: .zero)
        clipsToBounds = true
        wantsLayer = true
        setAccessibilityLabel(L10n.text("截图标注画布"))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { if drawingEnabled { addCursorRect(bounds.insetBy(dx: 6, dy: 6), cursor: .crosshair) } }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = imageFrame
        let transform = NSAffineTransform()
        transform.translateX(by: frame.minX, yBy: frame.minY)
        transform.scaleX(by: frame.width / region.width, yBy: frame.height / region.height)
        transform.translateX(by: -region.minX, yBy: -region.minY)
        NSGraphicsContext.saveGraphicsState()
        transform.concat()
        render(includeDraft: true)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard imageFrame.contains(local) else { return }
        window?.makeFirstResponder(self)
        let origin = pixelPoint(local)
        let lineWidth = max(1, strokeWidth * region.width / imageFrame.width)
        if tool == .text {
            enterText(at: origin, lineWidth: lineWidth)
            return
        }
        if tool == .mosaic, pixelated == nil { createMosaic() }
        draft = Mark(tool: tool, color: color, lineWidth: lineWidth, points: [origin, origin])
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let tool = draft?.tool else { return }
        let point = pixelPoint(convert(event.locationInWindow, from: nil))
        if tool == .pen {
            draft?.points.append(point)
        } else {
            draft?.points[1] = point
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let mark = draft else { return }
        draft = nil
        if mark.tool == .pen || mark.rect.width > 1 || mark.rect.height > 1 { append(mark) }
        needsDisplay = true
    }

    @objc func undo(_ sender: Any?) {
        guard let mark = marks.popLast() else { return }
        redoMarks.append(mark)
        changed()
    }

    @objc func redo(_ sender: Any?) {
        guard let mark = redoMarks.popLast() else { return }
        marks.append(mark)
        changed()
    }

    func pngData() -> Data? {
        commitText()
        guard var output = image.cropping(to: region) else { return nil }
        if !marks.isEmpty {
            let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
            let fallback = CGColorSpace(name: CGColorSpace.sRGB)!
            let context = CGContext(data: nil, width: output.width, height: output.height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: space.model == .rgb ? space : fallback,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let context else { return nil }
            context.translateBy(x: 0, y: region.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -region.minX, y: -region.minY)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            render(includeDraft: false)
            NSGraphicsContext.restoreGraphicsState()
            guard let rendered = context.makeImage() else { return nil }
            output = rendered
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private func pixelPoint(_ local: CGPoint) -> CGPoint {
        let frame = imageFrame
        return CGPoint(x: region.minX + min(max(0, local.x * region.width / frame.width), region.width),
                       y: region.minY + min(max(0, local.y * region.height / frame.height), region.height))
    }

    private func enterText(at point: CGPoint, lineWidth: CGFloat) {
        commitText()
        let scale = bounds.width / region.width
        let width = min(230, bounds.width)
        let field = NSTextField(frame: CGRect(x: max(0, min((point.x - region.minX) * scale, bounds.width - width)),
                                              y: max(0, min((point.y - region.minY) * scale, bounds.height - 28)), width: width, height: 28))
        field.placeholderString = L10n.text("输入标注文字")
        field.font = .systemFont(ofSize: max(12, lineWidth * 6 * scale), weight: .semibold)
        field.delegate = self
        pendingText = Mark(tool: .text, color: color, lineWidth: lineWidth, points: [point])
        textField = field
        addSubview(field)
        window?.makeFirstResponder(field)
    }

    func commitText() {
        guard let field = textField, var mark = pendingText else { return }
        textField = nil
        pendingText = nil
        mark.text = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        field.delegate = nil
        field.removeFromSuperview()
        if !mark.text.isEmpty { append(mark) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitText()
    }

    private func append(_ mark: Mark) {
        marks.append(mark)
        redoMarks.removeAll()
        changed()
    }

    private func changed() {
        needsDisplay = true
        onChange?()
    }

    private func createMosaic() {
        let original = CIImage(cgImage: image)
        let filter = CIFilter.pixellate()
        filter.inputImage = original.clampedToExtent()
        filter.scale = Float(max(10, region.width / imageFrame.width * 10))
        guard let output = filter.outputImage,
              let rendered = CIContext().createCGImage(output, from: original.extent) else { return }
        pixelated = NSImage(cgImage: rendered, size: imageSize)
    }

    private func render(includeDraft: Bool) {
        NSGraphicsContext.saveGraphicsState()
        let frame = CGRect(origin: .zero, size: imageSize)
        NSBezierPath(rect: frame).addClip()
        source.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        for mark in marks { draw(mark) }
        if includeDraft, let draft { draw(draft) }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func draw(_ mark: Mark) {
        guard let start = mark.points.first, let end = mark.points.last else { return }
        let path: NSBezierPath
        switch mark.tool {
        case .rectangle: path = NSBezierPath(rect: mark.rect)
        case .ellipse: path = NSBezierPath(ovalIn: mark.rect)
        case .arrow:
            path = NSBezierPath()
            path.move(to: start)
            path.line(to: end)
            let angle = atan2(end.y - start.y, end.x - start.x)
            let head = min(hypot(end.x - start.x, end.y - start.y), max(mark.lineWidth * 4, 9))
            for wing in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                path.move(to: end)
                path.line(to: CGPoint(x: end.x - cos(angle + wing) * head, y: end.y - sin(angle + wing) * head))
            }
        case .pen:
            path = NSBezierPath()
            path.move(to: start)
            for point in mark.points.dropFirst() { path.line(to: point) }
            if start == end, mark.points.allSatisfy({ $0 == start }) {
                mark.color.setFill()
                let radius = mark.lineWidth / 2
                NSBezierPath(ovalIn: CGRect(x: start.x - radius, y: start.y - radius,
                                           width: mark.lineWidth, height: mark.lineWidth)).fill()
                return
            }
        case .text:
            let text = NSAttributedString(string: mark.text, attributes: [
                .font: NSFont.systemFont(ofSize: max(12, mark.lineWidth * 6), weight: .semibold),
                .foregroundColor: mark.color, .strokeColor: NSColor.black.withAlphaComponent(0.65), .strokeWidth: -2,
            ])
            let size = text.size()
            text.draw(at: CGPoint(x: max(0, min(start.x, imageSize.width - size.width)),
                                  y: max(0, min(start.y, imageSize.height - size.height))))
            return
        case .mosaic:
            guard let pixelated else { return }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: mark.rect).addClip()
            pixelated.draw(in: CGRect(origin: .zero, size: imageSize), from: .zero,
                           operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        path.lineWidth = mark.lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        mark.color.setStroke()
        path.stroke()
    }
}

