/// The SMC has model-specific sensor keys. Only use keys known to identify a CPU or GPU sensor.
public enum SMCTemperatures {
    public static func read(chip: String, cpu: Bool, gpu: Bool) -> (cpu: Double?, gpu: Double?) {
        let cpuKeys: [String]
        let gpuKeys: [String]
        if chip.hasPrefix("Apple M2") {
            cpuKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp1h", "Tp1t", "Tp1p", "Tp1l"]
            gpuKeys = ["Tg0f", "Tg0j"]
        } else if chip.hasPrefix("Apple M1") {
            cpuKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Te05", "Te0L", "Te0P", "Te0S"]
            gpuKeys = ["Tg05", "Tg0D", "Tg0L", "Tg0T"]
        } else if chip.hasPrefix("Apple M3") {
            cpuKeys = ["Tf04", "Tf09", "Tf0A", "Tf0B", "Te05", "Te0L", "Te0P", "Te0S"]
            gpuKeys = ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"]
        } else if chip.hasPrefix("Intel") {
            cpuKeys = ["TC0D"]
            gpuKeys = ["TG0D"]
        } else {
            return (nil, nil)
        }
        guard let smc = SMCDevice() else { return (nil, nil) }

        func average(_ keys: [String]) -> Double? {
            let values = keys.compactMap { temperature(smc.read($0)) }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        return (cpu ? average(cpuKeys) : nil, gpu ? average(gpuKeys) : nil)
    }

    private static func temperature(_ reading: SMCDevice.Value?) -> Double? {
        guard let reading else { return nil }
        let value: Double
        switch (reading.type, reading.bytes.count) {
        case ("flt ", 4):
            value = Double(Float(bitPattern: reading.bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }))
        case ("sp78", 2):
            let bits = reading.bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian }
            value = Double(Int16(bitPattern: bits)) / 256
        default:
            return nil
        }
        return value.isFinite && (1...125).contains(value) ? value : nil
    }
}
