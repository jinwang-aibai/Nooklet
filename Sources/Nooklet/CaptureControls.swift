import SwiftUI

struct CaptureGlyph: View {
    let symbol: String
    var tint: Color = Color(nsColor: ToolboxAppearance.blue)
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .frame(width: 35, height: 35)
            .foregroundStyle(tint)
            .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

struct ShortcutKeys: View {
    let shortcut: ScreenshotShortcut
    var listening = false
    var body: some View {
        HStack(spacing: 3) {
            if listening {
                Text(L10n.text("请按快捷键…")).foregroundStyle(Color.accentColor)
            } else {
                let modifiers = shortcut.label.dropLast(shortcut.keyLabel.count).map(String.init)
                ForEach(modifiers + [shortcut.keyLabel], id: \.self) { key in
                    Text(verbatim: key)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .padding(.horizontal, 4).frame(minWidth: 21, minHeight: 23)
                        .background(Color(nsColor: ToolboxAppearance.raised), in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: ToolboxAppearance.rule)) }
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(listening ? L10n.text("请按快捷键…") : shortcut.label)
    }
}

struct CaptureOptionRow<Controls: View>: View {
    let name: String
    let symbol: String
    @ViewBuilder var controls: Controls
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(name).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            controls
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(minHeight: 39)
    }
}
