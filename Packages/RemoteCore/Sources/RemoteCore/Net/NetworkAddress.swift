import Darwin
import Foundation

public struct InterfaceAddress: Equatable, Hashable, Sendable {
    public var interfaceName: String
    public var address: String
    public var isIPv6: Bool
}

/// Tailscale のアドレス判定。
/// IPv4 は CGNAT 帯 100.64.0.0/10、IPv6 は fd7a:115c:a1e0::/48 を Tailscale が割り当てる。
public enum TailscaleAddress {
    public static func isTailscale(_ address: String) -> Bool {
        let host = address.split(separator: "%").first.map(String.init) ?? address
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let value = UInt32(bigEndian: v4.s_addr)
            return value & 0xFFC0_0000 == 0x6440_0000 // 100.64.0.0/10
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            return bytes.starts(with: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
        }
        return false
    }

    public static func isLoopback(_ address: String) -> Bool {
        let host = address.split(separator: "%").first.map(String.init) ?? address
        return host == "127.0.0.1" || host == "::1" || host.hasPrefix("127.")
    }

    /// この端末の Tailscale アドレス（Tailscale が接続中でなければ空）
    public static func localAddresses() -> [InterfaceAddress] {
        allInterfaceAddresses().filter { isTailscale($0.address) }
    }

    /// IPv4 を優先して 1 つ返す
    public static func primaryLocalAddress() -> String? {
        let all = localAddresses()
        return (all.first { !$0.isIPv6 } ?? all.first)?.address
    }

    public static func allInterfaceAddresses() -> [InterfaceAddress] {
        var result: [InterfaceAddress] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            guard let sa = ifa.pointee.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(sa, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: host).split(separator: "%").first.map(String.init) ?? ""
            result.append(InterfaceAddress(
                interfaceName: String(cString: ifa.pointee.ifa_name),
                address: address,
                isIPv6: family == AF_INET6
            ))
        }
        return result
    }
}
