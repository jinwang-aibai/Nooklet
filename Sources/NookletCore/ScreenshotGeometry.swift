import CoreGraphics

package enum ScreenshotGeometry {
    /// Selection and crop coordinates both start at the top-left of the captured display.
    package static func pixelRect(_ selection: CGRect, in bounds: CGRect, pixels: CGSize, fixedSize: CGSize? = nil) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, pixels.width > 0, pixels.height > 0 else { return .zero }
        let clipped = selection.standardized.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty else { return .zero }
        let scaleX = pixels.width / bounds.width
        let scaleY = pixels.height / bounds.height
        let x = (clipped.minX - bounds.minX) * scaleX
        let y = (clipped.minY - bounds.minY) * scaleY
        if let fixedSize {
            guard fixedSize.width > 0, fixedSize.height > 0,
                  fixedSize.width <= pixels.width, fixedSize.height <= pixels.height else { return .zero }
            return CGRect(x: min(x.rounded(), pixels.width - fixedSize.width),
                          y: min(y.rounded(), pixels.height - fixedSize.height),
                          width: fixedSize.width, height: fixedSize.height)
        }
        let left = x.rounded()
        let top = y.rounded()
        let right = ((clipped.maxX - bounds.minX) * scaleX).rounded()
        let bottom = ((clipped.maxY - bounds.minY) * scaleY).rounded()
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    package static func moved(_ rect: CGRect, by offset: CGPoint, in bounds: CGRect) -> CGRect {
        CGRect(x: min(max(bounds.minX, rect.minX + offset.x), max(bounds.minX, bounds.maxX - rect.width)),
               y: min(max(bounds.minY, rect.minY + offset.y), max(bounds.minY, bounds.maxY - rect.height)),
               width: rect.width, height: rect.height)
    }
}
