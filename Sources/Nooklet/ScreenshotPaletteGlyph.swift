import AppKit

/// The screenshot palette uses a single 20-point grid so shapes, actions and their hit areas stay aligned.
enum ScreenshotPaletteGlyph {
    case markup(ScreenshotMarkupTool)
    case style, record, undo, redo, save, cancel, done

    func image(label: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            draw()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }

    private func draw() {
        let square = NSRect(x: 2.6, y: 2.6, width: 14.8, height: 14.8)
        switch self {
        case .markup(.rectangle):
            stroke(NSBezierPath(roundedRect: square, xRadius: 2.1, yRadius: 2.1))
        case .markup(.ellipse):
            stroke(NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 16, height: 16)))
        case .markup(.arrow):
            line([(3.7, 16.2), (16.1, 3.8)])
            line([(6.1, 3.8), (16.1, 3.8), (16.1, 13.8)])
        case .markup(.pen):
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 2.7, y: 17.1))
            path.line(to: NSPoint(x: 3.8, y: 12.9))
            path.line(to: NSPoint(x: 14.3, y: 2.4))
            path.curve(to: NSPoint(x: 16.2, y: 2.4), controlPoint1: NSPoint(x: 14.9, y: 1.8), controlPoint2: NSPoint(x: 15.6, y: 1.8))
            path.line(to: NSPoint(x: 17.1, y: 3.3))
            path.curve(to: NSPoint(x: 17.1, y: 5.2), controlPoint1: NSPoint(x: 17.7, y: 3.9), controlPoint2: NSPoint(x: 17.7, y: 4.6))
            path.line(to: NSPoint(x: 6.4, y: 15.9))
            path.close()
            stroke(path)
            line([(12.8, 4), (15.6, 6.8)])
        case .markup(.mosaic):
            stroke(NSBezierPath(roundedRect: square, xRadius: 2.1, yRadius: 2.1))
            for origin in [CGFloat(4), 10.3] {
                NSBezierPath(roundedRect: NSRect(x: origin, y: origin, width: 5.7, height: 5.7), xRadius: 0.9, yRadius: 0.9).fill()
            }
        case .markup(.text):
            line([(3.3, 2.6), (16.7, 2.6)])
            line([(10, 2.6), (10, 17.4)])
        case .style:
            let tag = NSBezierPath()
            tag.move(to: NSPoint(x: 3.7, y: 3.8))
            tag.line(to: NSPoint(x: 12.8, y: 3.8))
            tag.curve(to: NSPoint(x: 14.4, y: 4.6), controlPoint1: NSPoint(x: 13.6, y: 3.8), controlPoint2: NSPoint(x: 14.1, y: 4.1))
            tag.line(to: NSPoint(x: 18.1, y: 9))
            tag.curve(to: NSPoint(x: 18.1, y: 11), controlPoint1: NSPoint(x: 18.6, y: 9.6), controlPoint2: NSPoint(x: 18.6, y: 10.4))
            tag.line(to: NSPoint(x: 14.4, y: 15.4))
            tag.curve(to: NSPoint(x: 12.8, y: 16.2), controlPoint1: NSPoint(x: 14, y: 16), controlPoint2: NSPoint(x: 13.6, y: 16.2))
            tag.line(to: NSPoint(x: 3.7, y: 16.2))
            tag.curve(to: NSPoint(x: 1.6, y: 14.1), controlPoint1: NSPoint(x: 2.4, y: 16.2), controlPoint2: NSPoint(x: 1.6, y: 15.4))
            tag.line(to: NSPoint(x: 1.6, y: 5.9))
            tag.curve(to: NSPoint(x: 3.7, y: 3.8), controlPoint1: NSPoint(x: 1.6, y: 4.6), controlPoint2: NSPoint(x: 2.4, y: 3.8))
            tag.close()
            stroke(tag)
            NSBezierPath(ovalIn: NSRect(x: 12.2, y: 8.8, width: 2.4, height: 2.4)).fill()
        case .record:
            stroke(NSBezierPath(roundedRect: NSRect(x: 1.8, y: 4.3, width: 11.2, height: 11.4), xRadius: 2, yRadius: 2))
            line([(13, 8.3), (18, 5.4), (18, 14.6), (13, 11.7)])
        case .undo, .redo:
            NSGraphicsContext.saveGraphicsState()
            if case .redo = self {
                let mirror = NSAffineTransform()
                mirror.translateX(by: 20, yBy: 0)
                mirror.scaleX(by: -1, yBy: 1)
                mirror.concat()
            }
            line([(6.8, 2.7), (2.1, 7.1), (6.8, 11.4)])
            let turn = NSBezierPath()
            turn.move(to: NSPoint(x: 2.3, y: 7.1))
            turn.line(to: NSPoint(x: 12.1, y: 7.1))
            turn.curve(to: NSPoint(x: 12.1, y: 16.6), controlPoint1: NSPoint(x: 19.5, y: 7.1), controlPoint2: NSPoint(x: 19.5, y: 16.6))
            turn.line(to: NSPoint(x: 6.6, y: 16.6))
            stroke(turn)
            NSGraphicsContext.restoreGraphicsState()
        case .save:
            line([(10, 2.4), (10, 14.1)])
            line([(4.6, 8.8), (10, 14.3), (15.4, 8.8)])
            line([(3.5, 17.4), (16.5, 17.4)])
        case .cancel:
            line([(4.1, 4.1), (15.9, 15.9)])
            line([(15.9, 4.1), (4.1, 15.9)])
        case .done:
            line([(2.4, 10.2), (7.3, 15.1), (17.8, 4.7)], width: 1.8)
        }
    }

    private func line(_ points: [(CGFloat, CGFloat)], width: CGFloat = 1.2) {
        let path = NSBezierPath()
        guard let first = points.first else { return }
        path.move(to: NSPoint(x: first.0, y: first.1))
        for (x, y) in points.dropFirst() { path.line(to: NSPoint(x: x, y: y)) }
        stroke(path, width: width)
    }

    private func stroke(_ path: NSBezierPath, width: CGFloat = 1.2) {
        path.lineWidth = width
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.stroke()
    }
}
