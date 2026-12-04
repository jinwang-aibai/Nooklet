import AppKit
import ApplicationServices
import NookletCore
import SwiftUI

enum IslandDemo { case notification, audio, device, power }

@MainActor
final class IslandController {
    private enum NoticeSource { case system, device, power, demo }

    private struct Request {
        let sequence = UUID()
        var notice: IslandNotification
        let source: NoticeSource
        var preferredDisplay: UInt32?
    }

    private static let minimumNoticeDuration: Duration = .milliseconds(900)
    private var pending: [Request] = []
    private var current: Request?
    private var visibleSince = ContinuousClock.now
    private var noticeDeadline: ContinuousClock.Instant?
    private var menuIsBusy = false
    private var menuWatch: Timer?
    private var externalMenuOpen = false
    private let power = IslandPowerMonitor()
    private let presentation = IslandPresentation()
    private var windows: [UInt32: IslandWindow] = [:]
    private var metricSlots = IslandMetricSlots()
    private var displayMode: IslandDisplayMode = .all
    private var referenceNotchedWidth: CGFloat?
    private var menuBarRevealsIcons = false
    private var menuBarItems: [UInt32: [CGRect]] = [:]
    private var mediaTask: Task<Void, Never>?
    private var systemMediaTask: Task<Void, Never>?
    private var systemPlayback: IslandPlayback?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var meterTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var authorizationTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?
    private var deviceBatchTask: Task<Void, Never>?
    private let deviceMonitor = IslandDeviceMonitor()
    private var showsDeviceConnections = false
    private var pendingDevices: [IslandDeviceConnection] = []
    private var recentDevices: [(device: IslandDeviceConnection, shownAt: ContinuousClock.Instant)] = []
    private var expiryTask: Task<Void, Never>?
    private var audioDemoTask: Task<Void, Never>?
    private let bannerObserver = IslandBannerObserver()
    private var recentBanners: [String: ContinuousClock.Instant] = [:]
    private var visibleBanners: Set<String> = []
    private var mediaRevision = 0
    private var outsideClick: Any?
    var onOpen: (() -> Void)?
    var onDemoFinished: (() -> Void)?
    var samplingMetrics: Set<StatusMetric> { metricSlots.selected }

    func configure(_ preferences: DisplayPreferences) {
        metricSlots = preferences.islandMetrics
        displayMode = preferences.islandDisplayMode
        setMediaEnabled(preferences.islandShowsAudio)
        setMeterEnabled(preferences.islandShowsAudio && IslandOutputMeter.supported)
        setNotificationsEnabled(preferences.islandShowsNotifications)
        setDeviceConnectionsEnabled(preferences.islandShowsDeviceConnections)
        if preferences.islandShowsPower {
            power.start { [weak self] in self?.enqueue($0, source: .power) }
        } else {
            power.stop()
            discard(.power)
        }
        place()
    }

    func render(_ readings: [StatusMetric: MetricReading]) {
        let values = Dictionary(uniqueKeysWithValues: IslandMetricSlots.Side.allCases.compactMap { side in
            metricSlots[side].map { metric in (side, IslandMetricReading(metric: metric, reading: readings[metric])) }
        })
        if presentation.metrics != values { presentation.metrics = values }
    }

    func updateMenuBarPlacement(revealsIcons: Bool, items: [UInt32: [CGRect]], interacting: Bool = false) {
        guard menuBarRevealsIcons != revealsIcons || menuBarItems != items || menuIsBusy != interacting else { return }
        menuIsBusy = interacting
        menuBarRevealsIcons = revealsIcons
        menuBarItems = items
        resizeWindows()
        reconcileNotices()
    }

