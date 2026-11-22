import Darwin
import Foundation

struct CoreBookmarkAddress: Hashable, Sendable {
    private enum Family: String, Sendable { case ipv4, ipv6 }
    private let family: Family
    private let bytes: [UInt8]

    init?(_ literal: String) {
        guard !literal.utf8.contains(0), !literal.contains("%") else { return nil }
        var ipv4 = in_addr(), ipv6 = in6_addr()
        if inet_pton(AF_INET, literal, &ipv4) == 1 {
            family = .ipv4
            bytes = withUnsafeBytes(of: &ipv4) { Array($0) }
        } else if inet_pton(AF_INET6, literal, &ipv6) == 1 {
            family = .ipv6
            bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
        } else { return nil }
    }

    init?(_ address: UnsafePointer<sockaddr>) {
        switch Int32(address.pointee.sa_family) {
        case AF_INET:
            family = .ipv4
            var raw = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            bytes = withUnsafeBytes(of: &raw) { Array($0) }
        case AF_INET6:
            family = .ipv6
            var raw = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
            bytes = withUnsafeBytes(of: &raw) { Array($0) }
        default: return nil
        }
    }

    var literal: String {
        var storage = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return bytes.withUnsafeBytes { input in
            storage.withUnsafeMutableBufferPointer {
                _ = inet_ntop(family == .ipv4 ? AF_INET : AF_INET6, input.baseAddress, $0.baseAddress, socklen_t($0.count))
                return $0.baseAddress.map { String(cString: $0) } ?? ""
            }
        }
    }

    var mappedIPv4: Self? {
        guard family == .ipv6, bytes.prefix(12).elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255]) else { return nil }
        return .init(bytes.suffix(4).map(String.init).joined(separator: "."))
    }

    var isPublic: Bool {
        if family == .ipv6, !matches(Self.globalV6) { return false }
        return !Self.excluded.contains { matches($0) }
    }

    private typealias Prefix = (address: CoreBookmarkAddress, bits: Int)

    private func matches(_ prefix: Prefix) -> Bool {
        guard prefix.address.family == family else { return false }
        let full = prefix.bits / 8, additional = prefix.bits % 8
        guard bytes.prefix(full).elementsEqual(prefix.address.bytes.prefix(full)) else { return false }
        guard additional > 0 else { return true }
        let mask = UInt8.max << (8 - additional)
        return bytes[full] & mask == prefix.address.bytes[full] & mask
    }

    private static func prefix(_ text: String, _ bits: Int) -> Prefix {
        guard let value = CoreBookmarkAddress(text) else { preconditionFailure("Invalid IP policy prefix") }
        return (value, bits)
    }

    private static let globalV6 = prefix("2000::", 3)
    // 公开普通单播范围也排除 IANA 特殊用途及容易引入间接地址的隧道段。
    private static let excluded: [Prefix] = [
        prefix("0.0.0.0", 8), prefix("10.0.0.0", 8), prefix("100.64.0.0", 10), prefix("127.0.0.0", 8),
        prefix("169.254.0.0", 16), prefix("172.16.0.0", 12), prefix("192.0.0.0", 24), prefix("192.0.2.0", 24),
        prefix("192.31.196.0", 24), prefix("192.52.193.0", 24), prefix("192.88.99.0", 24), prefix("192.168.0.0", 16),
        prefix("192.175.48.0", 24), prefix("198.18.0.0", 15), prefix("198.51.100.0", 24), prefix("203.0.113.0", 24),
        prefix("224.0.0.0", 4), prefix("240.0.0.0", 4), prefix("2001::", 23), prefix("2001:db8::", 32),
        prefix("2002::", 16), prefix("2620:4f:8000::", 48), prefix("3fff::", 20)
    ]
}
