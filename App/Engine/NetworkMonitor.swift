import Darwin
import Foundation
import LankCore
import Network
import NetworkExtension

/// Follows the joined Wi-Fi network using only what iOS already knows. Sends nothing. Main thread only.
final class NetworkMonitor {
    var onChange: ((LinkInfo?) -> Void)?
    private(set) var interface = "en0"
    private let path = NWPathMonitor(requiredInterfaceType: .wifi)
    private var gateways: [IPv4] = []
    private var link: LinkInfo?

    func start() {
        path.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            if let name = p.availableInterfaces.first(where: { $0.type == .wifi })?.name { self.interface = name }
            self.gateways = p.gateways.compactMap { endpoint in
                guard case let .hostPort(host, _) = endpoint, case let .ipv4(address) = host else { return nil }
                let b = [UInt8](address.rawValue)
                return b.count == 4 ? IPv4(value: b.reduce(0) { $0 << 8 | UInt32($1) }) : nil
            }
            self.refresh()
        }
        path.start(queue: .main)
        refresh()
    }

    /// Reads the current address again. Reports only real changes.
    func refresh() {
        guard let a = Self.addresses(interface) else {
            if link != nil { link = nil; onChange?(nil) }
            return
        }
        var new = LinkInfo(ip: a.ip, prefix: a.prefix, gateway: nil, ipv6: a.ipv6)
        new.gateway = gateways.first { new.subnet.contains($0) } ?? Self.routeTableGateway(interface).flatMap { new.subnet.contains($0) ? $0 : nil }
        let sameNetwork = link?.ip == new.ip && link?.gateway == new.gateway
        if sameNetwork { new.systemSSID = link?.systemSSID; new.systemBSSID = link?.systemBSSID }
        guard new != link else { return }
        link = new
        onChange?(new)
        if !sameNetwork { askForName() }
    }

    /// Returns nothing unless iOS already allows this app to know. Never prompts.
    private func askForName() {
        NEHotspotNetwork.fetchCurrent { [weak self] network in
            let ssid = network?.ssid, bssid = network?.bssid
            DispatchQueue.main.async { [weak self] in
                guard let self, let ssid, !ssid.isEmpty, var l = self.link else { return }
                l.systemSSID = ssid
                l.systemBSSID = bssid.flatMap { MACAddress($0) }
                guard l != self.link else { return }
                self.link = l
                self.onChange?(l)
            }
        }
    }

    static func addresses(_ interface: String) -> (ip: IPv4, prefix: Int, ipv6: [String])? {
        var ip: IPv4?, prefix = 24, v6: [String] = []
        eachAddress(of: interface) { i, sa in
            switch Int32(sa.pointee.sa_family) {
            case AF_INET where ip == nil:
                ip = ipv4(sa)
                if let mask = i.ifa_netmask { prefix = ipv4(mask).value.nonzeroBitCount }
            case AF_INET6:
                var text = [CChar](repeating: 0, count: 128)
                if getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in6>.size), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let s = String(cString: text)
                    v6.append(String(s.prefix { $0 != "%" }))
                }
            default: break
            }
        }
        guard let ip else { return nil }
        // Link-local addresses are the least interesting, so they go last.
        let sorted = v6.filter { !$0.lowercased().hasPrefix("fe80") } + v6.filter { $0.lowercased().hasPrefix("fe80") }
        return (ip, prefix, sorted)
    }

    /// The default route's IPv4 router, read from the system routing table. Used when the path monitor reports none.
    static func routeTableGateway(_ interface: String) -> IPv4? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, 2 /* NET_RT_FLAGS */, 0x2 /* RTF_GATEWAY */]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += 1024 // the table can grow between the two calls
        var b = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &b, &size, nil, 0) == 0 else { return nil }
        return RouteTable.defaultGateway(in: b.prefix(size), interfaceIndex: UInt16(truncatingIfNeeded: if_nametoindex(interface)))
    }

    /// Bytes received and sent by the whole phone over Wi-Fi.
    static func byteCounters(_ interface: String) -> (rx: UInt32, tx: UInt32)? {
        var out: (rx: UInt32, tx: UInt32)?
        eachAddress(of: interface) { i, sa in
            guard Int32(sa.pointee.sa_family) == AF_LINK, let raw = i.ifa_data else { return }
            let d = raw.assumingMemoryBound(to: if_data.self).pointee
            out = (UInt32(truncatingIfNeeded: d.ifi_ibytes), UInt32(truncatingIfNeeded: d.ifi_obytes))
        }
        return out
    }

    private static func ipv4(_ sa: UnsafeMutablePointer<sockaddr>) -> IPv4 {
        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPv4(value: UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
    }

    private static func eachAddress(of interface: String, _ body: (ifaddrs, UnsafeMutablePointer<sockaddr>) -> Void) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return }
        defer { freeifaddrs(head) }
        var next = head
        while let p = next {
            let i = p.pointee
            next = i.ifa_next
            if let sa = i.ifa_addr, String(cString: i.ifa_name) == interface { body(i, sa) }
        }
    }
}