    func place() {
        let layouts = NSScreen.screens.compactMap { screen -> (UInt32, IslandLayout)? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let notch: ClosedRange<CGFloat>? = if let topLeft = screen.auxiliaryTopLeftArea, let topRight = screen.auxiliaryTopRightArea,
                !topLeft.isEmpty, !topRight.isEmpty, topLeft.maxX < topRight.minX {
                topLeft.maxX...topRight.minX
            } else { nil }
            let layout = IslandLayout(screen: screen.frame, notch: notch,
                                      menuInset: screen.frame.maxY - screen.visibleFrame.maxY,
                                      notchHeight: screen.safeAreaInsets.top, fallbackHeight: NSStatusBar.system.thickness)
            return (number.uint32Value, layout)
        }
        referenceNotchedWidth = layouts.compactMap { $0.1.notchedCompactWidth }.max()
        let visible = displayMode == .primary ? Array(layouts.prefix(1)) : layouts
        let active = Set(visible.map(\.0))
        for (display, layout) in visible {
            let content = IslandView(presentation: presentation, layout: layout, display: display,
                                     onHeader: { [weak self] in self?.toggleExpanded(on: display) },
                                     onDismissNotice: { [weak self] in self?.finishNotice() },
                                     onCollapse: { [weak self] in self?.setExpanded(nil) },
                                     onCommand: { [weak self] command in self?.perform(command) },
                                     onAuthorize: { [weak self] in self?.authorizePlayer() },
                                     onLyrics: { [weak self] in self?.toggleLyrics() })
            if let window = windows[display] {
                window.updateLayout(layout, content: content)
            } else {
                windows[display] = IslandWindow(layout: layout, content: content)
            }
        }
        for display in windows.keys.filter({ !active.contains($0) }) { windows.removeValue(forKey: display)?.close() }
        if let expanded = presentation.expandedDisplay, !active.contains(expanded) { setExpanded(nil) }
        resizeWindows()
        reconcileNotices()
    }

    func close() {
        pending.removeAll()
        trackExternalMenus(needed: false)
        power.stop()
        finishAudioDemo(notify: false)
        current = nil
        scheduleNotice(at: nil)
        presentation.notice = nil
        setMediaEnabled(false)
        setMeterEnabled(false)
        setNotificationsEnabled(false)
        setDeviceConnectionsEnabled(false)
        setExpanded(nil)
        for window in windows.values { window.close() }
        windows.removeAll()
    }

    private func resizeWindows(animated: Bool = true) {
        let animate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (display, window) in windows {
            let expanded = presentation.expandedDisplay == display && presentation.canExpandMedia
            let notice = presentation.notice.flatMap { $0.display == display ? $0 : nil }
            let width = notice?.width ?? (expanded ? 344 : idleWidth(for: window))
            let items = menuBarItems[display] ?? []
            let visible = !menuBarRevealsIcons && !window.layout.overlapsMenuBarItems(width: width, items: items)
            let extra = notice.map { $0.height - window.layout.headerHeight } ?? (expanded ? presentation.expandedContentHeight : 0)
            let coversMenu = window.visibleWidth > 0 && window.layout.overlapsMenuBarItems(width: window.visibleWidth, items: items)
            window.resize(width: width, extensionHeight: visible ? extra : 0,
                          visible: visible, animated: animate && !coversMenu)
        }
    }

    private func idleWidth(for window: IslandWindow) -> CGFloat {
        if presentation.canExpandMedia { return max(266, window.layout.notchedCompactWidth ?? 0) }
        return window.layout.compactWidth(hasMetrics: !metricSlots.selected.isEmpty, matching: referenceNotchedWidth)
    }

