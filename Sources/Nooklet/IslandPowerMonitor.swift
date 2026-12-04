import Foundation
import IOKit.ps
import NookletCore

@MainActor
final class IslandPowerMonitor {
    private var source: CFRunLoopSource?
    private var wasConnected: Bool?
    private var onChange: ((IslandNotification) -> Void)?

    func start(_ action: @escaping (IslandNotification) -> Void) {
        guard source == nil else { return }
        onChange = action
        wasConnected = SystemSampler.battery()?.onACPower
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<IslandPowerMonitor>.fromOpaque(context).takeUnretainedValue().update()
            }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        onChange = nil
        wasConnected = nil
    }

    private func update() {
        guard let current = SystemSampler.battery() else { return }
        let previous = wasConnected
        wasConnected = current.onACPower
        guard let previous, previous != current.onACPower else { return }
        var detail = "\(current.percent)%"
        if current.onACPower, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let watts = adapter["Watts"] as? Int, watts > 0 { detail += " · \(watts) W" }
        onChange?(IslandNotification(id: "power-\(current.onACPower)", title: L10n.text(current.onACPower ? "已接入电源" : "已切换到电池供电"),
                                     body: detail, appearance: .power(connected: current.onACPower, percent: current.percent)))
    }
}
