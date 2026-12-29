import Foundation

/// What the person wrote down about one device, and how the app recognises that device again.
public struct DeviceLabel: Codable, Hashable, Sendable, Identifiable {
    public internal(set) var id = UUID()
    public var nickname: String?
    public var note: String?
    /// The person's own, or otherwise expected. Never reported as new.
    public var isTrusted = false
    /// Replaces the kind the app worked out.
    public var kind: DeviceKind?
    /// Identity keys as in `KnownDevices`. Empty while the device has shown nothing but an address.
    public internal(set) var keys: Set<String> = []
    /// Where the device was last recognised. Stands in for its identity when it answers without a name.
    public internal(set) var ip: IPv4?
    /// When it first held that address.
    var heldSince: Date?
    public internal(set) var lastSeen = Date.distantPast
    /// Lowercased. Backs up the address, and is never enough by itself for a device with better keys.
    var shownName: String?

    public init(nickname: String? = nil, note: String? = nil, isTrusted: Bool = false, kind: DeviceKind? = nil) {
        self.nickname = nickname; self.note = note; self.isTrusted = isTrusted; self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        isTrusted = try c.decodeIfPresent(Bool.self, forKey: .isTrusted) ?? false
        // A kind this version does not know must not cost the person their names.
        kind = try c.decodeIfPresent(String.self, forKey: .kind).flatMap(DeviceKind.init(rawValue:))
        keys = try c.decodeIfPresent(Set<String>.self, forKey: .keys) ?? []
        ip = try c.decodeIfPresent(IPv4.self, forKey: .ip)
        heldSince = try c.decodeIfPresent(Date.self, forKey: .heldSince)
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen) ?? .distantPast
        shownName = try c.decodeIfPresent(String.self, forKey: .shownName)
    }

    /// Nothing worth keeping.
    public var isBlank: Bool { nickname == nil && note == nil && !isTrusted && kind == nil }

    public static let maxNickname = 60, maxNote = 500

    /// Trimmed and shortened, with empty text removed.
    public var tidied: DeviceLabel {
        func tidy(_ s: String?, _ limit: Int) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return String(t.prefix(limit))
        }
        var l = self
        l.nickname = tidy(nickname?.split(whereSeparator: \.isNewline).joined(separator: " "), Self.maxNickname)
        l.note = tidy(note, Self.maxNote)
        return l
    }

    var hasStrongKey: Bool { keys.contains(where: DeviceBook.isStrong) }

    /// An address says something only close to the time the device was seen there.
    func held(_ address: IPv4, at date: Date) -> Bool {
        guard ip == address, abs(date.timeIntervalSince(lastSeen)) < KnownDevices.leaseLifetime else { return false }
        return heldSince.map { date >= $0 } ?? true
    }
}

/// Nicknames, notes and trust for the devices of each network. Recognises devices by the same rules as `KnownDevices`.
public struct DeviceBook: Codable, Sendable, Equatable {
    /// For devices heard by the sensor, which have a hardware address and no network of ours.
    public static let airKey = "air"

    /// How long a label can be expected to find its device again.
    public enum Hold: Sendable { case firm, privateAddress, addressOnly }

    struct Network: Codable, Sendable, Equatable {
        private(set) var labels: [UUID: DeviceLabel] = [:]
        /// Every key and every address leads to one label at most.
        private var owners: [String: UUID] = [:]
        private var holders: [IPv4: UUID] = [:]

        init() {}
        init(from decoder: Decoder) throws {
            for l in try decoder.singleValueContainer().decode([DeviceLabel].self) { insert(l) }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(labels.values.sorted { $0.id.uuidString < $1.id.uuidString })
        }

        /// Adds a label whole, except for keys and an address that already belong to another.
        mutating func insert(_ new: DeviceLabel) {
            guard labels[new.id] == nil else { return }
            var l = new
            l.keys = l.keys.filter { owners[$0] == nil }
            if let ip = l.ip, holders[ip] != nil { l.ip = nil; l.heldSince = nil }
            guard !l.keys.isEmpty || l.ip != nil else { return }
            labels[l.id] = l
            for k in l.keys { owners[k] = l.id }
            if let ip = l.ip { holders[ip] = l.id }
        }

        func byKey(_ keys: [String]) -> UUID? { keys.lazy.compactMap { owners[$0] }.first }

