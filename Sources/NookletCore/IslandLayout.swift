import Foundation

package struct IslandLayout: Equatable {
    package static let metricSideWidth: CGFloat = 35

    package let screen: CGRect
    package let notch: ClosedRange<CGFloat>?
    package let headerHeight: CGFloat

    package init(screen: CGRect, notch: ClosedRange<CGFloat>?, menuInset: CGFloat, notchHeight: CGFloat, fallbackHeight: CGFloat) {
        self.screen = screen
        self.notch = notch
        // When auto-hide makes the usable frame touch the top edge, use the fallback only for that display.
        let menuHeight = menuInset > 0 && menuInset < 100 ? menuInset : fallbackHeight
        headerHeight = notch != nil && notchHeight > 0 ? notchHeight : menuHeight
    }

    package var notchWidth: CGFloat { notch.map { $0.upperBound - $0.lowerBound } ?? 0 }
    package var notchedCompactWidth: CGFloat? {
        notch.map { max(122, $0.upperBound - $0.lowerBound + 2 * Self.metricSideWidth) }
    }

    package func compactWidth(hasMetrics: Bool, matching referenceWidth: CGFloat?) -> CGFloat {
        notchedCompactWidth ?? (hasMetrics ? (referenceWidth ?? 256) : 122)
    }

    package func frame(width: CGFloat, height: CGFloat) -> CGRect {
        let width = min(max(width, notchWidth), max(1, screen.width - 12))
        let height = min(max(height, headerHeight), screen.height)
        let center = notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? screen.midX
        let left = min(max(center - width / 2, screen.minX), screen.maxX - width)
        return CGRect(x: left, y: screen.maxY - height, width: width, height: height)
    }

    package func overlapsMenuBarItems(width: CGFloat, items: [CGRect]) -> Bool {
        let header = frame(width: width, height: headerHeight).insetBy(dx: -3, dy: 0)
        return items.contains { !$0.isEmpty && $0.intersects(header) }
    }

    /// Largest centered island that fits between this display's menu items.
    package func availableNoticeWidth(avoiding items: [CGRect]) -> CGFloat {
        let center = notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? screen.midX
        let band = CGRect(x: screen.minX, y: screen.maxY - headerHeight, width: screen.width, height: headerHeight)
        var radius = min(center - screen.minX, screen.maxX - center) - 6
        for item in items where !item.isEmpty && band.intersects(item) {
            let distance = max(item.minX - center, center - item.maxX)
            radius = min(radius, distance - 4)
        }
        return max(0, floor(2 * radius))
    }
}