    func preview(_ demo: IslandDemo, on screen: NSScreen?) {
        switch demo {
        case .notification, .device, .power:
            finishAudioDemo(notify: false)
            let notice = if demo == .device {
                IslandNotification(id: "island-device-demo", title: IslandAirPodsModel.pro2.rawValue,
                                   body: L10n.text("已连接"), appearance: .airPods(.pro2))
            } else if demo == .power {
                IslandNotification(id: "power-demo", title: L10n.text("已接入电源"), body: "72% · 67 W",
                                   appearance: .power(connected: true, percent: 72))
            } else {
                IslandNotification(id: "island-demo", title: L10n.text("模拟通知"),
                                   body: L10n.text("微信、企业微信等应用的通知横幅可显示在此处。"))
            }
            enqueue(notice, source: .demo, preferredScreen: screen)
        case .audio:
            pending.removeAll { $0.source == .demo }
            if current?.source == .demo { current = nil }
            reconcileNotices()
            audioDemoTask?.cancel()
            presentation.isSimulatingAudio = true
            refreshLyrics()
            refreshArtwork()
            resizeWindows()
            audioDemoTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                self?.finishAudioDemo()
            }
        }
    }

    private func finishAudioDemo(notify: Bool = true) {
        guard presentation.isSimulatingAudio else { return }
        audioDemoTask?.cancel()
        audioDemoTask = nil
        presentation.isSimulatingAudio = false
        if !presentation.canExpandMedia { setExpanded(nil) }
        refreshLyrics()
        refreshArtwork()
        resizeWindows()
        if notify { onDemoFinished?() }
    }

    private func toggleExpanded(on display: UInt32) {
        guard presentation.canExpandMedia else { onOpen?(); return }
        setExpanded(presentation.expandedDisplay == display ? nil : display)
    }

    private func setExpanded(_ display: UInt32?) {
        guard presentation.expandedDisplay != display else { return }
        presentation.expandedDisplay = display
        reconcileNotices()
        presentation.commandFailed = false
        if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
        if display != nil {
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.setExpanded(nil) }
            }
        }
        refreshLyrics()
        refreshArtwork()
        resizeWindows()
    }

    private func setMediaEnabled(_ enabled: Bool) {
        guard enabled else {
            mediaTask?.cancel()
            mediaTask = nil
            systemMediaTask?.cancel()
            systemMediaTask = nil
            systemPlayback = nil
            commandTask?.cancel()
            commandTask = nil
            authorizationTask?.cancel()
            authorizationTask = nil
            presentation.controlling = false
            presentation.authorizing = false
            updateConnection(nil)
            updatePlayback(nil)
            return
        }
        guard mediaTask == nil else { return }
        observeSystemMedia()
        mediaTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.systemPlayback != nil {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                let revision = self?.mediaRevision
                let targets = IslandPlayer.allCases.compactMap { player in
                    player.running.map { IslandPlayerConnection(player: player, pid: $0.processIdentifier) }
                }
                let scan = await withTaskGroup(of: (IslandPlayback?, IslandPlayerConnection?).self) { group in
                    for target in targets {
                        group.addTask {
                            if let playing = IslandMediaBridge.playback(target.player, pid: target.pid) { return (playing, nil) }
                            let canConnect = IslandMediaBridge.permission(for: target.pid, prompt: false) != noErr
                                && target.mayExposeControls()
                            return (nil, canConnect ? target : nil)
                        }
                    }
                    var samples: [IslandPlayback] = []
                    var candidates: [IslandPlayerConnection] = []
                    for await (sample, candidate) in group {
                        if let sample { samples.append(sample) }
                        if let candidate { candidates.append(candidate) }
                    }
                    return (samples, targets.first(where: candidates.contains))
                }
                guard !Task.isCancelled else { return }
                if self?.mediaRevision == revision, self?.commandTask == nil, let self, self.systemPlayback == nil {
                    self.acceptPlayback(scan.0)
                    self.updateConnection(scan.1)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func observeSystemMedia() {
        guard IslandSystemMedia.available else { return }
        systemMediaTask = Task { [weak self] in
            while !Task.isCancelled {
                var buffer = Data()
                for await chunk in IslandSystemMedia.observe() {
                    guard !Task.isCancelled, let self else { return }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 10) {
                        if newline != buffer.startIndex {
                            self.acceptSystemPlayback(IslandSystemMedia.decodeUpdate(buffer[..<newline]))
                        }
                        buffer.removeSubrange(...newline)
                    }
                    if buffer.count > 262_144 { buffer.removeAll() }
                }
                guard !Task.isCancelled, let self else { return }
                self.acceptSystemPlayback(nil)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func acceptSystemPlayback(_ playback: IslandPlayback?) {
        let previous = systemPlayback
        systemPlayback = playback
        if let playback {
            updatePlayback(playback)
            updateConnection(nil)
        } else if let previous, presentation.playback?.source == previous.source {
            updatePlayback(nil)
        }
    }

    private func updateConnection(_ connection: IslandPlayerConnection?) {
        guard presentation.connection != connection else { return }
        presentation.connection = connection
        if !presentation.canExpandMedia { setExpanded(nil) }
        resizeWindows()
    }

    private func acceptPlayback(_ samples: [IslandPlayback]) {
        let current = presentation.playback
        let retained = samples.first { $0.identity == current?.identity }
        let playing = samples.filter(\.playing)
        let firstPlaying = IslandPlayer.allCases.lazy.compactMap { player in
            playing.first { $0.source == .automation(player) }
        }.first
        let chosen = if retained?.playing == true { retained } else { firstPlaying ?? retained }
        updatePlayback(chosen)
    }

    private func updatePlayback(_ playback: IslandPlayback?) {
        guard presentation.playback != playback else { return }
        let changedTrack = playback?.identity != presentation.playback?.identity
        let shapeChanged = (presentation.playback == nil) != (playback == nil)
            || playback?.supportsLyrics != presentation.playback?.supportsLyrics
        if changedTrack {
            presentation.commandFailed = false
            artworkTask?.cancel()
            artworkTask = nil
            presentation.artwork = nil
        }
        presentation.playback = playback
        if changedTrack { refreshArtwork() }
        if changedTrack || shapeChanged { refreshLyrics() }
        if !presentation.canExpandMedia { setExpanded(nil) }
        if shapeChanged { resizeWindows() }
    }

    private func authorizePlayer() {
        guard !presentation.isSimulatingAudio, let candidate = presentation.connection, authorizationTask == nil else { return }
        presentation.authorizing = true
        presentation.commandFailed = false
        authorizationTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                let permitted = IslandMediaBridge.permission(for: candidate.pid, prompt: true) == noErr
                return (permitted, permitted ? IslandMediaBridge.playback(candidate.player, pid: candidate.pid) : nil)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.authorizationTask = nil
            self.presentation.authorizing = false
            self.presentation.commandFailed = !result.0
            if let playback = result.1, self.systemPlayback == nil { self.updatePlayback(playback) }
            if result.0 { self.updateConnection(nil) }
        }
    }

    private func perform(_ command: IslandMediaCommand) {
        guard let playback = presentation.displayedPlayback, commandTask == nil else { return }
        mediaRevision += 1
        presentation.commandFailed = false
        presentation.controlling = true
        commandTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (Bool, IslandPlayback?) in
                switch playback.source {
                case .system:
                    return (IslandSystemMedia.perform(command, playback: playback), nil)
                case .automation(let player):
                    if IslandMediaBridge.perform(command, playback: playback) {
                        return (true, IslandMediaBridge.playback(player, pid: playback.pid))
                    }
                    return (false, nil)
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.mediaRevision += 1
            self.commandTask = nil
            self.presentation.controlling = false
            self.presentation.commandFailed = !result.0 && self.presentation.playback?.identity == playback.identity
            if let updated = result.1, self.systemPlayback == nil { self.updatePlayback(updated) }
            self.resizeWindows()
        }
    }

    private func toggleLyrics() {
        presentation.lyricsEnabled.toggle()
        refreshLyrics()
        resizeWindows()
    }

    private func refreshLyrics() {
        guard presentation.expandedDisplay != nil, presentation.showsLyrics, let playback = presentation.displayedPlayback else {
            lyricsTask?.cancel()
            lyricsTask = nil
            if !presentation.showsLyrics || presentation.lyrics == .loading { presentation.lyrics = nil }
            return
        }
        let identity = playback.identity
        guard presentation.lyricTrack != identity || presentation.lyrics == nil else { return }
        lyricsTask?.cancel()
        presentation.lyricTrack = identity
        presentation.lyrics = .loading
        lyricsTask = Task { [weak self] in
            let result: IslandLyricState
            do {
                if let lyrics = try await IslandLyricsService.fetch(playback) { result = .available(lyrics) }
                else { result = .missing }
            } catch { result = .failed }
            guard !Task.isCancelled, let self else { return }
            self.presentation.lyrics = result
            self.lyricsTask = nil
        }
    }

    private func refreshArtwork() {
        guard let playback = presentation.displayedPlayback, case .system = playback.source else {
            artworkTask?.cancel()
            artworkTask = nil
            return
        }
        guard presentation.artwork == nil, artworkTask == nil else { return }
        artworkTask = Task { [weak self] in
            // Some players announce a track before the system can return its artwork.
            for delay in [Duration.zero, .milliseconds(600), .seconds(1)] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                let image = await Task.detached(priority: .utility) { IslandSystemMedia.artwork(for: playback) }.value
                guard !Task.isCancelled, let self, self.presentation.displayedPlayback?.identity == playback.identity else { return }
                if let image {
                    self.presentation.artwork = image
                    break
                }
            }
            self?.artworkTask = nil
        }
    }

    private func setMeterEnabled(_ enabled: Bool) {
        guard enabled else {
            meterTask?.cancel()
            meterTask = nil
            updateLevel(0)
            return
        }
        guard meterTask == nil else { return }
        meterTask = Task { [weak self] in
            let meter = IslandOutputMeter()
            if await meter.start() {
                while !Task.isCancelled {
                    let showsLevel = self?.presentation.playback == nil && self?.presentation.isSimulatingAudio == false
                    let level = showsLevel ? await meter.level() : 0
                    if !Task.isCancelled { self?.updateLevel(level) }
                    try? await Task.sleep(for: .milliseconds(140))
                }
            }
            await meter.stop()
        }
    }

    private func updateLevel(_ level: Float) {
        // The largest bar is 28 points high. Subpixel changes need no SwiftUI update.
        let displayed = level > 0 ? max(1, (level * 32).rounded()) / 32 : 0
        guard displayed != presentation.level else { return }
        presentation.level = displayed
        if !presentation.canExpandMedia && !presentation.authorizing { setExpanded(nil) }
    }

    private func setNotificationsEnabled(_ enabled: Bool) {
        guard enabled else {
            bannerTask?.cancel()
            bannerTask = nil
            bannerObserver.stop()
            clearNotifications()
            return
        }
        guard bannerTask == nil else { return }
        bannerObserver.onBanner = { [weak self] in self?.acceptNewBanner($0) }
        bannerTask = Task { [weak self] in
            var lastTrust: Bool?
            while !Task.isCancelled {
                let trusted = AXIsProcessTrusted()
                if lastTrust != trusted {
                    NSLog("Island notifications: Accessibility %@", trusted ? "enabled" : "permission required")
                    lastTrust = trusted
                }
                if !trusted {
                    self?.bannerObserver.stop()
                    self?.clearNotifications()
                } else if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: IslandNotificationBanners.applicationID)
                    .first?.processIdentifier {
                    self?.bannerObserver.watch(pid)
                    let previews = await Task.detached(priority: .utility) { IslandNotificationBanners.read(from: pid) }.value
                    guard !Task.isCancelled else { return }
                    if let previews { self?.acceptBanners(previews) }
                } else {
                    self?.bannerObserver.stop()
                    self?.visibleBanners.removeAll()
                }
                try? await Task.sleep(for: .milliseconds(650))
            }
        }
    }

    func acceptBanners(_ banners: [IslandNotification]) {
        var seen = visibleBanners
        for banner in banners where seen.insert(banner.id).inserted {
            acceptNewBanner(banner)
        }
        visibleBanners = Set(banners.map(\.id))
    }

    private func acceptNewBanner(_ banner: IslandNotification) {
        let now = ContinuousClock.now
        recentBanners = recentBanners.filter { $0.value.duration(to: now) < .seconds(2) }
        guard !visibleBanners.contains(banner.id), recentBanners[banner.id] == nil else { return }
        recentBanners[banner.id] = now
        enqueue(banner, source: .system)
    }

    private func setDeviceConnectionsEnabled(_ enabled: Bool) {
        guard showsDeviceConnections != enabled else { return }
        showsDeviceConnections = enabled
        if enabled {
            deviceMonitor.start { [weak self] connection in self?.acceptDevice(connection) }
        } else {
            deviceMonitor.stop()
            deviceBatchTask?.cancel()
            deviceBatchTask = nil
            pendingDevices.removeAll()
            recentDevices.removeAll()
            discard(.device)
        }
    }

    private func acceptDevice(_ device: IslandDeviceConnection) {
        guard showsDeviceConnections else { return }
        let now = ContinuousClock.now
        recentDevices.removeAll { $0.shownAt.duration(to: now) > .seconds(3) }
        if let recent = recentDevices.firstIndex(where: { $0.device.matches(device) }) {
            let shown = recentDevices[recent].device
            let updated = shown.combined(with: device)
            if updated.notice != shown.notice {
                if let index = pending.firstIndex(where: { $0.source == .device && $0.notice.id == shown.notice.id }) {
                    pending[index].notice = updated.notice
                } else if current?.source == .device, current?.notice.id == shown.notice.id {
                    current?.notice = updated.notice
                    reconcileNotices()
                }
                recentDevices[recent].device = updated
            }
            return
        }
        if let duplicate = pendingDevices.firstIndex(where: { $0.matches(device) }) {
            pendingDevices[duplicate] = pendingDevices[duplicate].combined(with: device)
        } else {
            pendingDevices.append(device)
        }
        guard deviceBatchTask == nil else { return }
        deviceBatchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self else { return }
            let reports = self.pendingDevices.contains { $0.transport == .bluetooth }
                ? await Task.detached(priority: .utility) { IslandAccessoryDetails.connected() }.value : []
            guard !Task.isCancelled else { return }
            self.deviceBatchTask = nil
            let devices = self.pendingDevices
            self.pendingDevices.removeAll()
            for device in devices {
                let enriched = IslandAccessoryDetails.enrich(device, with: reports)
                self.recentDevices.append((device: enriched, shownAt: .now))
                self.enqueue(enriched.notice, source: .device)
            }
        }
    }

    private func enqueue(_ notice: IslandNotification, source: NoticeSource, preferredScreen: NSScreen? = nil) {
        let display = preferredScreen.flatMap { screen in windows.first { $0.value.layout.screen == screen.frame }?.key }
        pending.append(Request(notice: notice, source: source, preferredDisplay: display))
        reconcileNotices()
    }

    private func reconcileNotices() {
        trackExternalMenus(needed: current != nil || !pending.isEmpty)
        let busy = externalMenuOpen || menuIsBusy || menuBarRevealsIcons || presentation.expandedDisplay != nil
        // Keep the active window and its spring alive when the next event takes over.
        let previousDisplay = presentation.notice?.display
        if busy {
            if let current { pending.insert(current, at: 0) }
            current = nil
            hideNotice()
            return
        }
        let now = ContinuousClock.now
        if !pending.isEmpty, current == nil || now >= visibleSince + Self.minimumNoticeDuration {
            current = pending.removeFirst()
            visibleSince = now
        }
        guard var request = current else { hideNotice(); return }
        let preferred = [request.preferredDisplay, previousDisplay].compactMap { $0 }.first { windows[$0] != nil }
        guard let display = preferred ?? noticeTarget()?.key, let window = windows[display] else {
            pending.insert(request, at: 0)
            current = nil
            hideNotice()
            return
        }
        request.preferredDisplay = display
        current = request
        let layout = window.layout
        let available = layout.availableNoticeWidth(avoiding: menuBarItems[display] ?? [])
        guard available >= max(155, layout.notchedCompactWidth ?? 0) else {
            pending.insert(request, at: 0)
            current = nil
            hideNotice()
            return
        }
        let idle = idleWidth(for: window)
        let shown = presentation.notice
        if shown?.sequence != request.sequence || shown?.notice != request.notice || shown?.display != display ||
            shown?.layout != layout || shown?.availableWidth != available || shown?.idleWidth != idle {
            presentation.notice = IslandNoticeDisplay(display: display, sequence: request.sequence, notice: request.notice,
                                                       layout: layout, availableWidth: available, idleWidth: idle)
            resizeWindows()
        }
        let duration: Duration = pending.isEmpty ? .seconds(request.source == .system || request.source == .demo ? 8 : 5) : Self.minimumNoticeDuration
        scheduleNotice(at: visibleSince + duration)
    }

    private func scheduleNotice(at deadline: ContinuousClock.Instant?) {
        guard noticeDeadline != deadline else { return }
        expiryTask?.cancel()
        expiryTask = nil
        noticeDeadline = deadline
        guard let deadline else { return }
        expiryTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard let self, self.noticeDeadline == deadline else { return }
            self.noticeDeadline = nil
            if self.pending.isEmpty { self.finishNotice() } else { self.reconcileNotices() }
        }
    }

    private func hideNotice() {
        scheduleNotice(at: nil)
        if presentation.notice != nil {
            presentation.notice = nil
            resizeWindows()
        }
    }

    private func trackExternalMenus(needed: Bool) {
        guard needed else {
            menuWatch?.invalidate()
            menuWatch = nil
            externalMenuOpen = false
            return
        }
        guard menuWatch == nil else { return }
        externalMenuOpen = Self.hasOpenTopMenu()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let open = Self.hasOpenTopMenu()
                if open != self.externalMenuOpen {
                    self.externalMenuOpen = open
                    self.reconcileNotices()
                }
            }
        }
        menuWatch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func hasOpenTopMenu() -> Bool {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let bars = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let display = CGDisplayBounds(id.uint32Value)
            return CGRect(x: display.minX, y: display.minY, width: display.width,
                          height: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) + 4)
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
        return windows.contains { info in
            guard info[kCGWindowLayer as String] as? Int == level,
                  let values = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: values as CFDictionary) else { return false }
            return bars.contains { $0.intersects(rect) }
        }
    }

    private func clearNotifications() {
        visibleBanners.removeAll()
        recentBanners.removeAll()
        discard(.system)
    }

    private func discard(_ source: NoticeSource) {
        let count = pending.count
        pending.removeAll { $0.source == source }
        if current?.source == source { finishNotice() }
        else if pending.count != count { reconcileNotices() }
    }

    private func finishNotice() {
        let finishedDemo = current?.source == .demo
        current = nil
        reconcileNotices()
        if finishedDemo, current == nil, pending.isEmpty { onDemoFinished?() }
    }

    private func noticeTarget() -> (key: UInt32, value: IslandWindow)? {
        if let display = presentation.expandedDisplay, let window = windows[display] { return (display, window) }
        let cursor = NSEvent.mouseLocation
        return windows.first { $0.value.layout.screen.contains(cursor) }
            ?? windows.first { $0.value.layout.screen == NSScreen.screens.first?.frame }
            ?? windows.first
    }
}