        func byAddress(_ d: NetDevice, _ keys: [String]) -> UUID? {
            guard let ip = d.ip, let id = holders[ip], let l = labels[id], l.held(ip, at: d.lastSeen) else { return nil }
            // Nothing to go on but the address, or a device that until now showed nothing else and has just given its name.
            if keys.isEmpty || l.keys.isEmpty { return id }
            // Any other name belongs to someone else, unless one side is known by the very same display name only.
            guard let name = DeviceBook.shownName(d), name == l.shownName else { return nil }
            return l.hasStrongKey && keys.contains(where: DeviceBook.isStrong) ? nil : id
        }

        func find(_ d: NetDevice, byAddress useAddress: Bool) -> UUID? {
            guard !labels.isEmpty, !d.isSelf else { return nil }
            let keys = KnownDevices.identity(d).matching
            return byKey(keys) ?? (useAddress ? byAddress(d, keys) : nil)
        }

        mutating func write(_ text: DeviceLabel, for d: NetDevice, byAddress: Bool) {
            guard let id = find(d, byAddress: byAddress) else {
                var l = DeviceLabel(nickname: text.nickname, note: text.note, isTrusted: text.isTrusted, kind: text.kind)
                l.id = UUID()
                labels[l.id] = l
                absorb(d, into: l.id, takesAddress: byAddress)
                // Without a key or an address it could never be found again.
                if let l = labels[l.id], l.keys.isEmpty, l.ip == nil { labels[l.id] = nil }
                return
            }
            labels[id]?.nickname = text.nickname
            labels[id]?.note = text.note
            labels[id]?.isTrusted = text.isTrusted
            labels[id]?.kind = text.kind
            absorb(d, into: id, takesAddress: byAddress)
        }

        /// Learns what else recognises a device that belongs to this label.
        mutating func absorb(_ d: NetDevice, into id: UUID, takesAddress: Bool = true) {
            guard var l = labels[id], !d.isSelf else { return }
            let keys = KnownDevices.identity(d).matching
            for k in keys where owners[k] == nil && (l.keys.isEmpty || DeviceBook.isStrong(k)) {
                l.keys.insert(k)
                owners[k] = id
            }
            // A saved scan can be older than what is already known.
            if d.lastSeen >= l.lastSeen {
                l.lastSeen = d.lastSeen
                l.shownName = DeviceBook.shownName(d) ?? l.shownName
                if takesAddress, let ip = d.ip, l.ip != ip, holders[ip].flatMap({ labels[$0] }).map({ $0.lastSeen <= d.lastSeen }) ?? true {
                    if let old = l.ip { holders[old] = nil }
                    labels[id] = l
                    release(ip)
                    holders[ip] = id
                    l.ip = ip
                    // A nameless device has been at this address for as long as it has been known.
                    l.heldSince = keys.isEmpty ? min(d.firstSeen, d.lastSeen) : d.lastSeen
                }
            }
            labels[id] = l
        }

        /// Another device has this address now. A label that knew nothing else goes with it.
        mutating func release(_ ip: IPv4) {
            guard let id = holders.removeValue(forKey: ip) else { return }
            labels[id]?.ip = nil
            labels[id]?.heldSince = nil
            if labels[id]?.keys.isEmpty == true { labels[id] = nil }
        }

        mutating func remove(_ id: UUID) {
            guard let l = labels.removeValue(forKey: id) else { return }
            for k in l.keys { owners[k] = nil }
            if let ip = l.ip { holders[ip] = nil }
        }

        mutating func learn(_ devices: [NetDevice]) {
            guard !labels.isEmpty else { return }
            let found = devices.filter { !$0.isSelf }.map { (device: $0, keys: KnownDevices.identity($0).matching) }
            var claimed: Set<UUID> = [], settled: Set<Int> = []
            // Hardware addresses come first, because two devices can call themselves the same.
            for hardware in [true, false] {
                for (i, f) in found.enumerated() where !settled.contains(i) {
                    guard let id = byKey(f.keys.filter { $0.hasPrefix("mac:") == hardware }), claimed.insert(id).inserted else { continue }
                    settled.insert(i)
                    absorb(f.device, into: id)
                }
            }
            for (i, f) in found.enumerated() where !settled.contains(i) {
                if byKey(f.keys) == nil, let id = byAddress(f.device, f.keys), claimed.insert(id).inserted {
                    absorb(f.device, into: id)
                } else if !f.keys.isEmpty, let ip = f.device.ip, let id = holders[ip], !claimed.contains(id) {
                    release(ip)
                }
            }
            for d in devices where d.isSelf { if let ip = d.ip { release(ip) } }
        }
    }

