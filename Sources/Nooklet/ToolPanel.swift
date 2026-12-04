import AppKit
import SwiftUI

@MainActor
private final class PanelMaterial: ObservableObject {
    @Published var glass = false
}

private struct PanelContent<Content: View>: View {
    @ObservedObject var material: PanelMaterial
    let content: Content

    var body: some View { content.environment(\.toolboxGlassEnabled, material.glass) }
}

@MainActor
class ToolPanel: NSViewController {
    private let heading: String
    private let detail: String
    private let glassHeader = ToolboxGlassBackground()
    private let divider = NSBox()
    private let material = PanelMaterial()
    private let surfaces = NSHashTable<LANSurface>.weakObjects()
    var usesLiquidGlass = false {
        didSet {
            guard usesLiquidGlass != oldValue else { return }
            material.glass = usesLiquidGlass
            for surface in surfaces.allObjects { surface.setGlass(usesLiquidGlass) }
            glassHeader.configure(enabled: usesLiquidGlass, radius: 13)
            divider.isHidden = usesLiquidGlass
        }
    }

    init(heading: String, detail: String) {
        self.heading = heading
        self.detail = detail
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let container = NSView()
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 23, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.toolTip = heading
        title.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        let subtitle = NSTextField(wrappingLabelWithString: detail)
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize: 12)
        let titles = makeStack(detail.isEmpty ? [title] : [title, subtitle], spacing: 3)
        let icon = shareIcon(symbol, size: 21, color: ToolboxAppearance.blue)
        icon.setAccessibilityElement(false)
        let mark = shareSurface(icon, inset: 9, radius: 11, tint: .accent)
        let header = NSView()
        for child in [mark, titles] {
            child.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(child)
        }
        title.setContentCompressionResistancePriority(.required, for: .vertical)
        titles.setHuggingPriority(.required, for: .vertical)
        let compactHeight = header.heightAnchor.constraint(equalTo: mark.heightAnchor)
        compactHeight.priority = .defaultHigh
        divider.boxType = .separator
        let body = makeBody()
        for child in [glassHeader, header, divider, body] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
        }
        NSLayoutConstraint.activate([
            glassHeader.topAnchor.constraint(equalTo: header.topAnchor, constant: -7),
            glassHeader.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: 7),
            glassHeader.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: -10),
            glassHeader.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: 10),
            header.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
            mark.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            mark.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titles.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 12),
            titles.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            titles.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.heightAnchor.constraint(greaterThanOrEqualTo: mark.heightAnchor),
            header.heightAnchor.constraint(greaterThanOrEqualTo: titles.heightAnchor),
            compactHeight,
            title.widthAnchor.constraint(lessThanOrEqualTo: titles.widthAnchor),
            divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            divider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            body.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 16),
            body.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
        ])
        if !detail.isEmpty {
            subtitle.widthAnchor.constraint(equalTo: titles.widthAnchor).isActive = true
            subtitle.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        view = container
    }

    var symbol = "square.grid.2x2"

    func hostPanel<Content: View>(_ content: Content) -> NSView {
        let host = NSHostingView(rootView: PanelContent(material: material, content: content))
        host.sizingOptions = []
        return host
    }

    func makeSurface(radius: CGFloat, tint: LANSurface.Tint) -> LANSurface {
        let surface = LANSurface(radius: radius, tint: tint)
        surface.setGlass(usesLiquidGlass)
        surfaces.add(surface)
        return surface
    }

    func shareSurface(_ child: NSView, inset: CGFloat, radius: CGFloat, tint: LANSurface.Tint) -> NSView {
        let surface = makeSurface(radius: radius, tint: tint)
        pinShareView(child, to: surface, horizontal: inset, vertical: inset)
        return surface
    }

    func makeBody() -> NSView { NSView() }
    func setVisible(_ visible: Bool) {}
    func endUse() { setVisible(false) }
}

@MainActor
func makeStack(_ views: [NSView], axis: NSUserInterfaceLayoutOrientation = .vertical, spacing: CGFloat = 12) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = axis
    stack.alignment = axis == .vertical ? .leading : .centerY
    stack.spacing = spacing
    return stack
}

@MainActor
func topAligned(_ stack: NSStackView) -> NSView {
    let container = NSView()
    stack.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: container.topAnchor),
        stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
    ])
    return container
}

@MainActor
func listScrollView(_ table: NSTableView) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.borderType = .noBorder
    scroll.drawsBackground = false
    table.backgroundColor = .clear
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = table
    return scroll
}

@MainActor
func listLabel(_ title: String, alignment: NSTextAlignment = .left, monospaced: Bool = false) -> NSTextField {
    let label = NSTextField(labelWithString: title)
    label.textColor = ToolboxAppearance.ink
    label.alignment = alignment
    label.lineBreakMode = .byTruncatingMiddle
    if monospaced { label.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
    return label
}