@MainActor
final class IslandPresentation: ObservableObject {
    @Published var notice: IslandNoticeDisplay?
    @Published var metrics: [IslandMetricSlots.Side: IslandMetricReading] = [:]
    @Published var playback: IslandPlayback?
    @Published var level: Float = 0
    @Published var expandedDisplay: UInt32?
    @Published var controlling = false
    @Published var commandFailed = false
    @Published var connection: IslandPlayerConnection?
    @Published var authorizing = false
    @Published var isSimulatingAudio = false
    @Published var lyricsEnabled = false
    @Published var lyrics: IslandLyricState?
    @Published var artwork: CGImage?
    var lyricTrack: String?
    var displayedPlayback: IslandPlayback? { isSimulatingAudio ? nil : playback }
    var displayedLevel: Float { isSimulatingAudio ? 0.58 : level }
    var canExpandMedia: Bool { isSimulatingAudio || playback != nil || connection != nil || authorizing }
    var showsLyrics: Bool { lyricsEnabled && displayedPlayback?.supportsLyrics == true }
    var expandedContentHeight: CGFloat {
        guard displayedPlayback != nil else { return 54 }
        return showsLyrics ? 156 : 126
    }
}

enum IslandLyricState: Equatable {
    case loading, available(IslandLyrics), missing, failed
}

struct IslandMetricReading: Equatable {
    let metric: StatusMetric
    let value: String
    let fraction: Double?

    init(metric: StatusMetric, reading: MetricReading?) {
        self.metric = metric
        value = reading?.value ?? "—"
        fraction = switch metric {
        case .cpu, .memory, .battery: reading?.point.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        default: nil
        }
    }
}
