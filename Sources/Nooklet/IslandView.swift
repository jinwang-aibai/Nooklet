import AppKit
import NookletCore
import SwiftUI

@MainActor
struct IslandView: View {
    @ObservedObject var presentation: IslandPresentation
    let layout: IslandLayout
    let display: UInt32
    var onHeader: () -> Void
    var onDismissNotice: () -> Void
    var onCollapse: () -> Void
    var onCommand: (IslandMediaCommand) -> Void
    var onAuthorize: () -> Void
    var onLyrics: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let headerInset: CGFloat = 3

    private var expanded: Bool { presentation.expandedDisplay == display }
    private var compactPlayback: IslandPlayback? { expanded ? nil : presentation.displayedPlayback }
    private var glowing: Bool { presentation.displayedPlayback?.playing ?? (presentation.displayedLevel > 0) }
    private var showsMetrics: Bool { !presentation.canExpandMedia && !glowing }
    private var headerTitle: String {
        if presentation.isSimulatingAudio { return L10n.text("模拟音频") }
        if let playback = presentation.displayedPlayback { return playback.title }
        if let connection = presentation.connection { return connection.player.title }
        if glowing { return L10n.text("系统声音") }
        let metrics = IslandMetricSlots.Side.allCases.compactMap { presentation.metrics[$0] }
        return metrics.isEmpty ? L10n.text("灵动岛") : metrics.map { "\($0.metric.title) \($0.value)" }.joined(separator: " · ")
    }

    var body: some View {
        let notice = presentation.notice.flatMap { $0.display == display ? $0 : nil }
        let radius: CGFloat = expanded || notice != nil ? 20 : 15
        let outline = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: radius,
                                             bottomTrailingRadius: radius, topTrailingRadius: 0)
        ZStack(alignment: .top) {
            if let notice {
                IslandNoticeContent(item: notice, onDismiss: onDismissNotice)
                    .id(notice.sequence)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -6)),
                        removal: .opacity.combined(with: .offset(y: 5))))
            } else {
                statusContent.transition(.opacity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background(.black)
        .clipShape(outline)
        .animation(.easeOut(duration: reduceMotion ? 0.12 : 0.22), value: notice?.sequence)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 0.95), value: expanded)
        .animation(.easeOut(duration: 0.16), value: presentation.displayedPlayback?.identity)
        .animation(.easeOut(duration: 0.16), value: glowing)
        .onExitCommand(perform: onCollapse)
    }

    private var statusContent: some View {
        VStack(spacing: 0) {
            header
            if expanded, let playback = presentation.displayedPlayback {
                IslandPlayerControls(playback: playback, artwork: presentation.artwork, controlling: presentation.controlling,
                                     commandFailed: presentation.commandFailed, showsLyrics: presentation.showsLyrics,
                                     lyrics: presentation.lyrics, onCommand: onCommand, onLyrics: onLyrics)
                    .frame(height: presentation.expandedContentHeight)
                    .transition(contentTransition)
            } else if expanded, presentation.canExpandMedia {
                systemSoundCard
                    .frame(height: presentation.expandedContentHeight)
                    .transition(contentTransition)
            }
        }
    }

    private var header: some View {
        Button(action: onHeader) {
            if showsMetrics {
                HStack(spacing: 0) {
                    metricBadge(.left).frame(width: IslandLayout.metricSideWidth - headerInset)
                    Spacer(minLength: 0)
                    metricBadge(.right).frame(width: IslandLayout.metricSideWidth - headerInset)
                }
                .padding(.horizontal, headerInset)
                .frame(height: layout.headerHeight)
                .contentShape(Rectangle())
            } else if layout.notchWidth > 0 {
                HStack(spacing: 0) {
                    leadingMark.frame(maxWidth: .infinity)
                    Color.clear.frame(width: layout.notchWidth).accessibilityHidden(true)
                    trailingMark.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, headerInset)
                .frame(height: layout.headerHeight)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 9) {
                    leadingMark
                    if let playback = presentation.displayedPlayback {
                        Text(expanded ? playback.applicationName : playback.title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    } else if let connection = presentation.connection, !presentation.isSimulatingAudio {
                        Text(connection.player.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    }
                    if presentation.canExpandMedia {
                        Spacer(minLength: 2)
                        trailingMark
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: layout.headerHeight)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(headerTitle)
        .accessibilityHint(!presentation.canExpandMedia ? L10n.text("打开灵动岛设置")
            : L10n.text(expanded ? "收起播放器" : "展开播放器"))
    }

    @ViewBuilder private var leadingMark: some View {
        if let playback = compactPlayback {
            if let artwork = presentation.artwork {
                IslandArtwork(image: artwork, size: 18)
            } else {
                Image(systemName: playback.artist?.isEmpty == false ? "music.note" : "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.mint)
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
        } else if glowing {
            IslandPlayingIndicator(level: presentation.displayedPlayback == nil ? presentation.displayedLevel : 0)
        } else if layout.notchWidth > 0 {
            Color.clear.accessibilityHidden(true)
        }
    }

    @ViewBuilder private var trailingMark: some View {
        if let playback = compactPlayback {
            IslandPlayingIndicator(level: 0, animated: playback.playing)
                .opacity(playback.playing ? 1 : 0.45)
        } else if presentation.canExpandMedia {
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.56))
        }
    }

    @ViewBuilder private func metricBadge(_ side: IslandMetricSlots.Side) -> some View {
        if let reading = presentation.metrics[side] {
            metricRing(reading)
                .help("\(reading.metric.title) \(reading.value)")
                .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: 19, height: 19).accessibilityHidden(true)
        }
    }

    private func metricRing(_ reading: IslandMetricReading) -> some View {
        let tint = Color(nsColor: reading.metric.color)
        return ZStack {
            Circle().strokeBorder(tint.opacity(0.24), lineWidth: 1.5)
            if let fraction = reading.fraction {
                Circle().trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1)
                Text("\(Int((fraction * 100).rounded()))")
                    .font(.system(size: 8, weight: .semibold)).monospacedDigit()
                    .minimumScaleFactor(0.7).lineLimit(1).padding(.horizontal, 2)
            } else {
                Image(systemName: reading.metric.symbol).font(.system(size: 8, weight: .semibold)).foregroundStyle(tint)
            }
        }
        .frame(width: 19, height: 19)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: reading.fraction)
    }

    private var systemSoundCard: some View {
        HStack(spacing: 10) {
            if presentation.isSimulatingAudio {
                IslandPlayingIndicator(level: presentation.displayedLevel, scale: 2)
                    .accessibilityLabel(L10n.text("模拟音频"))
            } else {
                if let connection = presentation.connection {
                    Button(L10n.text("授权 %@ 控制", connection.player.title), action: onAuthorize)
                        .controlSize(.small).disabled(presentation.authorizing)
                }
                if presentation.authorizing { ProgressView().controlSize(.small) }
                if presentation.commandFailed {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow)
                        .accessibilityLabel(L10n.text("播放器没有接受操作"))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 15)
        .padding(.bottom, 8)
    }

    private var contentTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -7))
    }
}

