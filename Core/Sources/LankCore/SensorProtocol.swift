import Foundation

/// Messages exchanged with an optional passive Wi-Fi sensor over Bluetooth LE. See docs/SENSOR_PROTOCOL.md.
/// Each notification carries exactly one message. Multi-byte integers are little-endian.
public enum SensorProtocol {
    public static let serviceUUID = "7C1A0001-5B6E-4C41-9D2F-4C414E4B0001"
    /// Sensor → phone, notify.
    public static let eventsUUID = "7C1A0002-5B6E-4C41-9D2F-4C414E4B0001"
    /// Phone → sensor, write.
    public static let controlUUID = "7C1A0003-5B6E-4C41-9D2F-4C414E4B0001"

    public enum Event: Equatable, Sendable {
        /// ssid is nil when the beacon hides it.
        case accessPoint(bssid: MACAddress, ssid: String?, channel: Int, band: Band, widthMHz: Int, rssi: Int, security: Security)
        case client(bssid: MACAddress, mac: MACAddress, rssi: Int, frames: Int)
        /// A hidden network's name, overheard while a device joined it.
        case reveal(bssid: MACAddress, ssid: String)
        case status(channel: Int, batteryPercent: Int?, firmware: String)
    }

    public enum Command: Equatable, Sendable {
        case scanAll
        case focus(bssid: MACAddress, channel: Int, band: Band)
        case stop
    }

    static let widths = [20, 40, 80, 160, 320]

    public static func decode(_ data: Data) -> Event? {
        var r = Reader(b: [UInt8](data))
        switch r.u8() {
        case 0x01:
            guard let mac = r.mac(), let ch = r.u8(), let b = r.u8(), let band = band(b), let w = r.u8(), Int(w) < widths.count,
                  let rssi = r.i8(), let sec = r.u8(), let name = r.string() else { return nil }
            // Some routers hide a name by zero-filling it rather than leaving it empty.
            let hidden = name.utf8.allSatisfy { $0 == 0 }
            return .accessPoint(bssid: mac, ssid: hidden ? nil : name, channel: Int(ch), band: band, widthMHz: widths[Int(w)], rssi: rssi, security: Security(rawValue: sec) ?? .unknown)
        case 0x02:
            guard let a = r.mac(), let m = r.mac(), let rssi = r.i8(), let f = r.u16(), !m.isMulticast else { return nil }
            return .client(bssid: a, mac: m, rssi: rssi, frames: Int(f))
        case 0x03:
            guard let ch = r.u8(), let bat = r.u8(), let fw = r.string() else { return nil }
            return .status(channel: Int(ch), batteryPercent: bat > 100 ? nil : Int(bat), firmware: fw)
        case 0x04:
            guard let a = r.mac(), let s = r.string(), !s.utf8.allSatisfy({ $0 == 0 }) else { return nil }
            return .reveal(bssid: a, ssid: s)
        default: return nil
        }
    }

    public static func encode(_ e: Event) -> Data {
        var o: [UInt8] = []
        func str(_ s: String, _ cap: Int) { let u = Array(s.utf8.prefix(cap)); o.append(UInt8(u.count)); o += u }
        switch e {
        case let .accessPoint(b, ssid, ch, band, w, rssi, sec):
            o = [0x01] + b.bytes + [UInt8(clamping: ch), code(band), UInt8(widths.firstIndex(of: w) ?? 0), UInt8(bitPattern: Int8(clamping: rssi)), sec.rawValue]
            str(ssid ?? "", 32)
        case let .client(b, m, rssi, f):
            let n = UInt16(clamping: f)
            o = [0x02] + b.bytes + m.bytes + [UInt8(bitPattern: Int8(clamping: rssi)), UInt8(n & 255), UInt8(n >> 8)]
        case let .status(ch, bat, fw):
            o = [0x03, UInt8(clamping: ch), bat.map { UInt8(clamping: $0) } ?? 255]
            str(fw, 32)
        case let .reveal(b, s):
            o = [0x04] + b.bytes
            str(s, 32)
        }
        return Data(o)
    }

