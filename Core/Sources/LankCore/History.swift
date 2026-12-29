import Foundation

public enum NetworkIdentity {
    public static func key(ssid: String?, subnet: String?, gateway: String?) -> String {
        if let s = ssid, !s.isEmpty { return "ssid:\(s)" }
        return "net:\(subnet ?? "?")|\(gateway ?? "?")"
    }
}

/// Remembers which devices have been seen on each network, so unfamiliar ones can be flagged.
///
/// A device is known by its hardware address or hostname, or by its display name when it has neither.
/// One that shows nothing but an address is judged by whether that address was in use here lately,
/// because a sleeping phone often answers a ping without giving its name.
public struct KnownDevices: Codable, Sendable, Equatable {
    struct Lease: Codable, Sendable, Equatable { var since: Date, last: Date }
    struct Network: Codable, Sendable, Equatable {
        var seen: [String: Date] = [:]
        /// Addresses held by named devices.
        var leases: [String: Lease] = [:]
    }
    private(set) var networks: [String: Network] = [:]
    static let leaseLifetime: TimeInterval = 7 * 86400
    public init() {}

    /// Marks unfamiliar devices and remembers everything. The first scan of a network is the baseline and flags nothing.
    public mutating func reconcile(_ devices: [NetDevice], networkKey: String, at date: Date = .now) -> [NetDevice] {
        let known = networks[networkKey]
        var next = known ?? Network()
        let out = devices.map { d -> NetDevice in
            // This phone often goes by just "iPhone". Remembering that would vouch for every stranger's iPhone.
            guard !d.isSelf else { return d }
            var d = d
            let id = Self.identity(d), bare = d.ip.map { "ip:\($0)" }
            let lease = bare.flatMap { known?.leases[$0] }.flatMap { date.timeIntervalSince($0.last) < Self.leaseLifetime ? $0 : nil }
            var since = id.matching.compactMap { known?.seen[$0] }.min()
            if id.matching.isEmpty { since = [bare.flatMap { known?.seen[$0] }, lease?.since].compactMap { $0 }.min() }
            else if let b = bare, let nameless = known?.seen[b] {
                // The device at this address has now given its name. The address entry is used up,
                // so a stranger who later gets the same address is still flagged.
                since = min(since ?? nameless, nameless)
                next.seen[b] = nil
            }
            d.isNew = known != nil && since == nil && !d.isGateway
            let first = min(since ?? date, d.firstSeen, date)
            d.firstSeen = first
            if id.matching.isEmpty {
                if let b = bare {
                    if lease != nil { next.leases[b]?.last = date } else { next.seen[b] = next.seen[b] ?? first }
                }
            } else {
                for k in id.stored { next.seen[k] = min(next.seen[k] ?? first, first) }
                if let b = bare { next.leases[b] = Lease(since: first, last: date) }
            }
            return d
        }
        networks[networkKey] = next
        return out
    }

    /// Many homes use the same addresses. When plenty of devices are known here and none of several found match,
    /// this is almost certainly a different place with the same addressing.
    public func looksLikeAnotherPlace(_ devices: [NetDevice], networkKey: String) -> Bool {
        guard let known = networks[networkKey] else { return false }
        let found = devices.filter { !$0.isSelf && !$0.isGateway }.map { Self.identity($0).matching }.filter { !$0.isEmpty }
        return known.leases.count >= 3 && found.count >= 3 && !found.contains { $0.contains { known.seen[$0] != nil } }
    }

    /// Carries what is known over to a better key, once a network's name is learned.
    public mutating func move(from old: String, to new: String) {
        guard old != new, networks[new] == nil, let n = networks.removeValue(forKey: old) else { return }
        networks[new] = n
    }
    public func knows(networkKey: String) -> Bool { networks[networkKey] != nil }
    public mutating func forget(networkKey: String) { networks[networkKey] = nil }
    public mutating func forgetAll() { networks = [:] }

    /// `matching` keys can recognise the device. `stored` ones also include its display name, for a later scan that hears only that.
    static func identity(_ d: NetDevice) -> (matching: [String], stored: [String]) {
        var strong: [String] = []
        if let m = d.mac { strong.append("mac:\(m)") }
        if let h = hostLabel(d) { strong.append("host:\(h)") }
        let name = d.name.flatMap { $0.isEmpty ? nil : "name:\($0.lowercased())" }
        return (strong.isEmpty ? [name].compactMap { $0 } : strong, strong + [name].compactMap { $0 })
    }

    /// "TV.local" and "tv.lan" are the same device heard two ways. Names a router makes from the address say nothing.
    static func hostLabel(_ d: NetDevice) -> String? {
        guard let h = d.hostname?.lowercased().split(separator: ".").first.map(String.init), !h.isEmpty, Int(h) == nil else { return nil }
        if let ip = d.ip?.description, h.contains(ip.replacingOccurrences(of: ".", with: "-")) { return nil }
        return h
    }
}
