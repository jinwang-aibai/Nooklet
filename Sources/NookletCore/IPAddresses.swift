import Darwin
import Foundation
import SystemConfiguration

public struct InterfaceAddress: Hashable, Sendable {
    public let interface: String
    public let address: String
    public let isIPv6: Bool

    package init(interface: String, address: String, isIPv6: Bool) {
        self.interface = interface
        self.address = address
        self.isIPv6 = isIPv6
    }
}

public enum IPAddresses {
    public static func local() throws -> [InterfaceAddress] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { freeifaddrs(interfaces) }

        var addresses: Set<InterfaceAddress> = []
        var current = interfaces
        while let node = current {
            let entry = node.pointee
            current = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(address, socklen_t(address.pointee.sa_len),
                                     &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
            if status == 0 {
                let host = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                addresses.insert(InterfaceAddress(interface: String(cString: entry.ifa_name),
                                                  address: host, isIPv6: family == AF_INET6))
            }
        }
        return addresses.sorted {
            if $0.interface != $1.interface { return $0.interface.localizedStandardCompare($1.interface) == .orderedAscending }
            if $0.isIPv6 != $1.isIPv6 { return !$0.isIPv6 }
            return $0.address < $1.address
        }
    }

    public static func isIPAddress(_ value: String) -> Bool {
        guard !value.isEmpty, !value.utf8.contains(0) else { return false }
        var v4 = in_addr()
        var v6 = in6_addr()
        return value.withCString { inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1 }
    }

    public static func primaryLocal() throws -> InterfaceAddress? {
        preferredLocal(from: try local(), ipv4Interface: primaryInterface(for: kSCEntNetIPv4),
                       ipv6Interface: primaryInterface(for: kSCEntNetIPv6))
    }

    package static func preferredLocal(from addresses: [InterfaceAddress], ipv4Interface: String?,
                                       ipv6Interface: String?) -> InterfaceAddress? {
        // A VPN can own both default routes. Copy an address from the LAN instead of its tunnel.
        let lan = addresses.filter { address in
            ["en", "bridge", "bond", "vlan"].contains { address.interface.hasPrefix($0) }
        }
        let ipv4 = lan.filter { !$0.isIPv6 && $0.address != "0.0.0.0" }
        let routableIPv4 = ipv4.filter { !$0.address.hasPrefix("169.254.") }
        let ipv6 = lan.filter {
            guard $0.isIPv6 else { return false }
            let address = $0.address.lowercased()
            return address.hasPrefix("2") || address.hasPrefix("3") || address.hasPrefix("fc") || address.hasPrefix("fd")
        }
        let primary = routableIPv4.first { $0.interface == ipv4Interface }
            ?? routableIPv4.first { $0.interface == ipv6Interface }
            ?? ipv6.first { $0.interface == ipv6Interface }
        let fallback = routableIPv4.first { $0.interface.hasPrefix("en") }
            ?? routableIPv4.first
            ?? ipv6.first
        let linkLocal = ipv4.first { $0.interface == ipv4Interface } ?? ipv4.first
        return primary ?? fallback ?? linkLocal
    }

    private static func primaryInterface(for entity: CFString) -> String? {
        let key = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, entity)
        let state = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
        return state?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    }
}
