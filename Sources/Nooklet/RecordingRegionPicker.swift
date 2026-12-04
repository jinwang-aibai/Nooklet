import AppKit
import SwiftUI
import NookletCore

/// Select in display points, then convert to Quartz's global top-left coordinate system.
@MainActor
final class RecordingRegionPicker {
    private var windows: [NSWindow] = []
    private var completion: CheckedContinuation<CGRect?, Never>?

    private var screenObserver: NSObjectProtocol?

    func select(recorder: CaptureRecorder, initialRegion: CGRect?) async -> CGRect? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            completion = continuation
            var selectedPanel: NSPanel?
            for screen in screens {
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
                let display = CGDisplayBounds(id.uint32Value)
                let panel = RegionPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                panel.setFrame(screen.frame, display: false)
                panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hidesOnDeactivate = true
                panel.isReleasedWhenClosed = false
                let view = RegionSurface(frame: CGRect(origin: .zero, size: screen.frame.size), recorder: recorder)
                view.beganSelection = { [weak self, weak view] in
                    for case let other as RegionSurface in self?.windows.compactMap(\.contentView) ?? [] where other !== view {
                        other.clearSelection()
                    }
                }
                view.finish = { [weak self] rect in
                    self?.finish(rect.map {
                        CGRect(x: display.minX + $0.minX, y: display.maxY - $0.maxY, width: $0.width, height: $0.height)
                    })
                }
                panel.contentView = view
                panel.makeFirstResponder(view)
                windows.append(panel)
                if let initialRegion, display.contains(CGPoint(x: initialRegion.midX, y: initialRegion.midY)) {
                    let clipped = initialRegion.intersection(display)
                    view.showSelection(CGRect(x: clipped.minX - display.minX, y: display.maxY - clipped.maxY,
                                              width: clipped.width, height: clipped.height))
                    selectedPanel = panel
                }
            }
            guard !windows.isEmpty else { finish(); return }
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
            NSApp.activate(ignoringOtherApps: true)
            windows.forEach { $0.orderFrontRegardless() }
            (selectedPanel ?? windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? windows.first)?.makeKey()
        }
    }

    func finish(_ rect: CGRect? = nil) {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for panel in windows {
            panel.orderOut(nil)
            (panel.contentView as? RegionSurface)?.clearSelection()
            panel.contentView = nil
        }
        windows.removeAll()
        let done = completion
        completion = nil
        done?.resume(returning: rect)
    }
}

private final class RegionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { (contentView as? RegionSurface)?.finish?(nil) }
}

