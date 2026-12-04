import AppKit
import NookletCore
import SwiftUI

/// Geometry and content for the alert currently occupying one island.
struct IslandNoticeDisplay {
    let sequence: UUID
    let display: UInt32
    let notice: IslandNotification
    let layout: IslandLayout
    let availableWidth: CGFloat
    let idleWidth: CGFloat
    let width: CGFloat
    let compact: Bool
    let appIcon: NSImage?
    let title: String
    private(set) var height: CGFloat = 0

    @MainActor init(display: UInt32, sequence: UUID, notice: IslandNotification, layout: IslandLayout, availableWidth: CGFloat, idleWidth: CGFloat) {
        self.sequence = sequence
        self.display = display
        self.notice = notice
        self.layout = layout
        self.availableWidth = availableWidth
        self.idleWidth = idleWidth
        if let app = notice.application {
            appIcon = NSWorkspace.shared.runningApplications.first { $0.localizedName?.localizedCaseInsensitiveCompare(app) == .orderedSame }?.icon
        } else {
            appIcon = nil
        }
        // Size both sides independently on unobstructed screens, symmetrically around a camera housing.
        var label = notice.title
        if case .airPods(let model) = notice.appearance, !label.localizedCaseInsensitiveContains(model.rawValue) {
            label += " · " + model.rawValue
        }
        title = label
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let leading = ceil((label as NSString).size(withAttributes: [.font: font]).width) + 24
        let ringWidth: CGFloat = if case .power = notice.appearance { 20 } else { 0 }
        let trailing = ceil((notice.body as NSString).size(withAttributes: [.font: font]).width) + ringWidth
        let required = (layout.notch == nil ? leading + trailing + 18 : 2 * max(leading, trailing) + layout.notchWidth + 8) + 32
        compact = notice.appearance != .notification && !notice.body.contains("\n") && required <= min(availableWidth, 350 + layout.notchWidth)
        let preferred = compact ? max(required, idleWidth + 28) : max(316, idleWidth + 42)
        width = min(preferred, availableWidth)
        if compact {
            height = max(34, layout.headerHeight + 4)
        } else {
            let content = IslandNoticeContent(item: self, onDismiss: {})
            let size = NSHostingController(rootView: content).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
            height = min(layout.screen.height, max(layout.headerHeight, ceil(size.height)))
        }
    }
}

struct IslandNoticeContent: View {
    let item: IslandNoticeDisplay
    let onDismiss: () -> Void
    private var notice: IslandNotification { item.notice }

    private var tint: Color {
        switch notice.appearance {
        case .notification: .cyan
        case .power(let connected, _): connected ? .green : .yellow
        case .airPods, .appleDevice: .white
        default: .mint
        }
    }

    private var symbol: String {
        if case .airPods(let model) = notice.appearance,
           NSImage(systemSymbolName: model.symbol, accessibilityDescription: nil) == nil { return model.fallbackSymbol }
        if notice.appearance == .bluetooth {
            if notice.title.localizedCaseInsensitiveContains("mouse") || notice.title.contains("鼠标") { return "computermouse" }
            if notice.title.localizedCaseInsensitiveContains("keyboard") || notice.title.contains("键盘") { return "keyboard" }
        }
        return notice.appearance.symbol
    }

    var body: some View {
        Button(action: onDismiss) {
            Group {
                if item.compact { compactRow } else { details }
            }
            .frame(width: item.width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityLabel([notice.application, item.title, notice.body].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(L10n.text("关闭通知预览"))
    }

    private var compactRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(item.title)
            }
            .frame(maxWidth: item.layout.notch == nil ? nil : .infinity, alignment: .leading)
            if item.layout.notch != nil {
                Color.clear.frame(width: item.layout.notchWidth + 8)
            } else {
                Spacer(minLength: 10)
            }
            HStack(spacing: 6) {
                if case .power(_, let percent) = notice.appearance {
                    ZStack {
                        Circle().stroke(tint.opacity(0.28), lineWidth: 2)
                        Circle().trim(from: 0, to: CGFloat(percent) / 100)
                            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                    }
                    .frame(width: 12, height: 12)
                }
                Text(notice.body).monospacedDigit()
            }
            .foregroundStyle(tint)
            .frame(maxWidth: item.layout.notch == nil ? nil : .infinity, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: item.height)
    }

    private var details: some View {
        HStack(alignment: .center, spacing: 11) {
            if let icon = item.appIcon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 29, height: 29)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .symbolRenderingMode(.hierarchical).foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.14), in: Circle())
            }
            VStack(alignment: .leading, spacing: 3) {
                if let app = notice.application, app != notice.title {
                    Text(app).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(notice.appearance == .notification ? 2 : nil)
                if !notice.body.isEmpty {
                    Text(notice.body).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(notice.appearance == .notification ? 4 : nil)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, item.layout.notch == nil ? 11 : item.layout.headerHeight + 3)
        .padding(.bottom, 12)
    }
}
