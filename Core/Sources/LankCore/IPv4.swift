import Foundation

public struct IPv4: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    /// Host byte order.
    public let value: UInt32
    public init(value: UInt32) { self.value = value }
    public init?(_ text: String) {
        let p = text.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        var v: UInt32 = 0
        for s in p { guard let b = UInt8(s) else { return nil }; v = v << 8 | UInt32(b) }
        value = v
    }
    public var description: String { "\(value >> 24).\(value >> 16 & 255).\(value >> 8 & 255).\(value & 255)" }
    public static func < (a: Self, b: Self) -> Bool { a.value < b.value }
}

public struct Subnet: Hashable, Sendable, CustomStringConvertible {
    public let address: IPv4
    public let prefix: Int
    public init(address: IPv4, prefix: Int) { self.address = address; self.prefix = min(max(prefix, 0), 32) }
    public init(address: IPv4, netmask: IPv4) { self.init(address: address, prefix: netmask.value.nonzeroBitCount) }

    var mask: UInt32 { prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix) }
    public var network: IPv4 { IPv4(value: address.value & mask) }
    public var broadcast: IPv4 { IPv4(value: address.value | ~mask) }
    public var description: String { "\(network)/\(prefix)" }
    public func contains(_ ip: IPv4) -> Bool { ip.value & mask == network.value }

    /// Addresses worth probing. Large networks are cut down to the 1,022 or fewer around this phone.
    public func scanTargets(maxPrefixWidth: Int = 22) -> [IPv4] {
        let s = prefix < maxPrefixWidth ? Subnet(address: address, prefix: maxPrefixWidth) : self
        guard s.prefix <= 30 else { return [s.network, s.broadcast].filter { $0 != address } }
        return (s.network.value + 1 ..< s.broadcast.value).map(IPv4.init(value:)).filter { $0 != address }
    }
    public var isTruncatedForScan: Bool { prefix < 22 }
}
