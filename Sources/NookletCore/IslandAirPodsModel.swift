import Foundation

package enum IslandAirPodsModel: String, Sendable {
    case airPods = "AirPods"
    case airPods2 = "AirPods 2"
    case airPods3 = "AirPods 3"
    case airPods4 = "AirPods 4"
    case airPods4ANC = "AirPods 4 (ANC)"
    case airPods5 = "AirPods 5"
    case pro = "AirPods Pro"
    case pro2 = "AirPods Pro 2"
    case pro3 = "AirPods Pro 3"
    case max = "AirPods Max"
    case max2 = "AirPods Max 2"

    package init?(modelUID: String?, name: String) {
        // Core Audio reports the Bluetooth product and vendor IDs as a pair of hexadecimal values.
        let ids = modelUID?.split(whereSeparator: \.isWhitespace).compactMap { field in
            UInt16(field.lowercased().replacingOccurrences(of: "0x", with: ""), radix: 16)
        }
        if let ids, ids.count == 2 {
            guard ids[1] == 0x004C else { return nil }
            // Apple Bluetooth product tags from the system CoreTypes catalog.
            switch ids[0] {
            case 0x2002: self = .airPods
            case 0x200F: self = .airPods2
            case 0x2013: self = .airPods3
            case 0x2019: self = .airPods4
            case 0x201B: self = .airPods4ANC
            case 0x2030, 0x2036: self = .airPods5
            case 0x200E: self = .pro
            case 0x2014, 0x2024: self = .pro2
            case 0x2027: self = .pro3
            case 0x200A, 0x201F: self = .max
            case 0x202D: self = .max2
            default: return nil
            }
            return
        }

        // Bluetooth can announce the display name before Core Audio provides a model ID.
        let name = name.lowercased().filter { $0.isLetter || $0.isNumber }
        guard name.contains("airpods") else { return nil }
        if name.contains("airpodsmax2") { self = .max2 }
        else if name.contains("airpodsmax") { self = .max }
        else if name.contains("airpodspro3") { self = .pro3 }
        else if name.contains("airpodspro2") { self = .pro2 }
        else if name.contains("airpodspro") { self = .pro }
        else if name.contains("airpods5") { self = .airPods5 }
        else if name.contains("airpods4") { self = .airPods4 }
        else if name.contains("airpods3") { self = .airPods3 }
        else { self = .airPods }
    }

    package var symbol: String {
        switch self {
        case .airPods, .airPods2: "airpods"
        case .airPods3: "airpods.gen3"
        case .airPods4, .airPods4ANC, .airPods5: "airpods.gen4"
        case .pro, .pro2: "airpodspro"
        case .pro3: "airpods.pro.gen3"
        case .max, .max2: "airpodsmax"
        }
    }

    package var fallbackSymbol: String {
        switch self {
        case .pro3: "airpodspro"
        case .max, .max2: "headphones"
        default: "airpods"
        }
    }
}
