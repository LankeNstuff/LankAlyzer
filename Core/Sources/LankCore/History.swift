import Foundation

public enum NetworkIdentity {
    public static func key(ssid: String?, subnet: String?, gateway: String?) -> String {
        if let s = ssid, !s.isEmpty { return "ssid:\(s)" }
        return "net:\(subnet ?? "?")|\(gateway ?? "?")"
    }
}

/// Remembers which devices have been seen on each network, so unfamiliar ones can be flagged.
public struct KnownDevices: Codable, Sendable, Equatable {
    public private(set) var networks: [String: [String: Date]] = [:]
    public init() {}

    /// Marks unfamiliar devices and remembers everything. The first scan of a network is the baseline and flags nothing.
    public mutating func reconcile(_ devices: [NetDevice], networkKey: String, at date: Date = .now) -> [NetDevice] {
        let known = networks[networkKey]
        var next = known ?? [:]
        let out = devices.map { d -> NetDevice in
            var d = d
            let keys = Self.keys(d)
            // Last time this address may have been seen without a name. That entry is used up once the name is known,
            // so a stranger who later gets the same address is still flagged.
            let bareKey = d.ip.map { "ip:\($0)" }
            let wasNameless = bareKey.map { known?[$0] != nil } ?? false
            d.isNew = known != nil && !d.isSelf && !d.isGateway && !wasNameless && !keys.contains { known![$0] != nil }
            // The oldest sighting under any of its keys, so a device keeps its age when it gains a name.
            let since = (keys + [bareKey].compactMap { $0 }).compactMap { known?[$0] }.min() ?? min(d.firstSeen, date)
            d.firstSeen = min(d.firstSeen, since)
            for k in keys where next[k] == nil { next[k] = since }
            if let b = bareKey, !keys.contains(b) { next[b] = nil }
            return d
        }
        networks[networkKey] = next
        return out
    }

    public mutating func forget(networkKey: String) { networks[networkKey] = nil }
    public mutating func forgetAll() { networks = [:] }

    /// An address only identifies a device when nothing better exists, because routers hand addresses out again.
    static func keys(_ d: NetDevice) -> [String] {
        var k: [String] = []
        if let m = d.mac { k.append("mac:\(m)") }
        if let h = d.hostname, !h.isEmpty { k.append("host:\(h.lowercased())") }
        if let n = d.name, !n.isEmpty { k.append("name:\(n.lowercased())") }
        return k.isEmpty ? [d.identityKey] : k
    }
}