    private(set) var networks: [String: Network] = [:]
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        networks = try c.decodeIfPresent([String: Network].self, forKey: .networks) ?? [:]
    }

    /// Cheap enough to call for every row of a list. `byAddress` false leaves out devices recognised by nothing but their address.
    public func label(for d: NetDevice, networkKey: String, byAddress: Bool = true) -> DeviceLabel? {
        guard let n = networks[networkKey] else { return nil }
        return n.find(d, byAddress: byAddress).flatMap { n.labels[$0] }
    }

    /// Takes the nickname, note, trust and kind from `label`. A blank label removes what was there. This phone cannot be labelled.
    public mutating func setLabel(_ label: DeviceLabel, for d: NetDevice, networkKey: String, byAddress: Bool = true) {
        let text = label.tidied
        guard !text.isBlank else { removeLabel(for: d, networkKey: networkKey, byAddress: byAddress); return }
        guard !d.isSelf else { return }
        networks[networkKey, default: Network()].write(text, for: d, byAddress: byAddress)
        dropIfEmpty(networkKey)
    }

    public mutating func removeLabel(for d: NetDevice, networkKey: String, byAddress: Bool = true) {
        guard let id = networks[networkKey]?.find(d, byAddress: byAddress) else { return }
        networks[networkKey]?.remove(id)
        dropIfEmpty(networkKey)
    }

    /// Call with the devices of a finished scan of this network, so that labels follow their devices to new addresses and names.
    public mutating func learn(_ devices: [NetDevice], networkKey: String) {
        networks[networkKey]?.learn(devices)
        dropIfEmpty(networkKey)
    }

    /// Carries labels over to a better key, once a network's name is learned. Labels already there keep their keys.
    public mutating func move(from old: String, to new: String) {
        guard old != new, let n = networks.removeValue(forKey: old) else { return }
        guard networks[new] != nil else { networks[new] = n; return }
        for l in n.labels.values.sorted(by: { $0.lastSeen > $1.lastSeen }) { networks[new]?.insert(l) }
    }

    public func hasLabels(networkKey: String) -> Bool { networks[networkKey] != nil }

    /// `label` is the one the device already has, if any.
    public static func hold(on d: NetDevice, label: DeviceLabel? = nil) -> Hold {
        let keys = KnownDevices.identity(d).matching + Array(label?.keys ?? [])
        if keys.isEmpty { return .addressOnly }
        let isPrivate = keys.allSatisfy { k in k.hasPrefix("mac:") && MACAddress(String(k.dropFirst(4)))?.isRandomized == true }
        return isPrivate ? .privateAddress : .firm
    }

    private mutating func dropIfEmpty(_ key: String) { if networks[key]?.labels.isEmpty == true { networks[key] = nil } }

    static func isStrong(_ key: String) -> Bool { !key.hasPrefix("name:") }
    static func shownName(_ d: NetDevice) -> String? { d.name.flatMap { $0.isEmpty ? nil : $0.lowercased() } }
}

extension NetDevice {
    /// A copy for showing or exporting, with what the person wrote about it. Trusted devices are never new.
    public func labelled(_ label: DeviceLabel?) -> NetDevice {
        guard let l = label else { return self }
        var d = self
        d.nickname = l.nickname
        d.note = l.note
        d.isTrusted = l.isTrusted
        if let k = l.kind { d.kind = k }
        if l.isTrusted { d.isNew = false }
        return d
    }
}

extension ScanRecord {
    /// A copy with every device labelled by `find`.
    public func labelled(_ find: (NetDevice) -> DeviceLabel?) -> ScanRecord {
        var r = self
        r.devices = devices.map { $0.labelled(find($0)) }
        r.accessPoints = accessPoints.map { ap in
            var ap = ap
            ap.clients = ap.clients.map { $0.labelled(find($0)) }
            return ap
        }
        return r
    }
}
