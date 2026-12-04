import AppKit
import NookletCore
import SwiftUI

extension GeneralPreferences {
    static var supportsLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }

    @MainActor var usesLiquidGlass: Bool {
        interfaceStyle == .liquidGlass && Self.supportsLiquidGlass
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    var appearance: NSAppearance? {
        switch theme {
        case .system, .custom: nil
        case .black: NSAppearance(named: .darkAqua)
        case .white: NSAppearance(named: .aqua)
        }
    }

    var accent: NSColor? { theme == .custom ? ToolboxAppearance.rgb(customColor) : nil }

    func tint(_ base: NSColor, amount: CGFloat) -> NSColor {
        guard let accent else { return base }
        return NSColor(name: nil) { appearance in
            var tinted = base
            appearance.performAsCurrentDrawingAppearance {
                tinted = base.blended(withFraction: amount, of: accent) ?? base
            }
            return tinted
        }
    }
}

enum ToolboxAppearance {
    static let window = NSColor.windowBackgroundColor
    static let card = NSColor.controlBackgroundColor
    static let raised = NSColor(name: nil) { appearance in
        isDark(appearance) ? .quaternarySystemFill : .windowBackgroundColor
    }
    static let ink = NSColor.labelColor
    static let secondary = NSColor.secondaryLabelColor
    static let rule = NSColor.separatorColor
    static let selection = NSColor.controlAccentColor.withAlphaComponent(0.16)
    static let blue = NSColor.controlAccentColor
    static let blueFill = NSColor.controlAccentColor
    static let green = adaptive("Green", light: 0x398E21, dark: 0x86CC63)
    static let orange = adaptive("Orange", light: 0xCC4E06, dark: 0xFF9858)
    static let amber = adaptive("Amber", light: 0xA96200, dark: 0xF1B657)
    static let teal = adaptive("Teal", light: 0x08786B, dark: 0x73D8C4)
    static let red = adaptive("Red", light: 0xAD293F, dark: 0xFFA3B0)
    static let violet = adaptive("Violet", light: 0x7F32DE, dark: 0xBC91FF)

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private static func adaptive(_ name: String, light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: NSColor.Name("Nooklet.\(name)")) { appearance in
            rgb(isDark(appearance) ? dark : light)
        }
    }
}

/// The controls stay in their original view hierarchy when the material changes.
@MainActor
final class ToolboxGlassBackground: NSView {
    private var effect: NSView?

    func configure(enabled: Bool, radius: CGFloat) {
        #if compiler(>=6.2)
        if #available(macOS 26, *), enabled {
            guard effect == nil else { return }
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.cornerRadius = radius
            wantsLayer = true
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            layer?.borderWidth = 0.5
            glass.setAccessibilityElement(false)
            pinShareView(glass, to: self)
            effect = glass
            return
        }
        #endif
        effect?.removeFromSuperview()
        effect = nil
        layer?.borderWidth = 0
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Behind-window blending gives clear glass a live, softened image of what is beneath the window.
@MainActor
final class ToolboxBackdrop: NSVisualEffectView {
    private let contrastWash = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        blendingMode = .behindWindow
        material = .hudWindow
        state = .active
        contrastWash.wantsLayer = true
        pinShareView(contrastWash, to: self)
        updateContrast()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateContrast()
    }

    private func updateContrast() {
        // Keep the blur at full strength so small text in a window behind us dissolves.
        let dark = ToolboxAppearance.isDark(effectiveAppearance)
        let wash = dark ? NSColor.black.withAlphaComponent(0.40) : NSColor.white.withAlphaComponent(0.20)
        contrastWash.layer?.backgroundColor = wash.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct PopoverBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> ToolboxBackdrop { ToolboxBackdrop() }
    func updateNSView(_ view: ToolboxBackdrop, context: Context) {}
}

private enum ToolboxGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var toolboxGlassEnabled: Bool {
        get { self[ToolboxGlassKey.self] }
        set { self[ToolboxGlassKey.self] = newValue }
    }
}

private struct ToolboxCardBackground: View {
    @Environment(\.toolboxGlassEnabled) private var glass
    @Environment(\.displayScale) private var scale
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: glass ? radius * 1.3 : radius)
        #if compiler(>=6.2)
        if #available(macOS 26, *), glass {
            Color.clear.glassEffect(.clear, in: shape)
                .overlay {
                    let rim = LinearGradient(colors: [.white.opacity(0.46), .white.opacity(0.10), .white.opacity(0.25)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
                    shape.strokeBorder(rim, lineWidth: 1 / scale)
                }
        } else {
            classic(shape)
        }
        #else
        classic(shape)
        #endif
    }

    private func classic(_ shape: RoundedRectangle) -> some View {
        shape.fill(Color(nsColor: ToolboxAppearance.card))
            .overlay { shape.strokeBorder(Color(nsColor: ToolboxAppearance.rule)) }
    }
}

extension View {
    func toolboxPopoverAppearance(_ general: GeneralPreferences, reduceTransparency: Bool) -> some View {
        let glass = general.usesLiquidGlass && !reduceTransparency
        return environment(\.toolboxGlassEnabled, glass)
            .background {
                if glass {
                    PopoverBackdrop()
                } else {
                    Color(nsColor: general.tint(ToolboxAppearance.window, amount: 0.045))
                }
            }
    }

    @ViewBuilder
    func toolboxGlass(enabled: Bool, radius: CGFloat) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), enabled {
            glassEffect(.clear, in: RoundedRectangle(cornerRadius: radius))
        } else {
            self
        }
        #else
        self
        #endif
    }

    func toolboxCard(radius: CGFloat = 11) -> some View {
        background {
            ToolboxCardBackground(radius: radius).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct ToolIconButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.13 : hovered ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}