private struct IslandPlayingIndicator: View {
    let level: Float
    var scale: CGFloat = 1
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = animated && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !moving)) { context in
            let time = moving ? context.date.timeIntervalSinceReferenceDate : 0
            let barWidth = 1.6 * scale
            let strength = level > 0 ? max(0.2, Double(level)) : 0.65
            Path { path in
                for index in 0..<5 {
                    let wave = abs(sin(time * 6 + Double(index) * 1.13))
                    let height = (2.5 + 10 * wave * strength) * scale
                    let rect = CGRect(x: 1.3 * scale + CGFloat(index) * 2 * barWidth,
                                      y: (14 * scale - height) / 2, width: barWidth, height: height)
                    path.addRoundedRect(in: rect, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
                }
            }
            .fill(.mint)
            .frame(width: 17 * scale, height: 14 * scale)
            .accessibilityHidden(true)
        }
    }
}

private struct IslandArtwork: View {
    let image: CGImage
    let size: CGFloat

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable().scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.21))
            .accessibilityHidden(true)
    }
}

@MainActor
private struct IslandPlayerControls: View {
    let playback: IslandPlayback
    let artwork: CGImage?
    let controlling: Bool
    let commandFailed: Bool
    let showsLyrics: Bool
    let lyrics: IslandLyricState?
    var onCommand: (IslandMediaCommand) -> Void
    var onLyrics: () -> Void
    @State private var draft: TimeInterval?
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if let artwork {
                    IslandArtwork(image: artwork, size: 34)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(playback.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text([playback.artist, playback.applicationName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if commandFailed {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow)
                        .accessibilityLabel(L10n.text("播放器没有接受操作"))
                        .help(L10n.text("播放器没有接受操作"))
                }
                if playback.supportsLyrics {
                    Button(action: onLyrics) {
                        Image(systemName: showsLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .foregroundStyle(showsLyrics ? .mint : .white.opacity(0.72))
                            .frame(width: 28, height: 26)
                    }
                    .buttonStyle(ToolIconButton())
                    .accessibilityLabel(L10n.text(showsLyrics ? "隐藏歌词" : "显示歌词"))
                    .help(L10n.text(showsLyrics ? "隐藏歌词" : "在线匹配当前歌曲歌词"))
                }
            }
            if showsLyrics {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    let position = draft ?? playback.position(at: context.date)
                    Text(lyric(at: position)).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.mint.opacity(0.9)).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
                }
            }
            HStack(spacing: 15) {
                Spacer(minLength: 0)
                if playback.commands.contains(.previous) { button("backward.fill", title: "上一首", command: .previous) }
                if IslandMediaCommand.togglePlay.transport(for: playback) != nil {
                    button(playback.playing ? "pause.fill" : "play.fill", title: playback.playing ? "暂停" : "播放", command: .togglePlay)
                }
                if playback.commands.contains(.next) { button("forward.fill", title: "下一首", command: .next) }
                Spacer(minLength: 0)
            }
            if let duration = playback.duration, playback.elapsed != nil {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    let progress = min(draft ?? playback.position(at: context.date), duration)
                    HStack(spacing: 7) {
                        Text(time(progress)).frame(minWidth: 34, alignment: .leading)
                        if playback.commands.contains(.seek) {
                            IslandScrubber(position: progress, duration: duration, enabled: !controlling) { position, commit in
                                dragging = !commit
                                draft = position
                                if commit { onCommand(.seek(position)) }
                            }
                            .frame(height: 17)
                        } else {
                            ProgressView(value: progress, total: duration)
                                .accessibilityLabel(L10n.text("播放进度"))
                        }
                        Text(time(duration)).frame(minWidth: 34, alignment: .trailing)
                    }
                    .font(.system(size: 10, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.72))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .onChange(of: playback.identity) { _, _ in draft = nil; dragging = false }
        .onChange(of: controlling) { _, busy in if !busy, !dragging { draft = nil } }
    }

    private func lyric(at position: TimeInterval) -> String {
        switch lyrics {
        case .available(let lyrics): lyrics.line(at: position) ?? ""
        case .missing: L10n.text("未找到同步歌词")
        case .failed: L10n.text("歌词暂时无法载入")
        case .loading, nil: L10n.text("正在匹配歌词…")
        }
    }

    private func button(_ symbol: String, title: String, command: IslandMediaCommand) -> some View {
        Button { onCommand(command) } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 24)
        }
        .buttonStyle(ToolIconButton())
        .accessibilityLabel(L10n.text(title))
        .disabled(controlling || dragging)
    }

    private func time(_ seconds: TimeInterval) -> String {
        let count = Int(min(max(0, seconds), 86_400 * 999))
        let remainder = String(format: "%02d", count % 60)
        if count >= 3_600 { return "\(count / 3_600):\(String(format: "%02d", count / 60 % 60)):\(remainder)" }
        return "\(count / 60):\(remainder)"
    }
}

@MainActor
private struct IslandScrubber: NSViewRepresentable {
    let position: TimeInterval
    let duration: TimeInterval
    let enabled: Bool
    var onChange: (TimeInterval, Bool) -> Void

    func makeNSView(context: Context) -> Knob {
        let knob = Knob()
        knob.isContinuous = true
        knob.controlSize = .small
        knob.setAccessibilityLabel(L10n.text("播放进度"))
        knob.target = knob
        knob.action = #selector(Knob.adjust)
        return knob
    }

    func updateNSView(_ knob: Knob, context: Context) {
        knob.onChange = onChange
        guard !knob.tracking else { return }
        knob.maxValue = duration
        knob.doubleValue = position
        knob.isEnabled = enabled
    }

    final class Knob: NSSlider {
        private(set) var tracking = false
        var onChange: ((TimeInterval, Bool) -> Void)?

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            tracking = true
            super.mouseDown(with: event)
            tracking = false
            onChange?(doubleValue, true)
        }

        @objc func adjust() { onChange?(doubleValue, !tracking) }
    }
}
