@preconcurrency import ApplicationServices
import Foundation
import NookletCore

struct IslandNotification: Equatable, Sendable {
    enum Appearance: Equatable, Sendable {
        case notification, headphones, speaker, bluetooth, usb, usbC, thunderbolt, devices
        case airPods(IslandAirPodsModel)
        case appleDevice(symbol: String), power(connected: Bool, percent: Int)

        var symbol: String {
            switch self {
            case .notification: "bell.fill"
            case .headphones: "headphones"
            case .speaker: "speaker.wave.2.fill"
            case .bluetooth: "dot.radiowaves.left.and.right"
            case .usb: "cable.connector"
            case .usbC: "cable.connector.horizontal"
            case .thunderbolt: "bolt.fill"
            case .devices: "point.3.connected.trianglepath.dotted"
            case .airPods(let model): model.symbol
            case .appleDevice(let symbol): symbol
            case .power(let connected, _): connected ? "powerplug.fill" : "battery.75percent"
            }
        }
    }

    let id: String
    let title: String
    let body: String
    var appearance: Appearance = .notification
    var application: String?
}

enum IslandNotificationBanners {
    static let applicationID = "com.apple.notificationcenterui"

    static func read(from pid: pid_t) -> [IslandNotification]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var previews: [IslandNotification] = []
        let deadline = ContinuousClock.now + .milliseconds(400)
        // The Notification Center history also contains banner elements. Only visit live overlays.
        let dialogs = windows.filter { value($0, kAXSubroleAttribute) as? String == "AXSystemDialog" }
        var queue = Array((dialogs + windows.filter { !dialogs.contains($0) }).prefix(24))
        var index = 0
        while index < queue.count, index < 96, ContinuousClock.now < deadline {
            let element = queue[index]
            index += 1
            let role = value(element, kAXSubroleAttribute) as? String ?? ""
            if role == "AXNotificationCenter" || role.localizedCaseInsensitiveContains("widget") { continue }
            switch role {
            case "AXNotificationCenterBanner", "AXNotificationCenterAlert", "AXNotificationCenterBannerWindow", "AXNotificationCenterNotification":
                if let preview = preview(from: element) { previews.append(preview) }
            case "AXNotificationCenterBannerStack", "AXNotificationCenterAlertStack":
                // Some versions expose full banner groups; others put their fields directly in the stack.
                var items = children(element)
                var found = false
                var i = 0
                while i < items.count, i < 64, ContinuousClock.now < deadline {
                    let child = items[i]
                    i += 1
                    let subrole = value(child, kAXSubroleAttribute) as? String
                    if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
                        if let notice = preview(from: child) { previews.append(notice); found = true }
                    } else if items.count < 64 { items += children(child).prefix(64 - items.count) }
                }
                if !found, let preview = preview(from: element) { previews.append(preview) }
            default:
                if queue.count < 96 { queue += children(element).prefix(96 - queue.count) }
            }
        }
        return previews
    }

    static func liveBanner(_ element: AXUIElement) -> IslandNotification? {
        guard let role = value(element, kAXSubroleAttribute) as? String,
              role == "AXNotificationCenterBanner" || role == "AXNotificationCenterAlert" else { return nil }
        return preview(from: element)
    }

    private static func preview(from banner: AXUIElement) -> IslandNotification? {
        var fields: [String: String] = [:]
        var labels: [String] = []
        var queue = Array(children(banner).prefix(48))
        var index = 0
        while index < queue.count {
            let element = queue[index]
            index += 1
            let role = value(element, kAXRoleAttribute) as? String
            if role == kAXButtonRole { continue }
            let identifier = (value(element, kAXIdentifierAttribute) as? String)?.lowercased() ?? ""
            if role == kAXStaticTextRole || ["title", "subtitle", "body", "appname", "header"].contains(identifier) {
                if let label = text(value(element, kAXValueAttribute)) ?? text(value(element, kAXTitleAttribute))
                    ?? text(value(element, kAXDescriptionAttribute)) {
                    fields[identifier] = label
                    if !labels.contains(label) { labels.append(label) }
                }
            } else if queue.count < 48 { queue += children(element).prefix(48 - queue.count) }
        }
        let summary = text(value(banner, kAXDescriptionAttribute))
        guard let title = fields["title"] ?? text(value(banner, kAXTitleAttribute)) ?? labels.first ?? summary else { return nil }
        let body = [fields["subtitle"], fields["body"]].compactMap { $0 }.joined(separator: "\n")
        let detail = body.isEmpty ? labels.filter { $0 != title && $0 != fields["appname"] && $0 != fields["header"] }.joined(separator: "\n") : body
        let id = [text(value(banner, kAXIdentifierAttribute)), fields["appname"] ?? fields["header"], title, detail].compactMap { $0 }.joined(separator: "\n")
        return IslandNotification(id: id, title: title, body: detail, application: fields["appname"] ?? fields["header"])
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func text(_ value: CFTypeRef?) -> String? {
        guard let value = value as? String else { return nil }
        let cleaned = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return cleaned.isEmpty ? nil : String(cleaned.prefix(280))
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }
}

/// Capture short-lived layout events as well as the periodic snapshot of visible banners.
@MainActor
final class IslandBannerObserver {
    private struct Element: @unchecked Sendable { let value: AXUIElement }
    private var observer: AXObserver?
    private var pid: pid_t?
    var onBanner: ((IslandNotification) -> Void)?

    func watch(_ pid: pid_t) {
        guard self.pid != pid else { return }
        stop()
        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, node, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<IslandBannerObserver>.fromOpaque(context).takeUnretainedValue()
                owner.inspect(Element(value: node))
            }
        }, &observer)
        guard status == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        guard AXObserverAddNotification(observer, app, kAXLayoutChangedNotification as CFString,
                                        Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        self.observer = observer
        self.pid = pid
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func inspect(_ element: Element) {
        let observedPID = pid
        Task { [weak self] in
            let notice = await Task.detached(priority: .utility) { IslandNotificationBanners.liveBanner(element.value) }.value
            if let self, self.pid == observedPID, let notice { onBanner?(notice) }
        }
    }

    func stop() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        pid = nil
    }
}
