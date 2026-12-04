import IOKit

final class SMCDevice {
    struct Value {
        let type: String
        let bytes: [UInt8]
    }

    private struct Message {
        var key: UInt32 = 0
        var version: (UInt32, UInt16) = (0, 0)
        var limits: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt32 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var index: UInt32 = 0
        var bytes: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0, 0)

        func send(to connection: io_connect_t) -> Message? {
            var input = self
            var output = Message()
            var size = MemoryLayout<Message>.stride
            let status = IOConnectCallStructMethod(connection, 2, &input, size, &output, &size)
            return status == KERN_SUCCESS && output.result == 0 ? output : nil
        }
    }

    private let connection: io_connect_t

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    func read(_ key: String) -> Value? {
        guard var request = request(for: key), (1...32).contains(request.size) else { return nil }
        request.command = 5
        guard var response = request.send(to: connection) else { return nil }
        let type = withUnsafeBytes(of: request.type.bigEndian) { String(decoding: $0, as: UTF8.self) }
        let bytes = withUnsafeBytes(of: &response.bytes) { Array($0.prefix(Int(request.size))) }
        return Value(type: type, bytes: bytes)
    }

    private func request(for key: String) -> Message? {
        guard key.utf8.count == 4 else { return nil }
        var request = Message()
        request.key = key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
        request.command = 9
        guard let metadata = request.send(to: connection) else { return nil }
        request.size = metadata.size
        request.type = metadata.type
        request.attributes = metadata.attributes
        return request
    }
}