final class RegionSurface: NSView {
    var finish: ((CGRect?) -> Void)?
    var beganSelection: (() -> Void)?
    private let recorder: CaptureRecorder
    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Self(rawValue: 1), right = Self(rawValue: 2), bottom = Self(rawValue: 4), top = Self(rawValue: 8)
    }
    private enum Drag { case draw, move, resize(Edges) }
    private var drag: Drag?
    private var anchor = CGPoint.zero
    private var original = CGRect.zero
    private(set) var region = CGRect.zero
    private var toolbar: NSVisualEffectView?

    init(frame: NSRect, recorder: CaptureRecorder) {
        self.recorder = recorder
        super.init(frame: frame)
    }

    func showSelection(_ rect: CGRect) {
        region = rect.intersection(bounds).integral
        guard region.width >= 2, region.height >= 2 else { clearSelection(); return }
        if toolbar == nil {
            let width = min(530, max(1, bounds.width - 12))
            let controls = RecordingSetup(recorder: recorder, kind: .screen, cancel: { [weak self] in self?.finish?(nil) }) { [weak self] in
                self?.confirm()
            }
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(white: 0.15).opacity(0.80))
            .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: controls)
            let card = NSVisualEffectView()
            card.appearance = NSAppearance(named: .vibrantDark)
            card.material = .hudWindow
            card.blendingMode = .withinWindow
            card.state = .active
            card.wantsLayer = true
            card.layer?.cornerRadius = 12
            card.layer?.masksToBounds = true
            pinShareView(host, to: card)
            addSubview(card)
            toolbar = card
        }
        toolbar?.isHidden = false
        positionToolbar()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func clearSelection() {
        region = .zero
        drag = nil
        if let toolbar {
            recorder.sounds.cancel()
            toolbar.removeFromSuperview()
            self.toolbar = nil
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func positionToolbar() {
        guard let toolbar, !toolbar.isHidden else { return }
        let size = toolbar.fittingSize
        let x = max(6, min(region.midX - size.width / 2, bounds.maxX - size.width - 6))
        let below = region.minY - size.height - 8
        let above = region.maxY + 8
        let y: CGFloat
        if below >= 6 { y = below }
        else if region.height < size.height + 16 && above + size.height <= bounds.maxY - 6 { y = above }
        else { y = max(6, min(region.minY + 8, bounds.maxY - size.height - 6)) }
        let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        if toolbar.frame != frame { toolbar.frame = frame }
    }

    override func layout() {
        super.layout()
        positionToolbar()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if !region.isEmpty { addCursorRect(region, cursor: .openHand) }
        if let toolbar, !toolbar.isHidden { addCursorRect(toolbar.frame, cursor: .arrow) }
    }

    private func confirm() {
        guard drag == nil, toolbar?.isHidden == false, !region.isEmpty else { return }
        finish?(region)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish?(nil)
        case 36, 76: confirm()
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        beganSelection?()
        window?.makeKey()
        window?.makeFirstResponder(self)
        anchor = convert(event.locationInWindow, from: nil)
        original = region
        var edges: Edges = []
        if !region.isEmpty, region.insetBy(dx: -6, dy: -6).contains(anchor) {
            if abs(anchor.x - region.minX) <= 6 { edges.insert(.left) }
            else if abs(anchor.x - region.maxX) <= 6 { edges.insert(.right) }
            if abs(anchor.y - region.minY) <= 6 { edges.insert(.bottom) }
            else if abs(anchor.y - region.maxY) <= 6 { edges.insert(.top) }
        }
        if !edges.isEmpty { drag = .resize(edges) }
        else if region.contains(anchor) { drag = .move }
        else { drag = .draw; region = .zero }
        toolbar?.isHidden = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .draw:
            region = CGRect(x: anchor.x, y: anchor.y, width: point.x - anchor.x, height: point.y - anchor.y)
                .standardized.intersection(bounds).integral
        case .move:
            region = ScreenshotGeometry.moved(original, by: CGPoint(x: point.x - anchor.x, y: point.y - anchor.y), in: bounds).integral
        case let .resize(edges):
            let left = edges.contains(.left) ? max(0, min(original.maxX - 2, point.x)) : original.minX
            let right = edges.contains(.right) ? min(bounds.maxX, max(original.minX + 2, point.x)) : original.maxX
            let bottom = edges.contains(.bottom) ? max(0, min(original.maxY - 2, point.y)) : original.minY
            let top = edges.contains(.top) ? min(bounds.maxY, max(original.minY + 2, point.y)) : original.maxY
            region = CGRect(x: left, y: bottom, width: right-left, height: top-bottom).integral
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        mouseDragged(with: event)
        drag = nil
        showSelection(region)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill(using: .copy)
        let mask = NSBezierPath(rect: bounds)
        mask.windingRule = .evenOdd
        mask.appendRect(region)
        NSColor.black.withAlphaComponent(0.42).setFill()
        mask.fill()
        if region.isEmpty {
            let hint = NSAttributedString(string: L10n.text("拖动选择录屏区域 · Esc 取消"),
                                          attributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 18)])
            hint.draw(at: CGPoint(x: bounds.midX - hint.size().width / 2, y: bounds.midY))
        } else {
            // A fully transparent hole in a borderless window passes clicks to the app below.
            NSColor.black.withAlphaComponent(0.02).setFill()
            region.fill()
            NSColor.systemBlue.setStroke()
            NSBezierPath.stroke(region.insetBy(dx: 0.5, dy: 0.5))
            let dimensions = NSAttributedString(string: "\(Int(region.width)) × \(Int(region.height)) pt",
                attributes: [.foregroundColor: NSColor.white, .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)])
            let size = dimensions.size()
            let label = CGRect(x: max(3, min(region.minX + 6, bounds.maxX - size.width - 13)),
                               y: max(3, min(region.maxY + 4, bounds.maxY - size.height - 7)),
                               width: size.width + 10, height: size.height + 4)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: label, xRadius: 4, yRadius: 4).fill()
            dimensions.draw(at: CGPoint(x: label.minX + 5, y: label.minY + 2))
            if drag == nil {
                NSColor.white.setFill()
                for x in [region.minX, region.midX, region.maxX] {
                    for y in [region.minY, region.midY, region.maxY] where x != region.midX || y != region.midY {
                        let dot = NSBezierPath(ovalIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                        dot.fill()
                        dot.stroke()
                    }
                }
            }
        }
    }
}
