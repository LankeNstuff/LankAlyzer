import Foundation

/// Reads the routing messages Darwin's sysctl returns. Their C types are missing from the iOS SDK, hence the offsets:
/// rt_msghdr is 92 bytes with rtm_msglen (u16) at 0, rtm_index (u16) at 4 and rtm_addrs (i32) at 12. Little-endian.
public enum RouteTable {
    public static func defaultGateway(in data: ArraySlice<UInt8>, interfaceIndex: UInt16) -> IPv4? {
        let b = Array(data), header = 92
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        var at = 0
        while at + header <= b.count {
            let length = Int(u16(at)), end = at + length
            guard length >= header, end <= b.count else { return nil }
            defer { at = end }
            // Bit 0: destination present. Bit 1: gateway present.
            guard u16(at + 4) == interfaceIndex, b[at + 12] & 0b11 == 0b11 else { continue }
            let dst = at + header
            guard dst < end else { continue }
            let dstLength = Int(b[dst])
            let gw = dst + (dstLength == 0 ? 4 : (dstLength + 3) / 4 * 4)
            guard gw + 8 <= end, b[gw] >= 8, b[gw + 1] == 2 else { continue } // sockaddr_in
            let isDefault = dstLength == 0 || (dst + 8 <= end && b[dst + 4 ..< dst + 8].allSatisfy { $0 == 0 })
            if isDefault { return IPv4(value: b[gw + 4 ..< gw + 8].reduce(0) { $0 << 8 | UInt32($1) }) }
        }
        return nil
    }
}
