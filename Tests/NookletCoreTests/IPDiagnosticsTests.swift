import Foundation
import NookletCore

func checkIPDiagnostics() throws {
    try expectEqual(IPAddresses.normalizedPublic("  8.8.8.8\n"), "8.8.8.8")
    try expectEqual(IPAddresses.normalizedPublic("::ffff:8.8.8.8"), "8.8.8.8")
    for privateAddress in ["192.168.1.1", "100.80.0.1", "169.254.1.1", "fe80::1", "fd00::1", "masked.local", "2001:db8::1"] {
        try expectNil(IPAddresses.normalizedPublic(privateAddress))
    }
    try expectEqual(IPAddresses.webRTCMatch("2606:4700:4700:0:0:0:0:1111", with: ["2606:4700:4700::1111"]), .matches)
    try expectEqual(IPAddresses.webRTCMatch("8.8.8.8", with: ["1.1.1.1"]), .different)
    try expectEqual(IPAddresses.webRTCMatch("2606:4700:4700::1111", with: ["1.1.1.1"]), .unverified)

    try expectEqual(ConnectivityTarget(name: " Example ", address: "example.com")?.url.scheme, "https")
    try expectNil(ConnectivityTarget(name: "", address: "https://example.com"))
    try expectNil(ConnectivityTarget(name: "Example", address: "https://user:password@example.com"))
    try expectNil(ConnectivityTarget(name: "Example", address: "file:///tmp/test"))
}

func checkPreferredLocalIP() throws {
    let ethernet = InterfaceAddress(interface: "en0", address: "192.168.1.10", isIPv6: false)
    let wifi = InterfaceAddress(interface: "en1", address: "192.168.2.10", isIPv6: false)
    let tunnel = InterfaceAddress(interface: "utun2", address: "10.0.5.12", isIPv6: false)
    let ipv6 = InterfaceAddress(interface: "en1", address: "fd00::1234", isIPv6: true)
    let selfAssigned = InterfaceAddress(interface: "en1", address: "169.254.12.10", isIPv6: false)
    let linkLocal = InterfaceAddress(interface: "awdl0", address: "fe80::1234%awdl0", isIPv6: true)
    try expectEqual(IPAddresses.preferredLocal(from: [tunnel, ethernet, wifi, ipv6], ipv4Interface: "en1", ipv6Interface: "en1"), wifi)
    try expectEqual(IPAddresses.preferredLocal(from: [ethernet, selfAssigned, ipv6], ipv4Interface: "en1", ipv6Interface: "en1"), ipv6)
    try expectEqual(IPAddresses.preferredLocal(from: [tunnel, ethernet], ipv4Interface: nil, ipv6Interface: nil), ethernet)
    try expectEqual(IPAddresses.preferredLocal(from: [tunnel, wifi], ipv4Interface: "utun2", ipv6Interface: "utun2"), wifi)
    try expectNil(IPAddresses.preferredLocal(from: [tunnel], ipv4Interface: "utun2", ipv6Interface: nil))
    try expectEqual(IPAddresses.preferredLocal(from: [selfAssigned, linkLocal], ipv4Interface: nil, ipv6Interface: nil), selfAssigned)
    try expectNil(IPAddresses.preferredLocal(from: [linkLocal], ipv4Interface: nil, ipv6Interface: nil))
}
