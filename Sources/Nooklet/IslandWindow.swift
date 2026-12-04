import AppKit
import NookletCore
import SwiftUI

@MainActor
final class IslandWindow {
    private let panel: IslandPanel
    private let hosting: IslandHostingView<IslandView>
    private(set) var layout: IslandLayout
    private var target = CGSize.zero
    private var width = AxisSpring()
    private var height = AxisSpring()
    private var timer: Timer?
    private var lastTick = ContinuousClock.now

    init(layout: IslandLayout, content: IslandView) {
        self.layout = layout
        panel = IslandPanel(contentRect: layout.frame(width: 180, height: layout.headerHeight),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.title = L10n.text("Nooklet 灵动岛")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hosting = IslandHostingView(rootView: content)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        panel.contentView = hosting
    }

    var visibleWidth: CGFloat { panel.isVisible ? panel.frame.width : 0 }

    func updateLayout(_ layout: IslandLayout, content: IslandView) {
        guard self.layout != layout else { return }
        self.layout = layout
        hosting.rootView = content
    }

    func resize(width: CGFloat, extensionHeight: CGFloat, visible: Bool, animated: Bool) {
        let requestedWidth = max(width, layout.notchedCompactWidth ?? 0)
        let frame = layout.frame(width: requestedWidth, height: layout.headerHeight + extensionHeight)
        target = frame.size
        if !visible, panel.isVisible { panel.orderOut(nil) }
        if !visible || !panel.isVisible || !animated {
            stopTimer()
            self.width = AxisSpring(value: target.width)
            self.height = AxisSpring(value: target.height)
            applyFrame(frame)
            if visible, !panel.isVisible { panel.orderFrontRegardless() }
        } else if timer == nil && panel.frame != frame {
            lastTick = .now
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func close() {
        stopTimer()
        panel.orderOut(nil)
    }

    private func tick() {
        let now = ContinuousClock.now
        let interval = lastTick.duration(to: now).components
        let step = min(0.05, CGFloat(interval.seconds) + CGFloat(interval.attoseconds) / 1e18)
        lastTick = now
        width.advance(toward: target.width, by: step)
        height.advance(toward: target.height, by: step)
        if width.settled(at: target.width), height.settled(at: target.height) {
            width = AxisSpring(value: target.width)
            height = AxisSpring(value: target.height)
            stopTimer()
        }
        applyFrame(layout.frame(width: width.value, height: height.value))
    }

    private func applyFrame(_ frame: CGRect) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private struct AxisSpring {
        var value: CGFloat = 0
        var velocity: CGFloat = 0

        mutating func advance(toward target: CGFloat, by step: CGFloat) {
            let rate: CGFloat = 23
            let offset = value - target
            let slope = velocity + rate * offset
            let decay = exp(-rate * step)
            value = target + (offset + slope * step) * decay
            velocity = (velocity - rate * slope * step) * decay
        }

        func settled(at target: CGFloat) -> Bool { abs(value - target) < 0.35 && abs(velocity) < 3 }
    }
}

private final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
