import CoreAudio
import Foundation
@preconcurrency import IOBluetooth
import IOKit
import IOKit.usb
import NookletCore

struct IslandDeviceConnection: Sendable {
    enum Transport: String, Sendable {
        case bluetooth, usb, usbC, thunderbolt, analog

        var family: Self { self == .usbC ? .usb : self }
    }

    enum Kind: Int, Sendable { case accessory, audio, headphones }
    enum Source: String, Sendable { case audio, bluetooth, hid, usb, thunderbolt }

    let source: Source
    let key: String
    let name: String
    var transport: Transport
    let kind: Kind
    var selectedOutput = false
    var airPods: IslandAirPodsModel?
    var apple = false
    var battery: [String] = []

    var appleSymbol: String? {
        let name = nameKey
        for (product, symbol) in [("iphone", "iphone"), ("ipad", "ipad"), ("applewatch", "applewatch"),
                                   ("magicmouse", "magicmouse"), ("magickeyboard", "keyboard"),
                                   ("magictrackpad", "trackpad"), ("妙控键盘", "keyboard"), ("妙控鼠标", "magicmouse"),
                                   ("妙控板", "trackpad"), ("studiodisplay", "display"), ("prodisplayxdr", "display"),
                                   ("homepod", "homepod"), ("appletv", "appletv"), ("beats", "headphones")] {
            if name.contains(product) { return symbol }
        }
        return apple ? "apple.logo" : nil
    }

    private var link: String {
        switch transport {
        case .bluetooth: L10n.text("蓝牙")
        case .usb: "USB"
        case .usbC: "USB-C"
        case .thunderbolt: "Thunderbolt"
        case .analog: L10n.text("音频")
        }
    }

    private var nameKey: String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
    }

    func matches(_ other: Self) -> Bool {
        if source == other.source { return key == other.key }
        guard transport.family == other.transport.family else { return false }
        if let address = bluetoothAddress, let otherAddress = other.bluetoothAddress { return address == otherAddress }
        return !nameKey.isEmpty && nameKey == other.nameKey
    }

    var bluetoothAddress: String? {
        guard transport == .bluetooth,
              let range = key.range(of: #"(?i)(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}"#, options: .regularExpression) else { return nil }
        return key[range].filter { $0.isLetter || $0.isNumber }.lowercased()
    }

    func combined(with other: Self) -> Self {
        var result = kind.rawValue >= other.kind.rawValue ? self : other
        if other.source == .audio, other.airPods != nil { result = other }
        else if source == .audio, airPods != nil { result = self }
        result.airPods = result.airPods ?? airPods ?? other.airPods
        if transport == .usbC || other.transport == .usbC { result.transport = .usbC }
        result.selectedOutput = selectedOutput || other.selectedOutput
        result.apple = apple || other.apple
        result.battery = battery.isEmpty ? other.battery : battery
        return result
    }

    static func cleaned(_ name: String?) -> String? {
        guard let name else { return nil }
        let result = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return result.isEmpty ? nil : String(result.prefix(120))
    }

    var notice: IslandNotification {
        let id = "\(source.rawValue):\(key)"
        if let airPods {
            let state = selectedOutput ? "已切换音频输出" : "已连接"
            return IslandNotification(id: id, title: name, body: ([L10n.text(state) + " · " + link] + battery).joined(separator: "\n"), appearance: .airPods(airPods))
        }
        if let symbol = appleSymbol {
            let body = ([L10n.text(selectedOutput ? "已切换音频输出" : "已连接") + " · " + link] + battery).joined(separator: "\n")
            return IslandNotification(id: id, title: name, body: body, appearance: .appleDevice(symbol: symbol))
        }
        let appearance: IslandNotification.Appearance
        let message: String
        switch (kind, transport) {
        case (.headphones, _) where selectedOutput: (appearance, message) = (.headphones, "已切换到耳机")
        case (.audio, _) where selectedOutput: (appearance, message) = (.speaker, "已切换到此音频设备")
        case (.headphones, .bluetooth): (appearance, message) = (.headphones, "蓝牙耳机已连接")
        case (.headphones, .analog): (appearance, message) = (.headphones, "有线耳机已连接")
        case (.headphones, .usbC): (appearance, message) = (.headphones, "USB-C 耳机已连接")
        case (.headphones, .usb): (appearance, message) = (.headphones, "USB 耳机已连接")
        case (.audio, .bluetooth): (appearance, message) = (.speaker, "蓝牙音频设备已连接")
        case (.audio, .usbC): (appearance, message) = (.speaker, "USB-C 音频设备已连接")
        case (.audio, .usb): (appearance, message) = (.speaker, "USB 音频设备已连接")
        case (_, .bluetooth): (appearance, message) = (.bluetooth, "蓝牙设备已连接")
        case (_, .usbC): (appearance, message) = (.usbC, "USB-C 设备已连接")
        case (_, .usb): (appearance, message) = (.usb, "USB 设备已连接")
        case (_, .thunderbolt): (appearance, message) = (.thunderbolt, "雷雳设备已连接")
        case (_, .analog): (appearance, message) = (.speaker, "音频设备已连接")
        }
        return IslandNotification(id: id, title: name, body: ([L10n.text(message)] + battery).joined(separator: "\n"), appearance: appearance)
    }
}

