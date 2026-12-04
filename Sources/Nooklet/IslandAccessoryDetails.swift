import Foundation
import NookletCore

// Bluetooth, HID and Core Audio can announce the same accessory before its battery metadata arrives.
enum IslandAccessoryDetails {
    struct Report {
        var name: String
        var address: String?
        var apple: Bool
        var airPods: IslandAirPodsModel?
        var batteries: [String]
    }

    static func connected() -> [Report] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-timeout", "3"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return reports(data)
    }

    static func reports(_ data: Data) -> [Report] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var reports: [Report] = []
        for controller in controllers {
            for device in controller["device_connected"] as? [[String: [String: Any]]] ?? [] {
                for (name, fields) in device {
                    let vendor = (fields["device_vendorID"] as? String)?.split(separator: " ").first.map(String.init)
                    let product = fields["device_productID"] as? String
                    let model = product.flatMap { p in vendor.map { p + " " + $0 } }
                    let sections = [("Main", "电量 %@"), ("Left", "左耳 %@"), ("Right", "右耳 %@"), ("Case", "充电盒 %@")]
                    let levels = sections.compactMap { key, label -> String? in
                        guard let value = fields["device_batteryLevel" + key],
                              let percent = Int(String(describing: value).trimmingCharacters(in: CharacterSet(charactersIn: "% "))),
                              (0...100).contains(percent) else { return nil }
                        return L10n.text(label, "\(percent)%")
                    }
                    let address = (fields["device_address"] as? String)?.filter(\.isHexDigit).lowercased()
                    reports.append(Report(name: name, address: address, apple: ["0x004c", "0x05ac"].contains(vendor?.lowercased() ?? ""),
                                          airPods: IslandAirPodsModel(modelUID: model, name: name), batteries: levels))
                }
            }
        }
        return reports
    }

    static func enrich(_ device: IslandDeviceConnection, with reports: [Report]) -> IslandDeviceConnection {
        guard device.transport == .bluetooth,
              let item = reports.first(where: {
                  if let address = device.bluetoothAddress, let candidate = $0.address { return address == candidate }
                  return device.name.localizedCaseInsensitiveCompare($0.name) == .orderedSame
              }) else { return device }
        var device = device
        device.apple = device.apple || item.apple
        device.airPods = item.airPods ?? device.airPods
        if !item.batteries.isEmpty { device.battery = [item.batteries.joined(separator: " · ")] }
        return device
    }
}