    public static func encode(_ c: Command) -> Data {
        switch c {
        case .scanAll: return Data([0x10])
        case let .focus(b, ch, band): return Data([0x11] + b.bytes + [UInt8(clamping: ch), code(band)])
        case .stop: return Data([0x12])
        }
    }

    static func band(_ b: UInt8) -> Band? { [0: Band.ghz24, 1: .ghz5, 2: .ghz6][b] }
    static func code(_ b: Band) -> UInt8 { b == .ghz24 ? 0 : b == .ghz5 ? 1 : 2 }

    struct Reader {
        var b: [UInt8]; var i = 0
        mutating func u8() -> UInt8? { guard i < b.count else { return nil }; defer { i += 1 }; return b[i] }
        mutating func i8() -> Int? { u8().map { Int(Int8(bitPattern: $0)) } }
        mutating func u16() -> UInt16? { guard let l = u8(), let h = u8() else { return nil }; return UInt16(l) | UInt16(h) << 8 }
        mutating func mac() -> MACAddress? { guard i + 6 <= b.count else { return nil }; defer { i += 6 }; return MACAddress(bytes: Array(b[i ..< i + 6])) }
        mutating func string() -> String? {
            guard let n = u8(), i + Int(n) <= b.count else { return nil }
            defer { i += Int(n) }
            return String(decoding: b[i ..< i + Int(n)], as: UTF8.self)
        }
    }
}

/// Builds the nearby-network list from a stream of sensor events.
public struct AirState: Sendable {
    public private(set) var accessPoints: [MACAddress: AccessPoint] = [:]
    public private(set) var status: (channel: Int, battery: Int?, firmware: String)?
    /// Anyone can broadcast made-up networks and devices, so both lists are bounded.
    static let maxAccessPoints = 600, maxClients = 250
    public init() {}

    /// Forgets networks that have not been heard since `date`.
    public mutating func prune(before date: Date) {
        accessPoints = accessPoints.filter { $0.value.lastSeen >= date }
    }

    public mutating func apply(_ e: SensorProtocol.Event, at now: Date = .now) {
        switch e {
        case let .accessPoint(b, ssid, ch, band, w, rssi, sec):
            guard accessPoints[b] != nil || accessPoints.count < Self.maxAccessPoints else { return }
            var ap = accessPoints[b] ?? AccessPoint(bssid: b, ssid: ssid, isHidden: ssid == nil, channel: ch, band: band, widthMHz: w, rssi: rssi, security: sec, firstSeen: now)
            if let s = ssid { ap.ssid = s; ap.isHidden = false }
            ap.channel = ch; ap.band = band; ap.widthMHz = w; ap.rssi = rssi; ap.security = sec; ap.lastSeen = now
            accessPoints[b] = ap
        case let .client(b, m, rssi, frames):
            guard var ap = accessPoints[b], m != b else { return }
            if let i = ap.clients.firstIndex(where: { $0.mac == m }) {
                ap.clients[i].rssi = rssi
                ap.clients[i].frames = (ap.clients[i].frames ?? 0) + frames
                ap.clients[i].lastSeen = now
            } else {
                if ap.clients.count >= Self.maxClients, let i = ap.clients.indices.min(by: { ap.clients[$0].lastSeen < ap.clients[$1].lastSeen }) {
                    ap.clients.remove(at: i)
                }
                let v = VendorDB.shared.vendor(for: m)
                ap.clients.append(NetDevice(id: m.description, mac: m, vendor: v,
                                            kind: Classifier.kind(name: nil, hostname: nil, model: nil, vendor: v, services: [], ports: [], isGateway: false),
                                            rssi: rssi, frames: frames, sources: [.sensor], firstSeen: now, lastSeen: now))
            }
            accessPoints[b] = ap
        case let .reveal(b, s):
            accessPoints[b]?.ssid = s
        case let .status(ch, bat, fw):
            status = (ch, bat, fw)
        }
    }

    /// Strongest first.
    public var sorted: [AccessPoint] { accessPoints.values.sorted { ($1.rssi, $0.bssid) < ($0.rssi, $1.bssid) } }
}