@MainActor
final class IslandDeviceMonitor: NSObject {
    private var onConnect: ((IslandDeviceConnection) -> Void)?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var bluetooth: IOBluetoothUserNotification?
    private var audioListeners: [AudioObjectPropertyAddress] = []
    private var audioListener: AudioObjectPropertyListenerBlock?
    private var bluetoothAudioDevices: Set<AudioObjectID> = []
    private var audioOutputs: Set<AudioObjectID> = []
    private var audioRoutes: Set<AudioObjectID> = []

    func start(onConnect: @escaping (IslandDeviceConnection) -> Void) {
        guard self.onConnect == nil else { return }
        self.onConnect = onConnect
        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            self.port = port
            IONotificationPortSetDispatchQueue(port, .main)
            for deviceClass in ["IOUSBHostDevice", "IOThunderboltSwitch", "IOHIDDevice"] {
                watch(deviceClass, port: port)
            }
        }
        bluetooth = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(bluetoothConnected(_:device:)))
        startAudio()
    }

    func stop() {
        onConnect = nil
        bluetooth?.unregister()
        bluetooth = nil
        if let port {
            IONotificationPortSetDispatchQueue(port, nil)
            iterators.forEach { IOObjectRelease($0) }
            iterators.removeAll()
            IONotificationPortDestroy(port)
            self.port = nil
        }
        if let audioListener {
            for var address in audioListeners {
                AudioObjectRemovePropertyListenerBlock(Self.audioSystem, &address, .main, audioListener)
            }
            for device in bluetoothAudioDevices {
                var address = Self.audioAddress(kAudioDevicePropertyDeviceIsAlive)
                AudioObjectRemovePropertyListenerBlock(device, &address, .main, audioListener)
            }
        }
        audioListeners.removeAll()
        audioListener = nil
        bluetoothAudioDevices.removeAll()
        audioOutputs.removeAll()
        audioRoutes.removeAll()
    }

    private func watch(_ deviceClass: String, port: IONotificationPortRef) {
        guard let match = IOServiceMatching(deviceClass) else { return }
        var iterator: io_iterator_t = 0
        let status = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, match, { context, iterator in
            MainActor.assumeIsolated {
                guard let context else { return }
                let monitor = Unmanaged<IslandDeviceMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.drain(iterator, announce: true)
            }
        }, Unmanaged.passUnretained(self).toOpaque(), &iterator)
        guard status == KERN_SUCCESS else { return }
        iterators.append(iterator)
        drain(iterator, announce: false)
    }

    private func drain(_ iterator: io_iterator_t, announce: Bool) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if announce, let connection = Self.registryConnection(service) { onConnect?(connection) }
        }
    }

    private static func registryConnection(_ service: io_service_t) -> IslandDeviceConnection? {
        var registryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS else { return nil }
        let key = String(registryID)
        if IOObjectConformsTo(service, "IOUSBHostDevice") != 0 {
            let portType = (property(service, "USBPortType") as? NSNumber)?.uint32Value
            if portType == kIOUSBHostPortTypeInternal.rawValue || portType == kIOUSBHostPortTypeCaptive.rawValue { return nil }
            let name = IslandDeviceConnection.cleaned(property(service, "USB Product Name") as? String)
                ?? L10n.text("USB 设备")
            let transport: IslandDeviceConnection.Transport = portType == kIOUSBHostPortTypeC.rawValue ? .usbC : .usb
            return IslandDeviceConnection(source: .usb, key: key, name: name, transport: transport, kind: .accessory,
                                          apple: (property(service, "idVendor") as? NSNumber)?.intValue == 0x05ac)
        }
        if IOObjectConformsTo(service, "IOThunderboltSwitch") != 0 {
            // A zero route is the Mac's own controller, not an attached Thunderbolt device.
            guard let route = property(service, "Route String") as? NSNumber, route.uint64Value != 0 else { return nil }
            let name = IslandDeviceConnection.cleaned(property(service, "Device Name") as? String)
                ?? L10n.text("雷雳设备")
            return IslandDeviceConnection(source: .thunderbolt, key: key, name: name, transport: .thunderbolt, kind: .accessory)
        }
        guard let transport = property(service, "Transport") as? String, transport.lowercased().contains("bluetooth"),
              let name = IslandDeviceConnection.cleaned(property(service, "Product") as? String) else { return nil }
        // A keyboard or mouse can publish several HID services under one physical device.
        let address = property(service, "SerialNumber") as? String
        return IslandDeviceConnection(source: .hid, key: address.flatMap(IslandDeviceConnection.cleaned) ?? name,
                                      name: name, transport: .bluetooth, kind: .accessory,
                                      apple: (property(service, "VendorID") as? NSNumber)?.intValue == 0x05ac,
                                      battery: (property(service, "BatteryPercent") as? Int).flatMap {
                                          (0...100).contains($0) ? [L10n.text("电量 %@", "\($0)%")] : nil
                                      } ?? [])
    }

    private static func property(_ service: io_service_t, _ name: String) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    @objc nonisolated private func bluetoothConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard device.isPaired(), let address = device.addressString,
              let name = IslandDeviceConnection.cleaned(device.name) else { return }
        let kind: IslandDeviceConnection.Kind
        if device.deviceClassMajor == kBluetoothDeviceClassMajorAudio {
            let minor = device.deviceClassMinor
            kind = minor == kBluetoothDeviceClassMinorAudioHeadset || minor == kBluetoothDeviceClassMinorAudioHeadphones
                || minor == kBluetoothDeviceClassMinorAudioHandsFree ? .headphones : .audio
        } else {
            kind = .accessory
        }
        let registration = ObjectIdentifier(notification)
        let model = kind != .accessory ? IslandAirPodsModel(modelUID: nil, name: name) : nil
        let connection = IslandDeviceConnection(source: .bluetooth, key: address, name: name, transport: .bluetooth,
                                               kind: kind, airPods: model)
        Task { @MainActor [weak self] in
            guard let self, self.bluetooth.map(ObjectIdentifier.init) == registration else { return }
            self.onConnect?(connection)
        }
    }

    private static let audioSystem = AudioObjectID(kAudioObjectSystemObject)

    private func startAudio() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateAudio(announce: true) }
        }
        audioListener = listener
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var address = Self.audioAddress(selector)
            if AudioObjectAddPropertyListenerBlock(Self.audioSystem, &address, .main, listener) == noErr {
                audioListeners.append(address)
            }
        }
        updateAudio(announce: false)
    }

    private func updateAudio(announce: Bool) {
        guard onConnect != nil,
              let devices = Self.audioIDs(Self.audioSystem, selector: kAudioHardwarePropertyDevices) else { return }
        let routes = Set([kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]
            .compactMap { Self.audioUInt(Self.audioSystem, selector: $0) }.filter { $0 != kAudioObjectUnknown })
        let transports = Dictionary(uniqueKeysWithValues: Set(devices).union(routes).compactMap { id in
            Self.audioUInt(id, selector: kAudioDevicePropertyTransportType).map { (id, $0) }
        })
        watchBluetoothAudio(Set(transports.filter { Self.isBluetoothAudio($0.value) }.keys))
        var outputs: [AudioObjectID: IslandDeviceConnection] = [:]
        for (id, type) in transports {
            outputs[id] = Self.audioConnection(id, type: type, isDefault: routes.contains(id))
        }
        acceptAudio(outputs, routes: routes, announce: announce)
    }

    private func acceptAudio(_ connections: [AudioObjectID: IslandDeviceConnection], routes: Set<AudioObjectID>, announce: Bool) {
        let appeared = Set(connections.keys).subtracting(audioOutputs)
        let selected = routes.subtracting(audioRoutes)
        audioOutputs = Set(connections.keys)
        audioRoutes = routes
        guard announce else { return }
        for id in appeared.union(selected).sorted() {
            guard var connection = connections[id] else { continue }
            if !appeared.contains(id) {
                guard connection.transport == .bluetooth || connection.transport == .analog else { continue }
                connection.selectedOutput = true
            }
            onConnect?(connection)
        }
    }

    private func watchBluetoothAudio(_ devices: Set<AudioObjectID>) {
        guard let audioListener else { return }
        var address = Self.audioAddress(kAudioDevicePropertyDeviceIsAlive)
        for id in bluetoothAudioDevices.subtracting(devices) {
            AudioObjectRemovePropertyListenerBlock(id, &address, .main, audioListener)
            bluetoothAudioDevices.remove(id)
        }
        for id in devices.subtracting(bluetoothAudioDevices) {
            if AudioObjectAddPropertyListenerBlock(id, &address, .main, audioListener) == noErr {
                bluetoothAudioDevices.insert(id)
            }
        }
    }

    private static func isBluetoothAudio(_ type: UInt32) -> Bool {
        type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func audioConnection(_ id: AudioObjectID, type: UInt32, isDefault: Bool) -> IslandDeviceConnection? {
        let transport: IslandDeviceConnection.Transport
        switch type {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transport = .bluetooth
        case kAudioDeviceTransportTypeUSB: transport = .usb
        case kAudioDeviceTransportTypeThunderbolt: transport = .thunderbolt
        case kAudioDeviceTransportTypeBuiltIn: transport = .analog
        default: return nil
        }
        guard audioUInt(id, selector: kAudioDevicePropertyDeviceIsAlive) != 0 else { return nil }
        let streams = audioIDs(id, selector: kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput) ?? []
        guard !streams.isEmpty || (transport == .bluetooth && isDefault) else { return nil }
        let headphones = streams.contains { audioUInt($0, selector: kAudioStreamPropertyTerminalType) == kAudioStreamTerminalTypeHeadphones }
        if transport == .analog {
            let jack = audioUInt(id, selector: kAudioDevicePropertyJackIsConnected, scope: kAudioObjectPropertyScopeOutput)
            guard headphones, jack == 1 || (jack == nil && isDefault) else { return nil }
        }
        guard let name = IslandDeviceConnection.cleaned(audioString(id, selector: kAudioObjectPropertyName)) else { return nil }
        let key = audioString(id, selector: kAudioDevicePropertyDeviceUID) ?? String(id)
        let model = transport == .bluetooth ? IslandAirPodsModel(modelUID: audioString(id, selector: kAudioDevicePropertyModelUID), name: name) : nil
        return IslandDeviceConnection(source: .audio, key: key, name: name, transport: transport,
                                      kind: headphones || model != nil ? .headphones : .audio, airPods: model)
    }

    private static func audioString(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = audioAddress(selector)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func audioAddress(_ selector: AudioObjectPropertySelector,
                                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func audioUInt(_ id: AudioObjectID, selector: AudioObjectPropertySelector,
                                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = audioAddress(selector, scope: scope)
        var result: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: result))
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result) == noErr ? result : nil
    }

    private static func audioIDs(_ id: AudioObjectID, selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID]? {
        var address = audioAddress(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        var result = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard !result.isEmpty else { return [] }
        let status = result.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? Array(result.prefix(Int(size) / stride)) : nil
    }
}
