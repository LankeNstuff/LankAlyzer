import Foundation

/// An invented neighbourhood and home for trying the app without a sensor or a network. Everything here is fictional.
/// The same seed always plays out the same way.
public struct DemoAir: Sendable {
    struct Network: Sendable {
        let bssid: MACAddress, ssid: String?, channel: Int, band: Band, width: Int, rssi: Double, security: Security
        var revealed: String? = nil
    }
    struct Client: Sendable { let network: Int, mac: MACAddress, rssi: Double, appears: Double, rate: Double }

    static let revealAfter = 20.0
    let networks: [Network]
    let clients: [Client]
    private var random: DemoRandom
    private var drift: [Double]
    private var clientDrift: [Double]
    private var elapsed = 0.0, nextStatus = 0.0
    private var hasRevealed = false

    public init(seed: UInt64 = 7) {
        var rng = DemoRandom(state: seed)
        func mac(_ s: String) -> MACAddress { MACAddress(s)! }
        let nets: [Network] = [
            Network(bssid: DemoHome.bssid, ssid: DemoHome.ssid, channel: 44, band: .ghz5, width: 80, rssi: -48, security: .wpa2wpa3),
            Network(bssid: mac("24:A4:3C:5E:10:22"), ssid: DemoHome.ssid, channel: 6, band: .ghz24, width: 20, rssi: -44, security: .wpa2wpa3),
            Network(bssid: mac("24:A4:3C:5E:10:23"), ssid: DemoHome.ssid, channel: 37, band: .ghz6, width: 160, rssi: -58, security: .wpa3),
            Network(bssid: mac("00:31:92:7A:41:08"), ssid: "Moth & Ladder", channel: 1, band: .ghz24, width: 20, rssi: -63, security: .wpa2),
            Network(bssid: mac("00:31:92:7A:41:09"), ssid: "Moth & Ladder", channel: 149, band: .ghz5, width: 80, rssi: -71, security: .wpa2),
            Network(bssid: mac("00:24:B2:90:3C:D1"), ssid: "Tin Teapot", channel: 11, band: .ghz24, width: 20, rssi: -69, security: .wpa),
            Network(bssid: mac("00:0B:86:E3:77:40"), ssid: "Second Moon Cafe", channel: 6, band: .ghz24, width: 20, rssi: -76, security: .open),
            Network(bssid: mac("00:17:31:B4:08:6C"), ssid: "Owl Post Office", channel: 36, band: .ghz5, width: 160, rssi: -73, security: .wpa3),
            Network(bssid: mac("08:F0:1E:2D:95:30"), ssid: "Velvet Toaster", channel: 48, band: .ghz5, width: 80, rssi: -79, security: .wpa2wpa3),
            Network(bssid: mac("18:90:88:61:0F:A2"), ssid: "Cloud Drawer", channel: 101, band: .ghz6, width: 160, rssi: -80, security: .wpa3),
            Network(bssid: mac("08:A6:F7:3B:C2:14"), ssid: "Giraffe Lamp Setup", channel: 11, band: .ghz24, width: 20, rssi: -82, security: .open),
            Network(bssid: mac("08:96:D7:44:1E:B0"), ssid: nil, channel: 100, band: .ghz5, width: 80, rssi: -66, security: .wpa2, revealed: "Attic Observatory"),
            Network(bssid: mac("00:19:E0:0D:62:F7"), ssid: nil, channel: 1, band: .ghz24, width: 20, rssi: -74, security: .wpa2),
            Network(bssid: mac("02:0B:86:E3:77:48"), ssid: nil, channel: 157, band: .ghz5, width: 40, rssi: -84, security: .enterprise),
        ]
        // nil stands for a private address, which is what most phones use.
        let makers: [(Int, [String?])] = [
            (0, ["FC:FC:48", nil, nil, "00:0A:27", "60:F6:20", nil]), (1, ["08:A6:F7", "EC:B5:FA", "00:80:77", "00:0E:58"]),
            (2, [nil, "00:E4:21"]), (3, ["10:D9:A2", nil, "08:7B:0F"]), (4, [nil, "00:13:77"]), (5, ["00:1C:BE", "88:A2:9E"]),
            (6, [nil, nil, nil, "04:C8:07"]), (7, ["00:16:CB", nil]), (8, ["60:92:C8", nil]), (9, [nil]), (10, ["00:FB:4A"]),
            (11, ["00:12:3F", nil]), (12, ["00:07:AB"]),
        ]
        var list: [Client] = []
        for (n, prefixes) in makers {
            for prefix in prefixes {
                var b = (0 ..< 6).map { _ in UInt8.random(in: 0 ... 255, using: &rng) }
                if let p = prefix {
                    b.replaceSubrange(0 ..< 3, with: p.split(separator: ":").map { UInt8($0, radix: 16)! })
                } else {
                    b[0] = b[0] & 0xFC | 0x02
                }
                list.append(Client(network: n, mac: MACAddress(bytes: b)!,
                                   rssi: nets[n].rssi - Double.random(in: 2 ... 14, using: &rng),
                                   appears: Double(list.count) * 0.4, rate: Double.random(in: 0.15 ... 1.2, using: &rng)))
            }
        }
        networks = nets
        clients = list
        drift = nets.map { _ in 0 }
        clientDrift = list.map { _ in 0 }
        random = rng
    }

    /// Everything a sensor would have reported during the next `seconds`. While focused, only that network is heard, and more often.
    public mutating func advance(by seconds: Double, focus: MACAddress? = nil) -> [SensorProtocol.Event] {
        let first = elapsed == 0
        elapsed += seconds
        var rng = random
        defer { random = rng }
        var out: [SensorProtocol.Event] = []
        func heard(_ perSecond: Double) -> Bool { Double.random(in: 0 ..< 1, using: &rng) < perSecond * seconds }
        func step(_ d: Double) -> Double {
            d * (1 - min(0.25 * seconds, 1)) + Double.random(in: -2.2 ... 2.2, using: &rng) * min(seconds, 1).squareRoot()
        }

        for (i, n) in networks.enumerated() {
            drift[i] = step(drift[i])
            guard focus == nil || focus == n.bssid, first || heard(focus == nil ? 1.5 : 4) else { continue }
            out.append(.accessPoint(bssid: n.bssid, ssid: n.ssid, channel: n.channel, band: n.band, widthMHz: n.width,
                                    rssi: min(Int((n.rssi + drift[i]).rounded()), -25), security: n.security))
        }
        for (i, c) in clients.enumerated() {
            clientDrift[i] = step(clientDrift[i])
            let b = networks[c.network].bssid
            guard elapsed >= c.appears, focus == nil || focus == b, heard(focus == nil ? c.rate : c.rate * 4) else { continue }
            out.append(.client(bssid: b, mac: c.mac, rssi: Int((c.rssi + clientDrift[i]).rounded()), frames: Int.random(in: 1 ... 60, using: &rng)))
        }
        if !hasRevealed, elapsed >= Self.revealAfter, let n = networks.first(where: { $0.revealed != nil }), let name = n.revealed,
           focus == nil || focus == n.bssid {
            hasRevealed = true
            out.append(.reveal(bssid: n.bssid, ssid: name))
        }
        if elapsed >= nextStatus {
            nextStatus = elapsed + 5
            let ch = networks.first { $0.bssid == focus }?.channel ?? networks[Int.random(in: 0 ..< networks.count, using: &rng)].channel
            out.append(.status(channel: ch, batteryPercent: max(5, 84 - Int(elapsed / 120)), firmware: "Demo 1.0"))
        }
        return out
    }
}

/// The invented network the demo pretends this phone has joined.
public enum DemoHome {
    public static let ssid = "Paper Lantern"
    public static let bssid = MACAddress("24:A4:3C:5E:10:21")!
    public static let phone = IPv4("192.168.50.23")!
    public static let gateway = IPv4("192.168.50.1")!
    public static let prefix = 24
    public static let newDevices: Set<IPv4> = [IPv4("192.168.50.64")!, IPv4("192.168.50.71")!]

    public struct Sighting: Sendable {
        public let ip: IPv4, name: String?, hostname: String?, model: String?, mac: MACAddress?
        public let services: [String], ports: [Int], latencyMs: Double?
        /// How the device was noticed in this scan.
        public let sources: [DiscoverySource]

        public func apply(to m: inout DeviceMerger, at date: Date = .now) {
            for s in sources {
                m.update(ip: ip, source: s, name: name, hostname: hostname, model: model, mac: mac, services: services,
                         openPorts: ports, latencyMs: latencyMs, at: date)
            }
        }
    }

    private struct Row {
        let ip: String, name: String?, host: String?, model: String?, mac: String?, services: [String], ports: [Int], ms: Double
        init(_ ip: String, _ name: String?, _ host: String?, _ model: String?, _ mac: String?, _ services: [String], _ ports: [Int], _ ms: Double) {
            self.ip = ip; self.name = name; self.host = host; self.model = model; self.mac = mac
            self.services = services; self.ports = ports; self.ms = ms
        }
    }
    private static let rows: [Row] = [
        Row("192.168.50.1", nil, "lantern-router.lan", nil, nil, [], [53, 80, 443], 2.4),
        Row("192.168.50.23", "This iPhone", nil, nil, nil, [], [], 0.2),
        Row("192.168.50.30", "Reading Nook", "Reading-Nook.local", "AudioAccessory6,1", "FC:FC:48:2B:90:11",
            ["_airplay._tcp", "_raop._tcp", "_companion-link._tcp", "_hap._tcp"], [7000], 6.1),
        Row("192.168.50.12", "Moss's MacBook", "Mosss-MacBook.local", "Mac15,3", "00:16:CB:71:0C:5E",
            ["_airplay._tcp", "_companion-link._tcp", "_smb._tcp"], [445, 7000], 8.3),
        Row("192.168.50.31", "Lounge TV", "Lounge-TV.local", "AppleTV14,1", "00:0A:27:5D:33:A8",
            ["_airplay._tcp", "_companion-link._tcp", "_raop._tcp"], [7000], 4.7),
        Row("192.168.50.40", "Paper Dragon", "PAPERDRAGON.local", "Paper Dragon Laser 9", "00:80:77:4E:21:07",
            ["_http._tcp", "_ipp._tcp", "_pdl-datastream._tcp"], [80, 443, 631, 9100], 11.9),
        Row("192.168.50.33", "Kitchen", "Sonos-Kitchen.local", nil, "60:F6:20:18:AC:52",
            ["_airplay._tcp", "_sonos._tcp", "_spotify-connect._tcp"], [7000], 7.4),
        Row("192.168.50.45", "Hallway bridge", "hallway-bridge.local", nil, "EC:B5:FA:0D:77:3C", ["_hap._tcp", "_hue._tcp"], [80, 443], 5.2),
        Row("192.168.50.64", "Mystery Teacup", "mystery-teacup.local", nil, "08:A6:F7:95:E0:1B", ["_esphomelib._tcp"], [80], 38.6),
        Row("192.168.50.20", "Shoebox", "shoebox.local", nil, "88:A2:9E:3A:44:D0", ["_nfs._tcp", "_smb._tcp", "_ssh._tcp"], [22, 80, 445], 3.0),
        Row("192.168.50.71", "Fern's iPad", "Ferns-iPad.local", "iPad14,3", nil, ["_companion-link._tcp"], [62078], 52.8),
        Row("192.168.50.52", nil, "playstation-5.lan", nil, nil, [], [], 9.7),
        Row("192.168.50.58", nil, "porch-camera.lan", nil, nil, [], [80, 554], 24.5),
        Row("192.168.50.77", nil, nil, nil, nil, [], [], 88.2),
    ]

    /// In the order they turn up. A passive scan misses devices that do not announce themselves, and learns no ports or latency.
    public static func sightings(mode: ScanMode) -> [Sighting] {
        rows.compactMap { r in
            let ip = IPv4(r.ip)!, announces = !r.services.isEmpty, system = ip == phone || ip == gateway
            let mac = r.mac.flatMap { MACAddress($0) }
            if mode == .passive {
                guard announces || system else { return nil }
                return Sighting(ip: ip, name: r.name, hostname: announces ? r.host : nil, model: r.model, mac: mac,
                                services: r.services, ports: [], latencyMs: nil, sources: [system ? .system : .bonjour])
            }
            var from: [DiscoverySource] = system ? [.system] : []
            if announces { from.append(.bonjour) }
            if ip != phone { from.append(.ping) }
            if !r.ports.isEmpty { from.append(.tcp) }
            if r.host?.hasSuffix(".lan") == true { from.append(.dns) }
            return Sighting(ip: ip, name: r.name, hostname: r.host, model: r.model, mac: mac,
                            services: r.services, ports: r.ports, latencyMs: ip == phone ? nil : r.ms, sources: from)
        }
    }
}

/// Signal, traffic and latency for the live graphs.
public struct DemoSignals: Sendable {
    private var random: DemoRandom
    private var rssi = 0.0, burst = 0.0
    public init(seed: UInt64 = 11) { random = DemoRandom(state: seed) }

    public mutating func reading(at date: Date) -> WiFiReading {
        rssi = rssi * 0.85 + Double.random(in: -3 ... 3, using: &random)
        let level = Int((-52 + rssi).rounded())
        return WiFiReading(date: date, ssid: DemoHome.ssid, bssid: DemoHome.bssid, rssi: level, noise: -94 + Int.random(in: -1 ... 1, using: &random),
                           channel: 44, band: .ghz5, txMbps: level > -53 ? 1201 : 1080.5, rxMbps: level > -51 ? 1201 : 864.8, standard: "802.11ax",
                           localIP: DemoHome.phone.description)
    }

    /// Megabits per second.
    public mutating func traffic() -> (down: Double, up: Double) {
        if Double.random(in: 0 ..< 1, using: &random) < 0.07 { burst = Double.random(in: 40 ... 180, using: &random) }
        burst *= 0.78
        let down = 1.2 + burst + Double.random(in: 0 ... 2.5, using: &random)
        return (down, down * 0.06 + Double.random(in: 0.1 ... 0.9, using: &random))
    }

    /// Milliseconds, or nil for a lost ping.
    public mutating func latency() -> Double? {
        let r = Double.random(in: 0 ..< 1, using: &random)
        if r < 0.015 { return nil }
        return r > 0.95 ? Double.random(in: 18 ... 46, using: &random) : Double.random(in: 2.6 ... 7.5, using: &random)
    }
}

struct DemoRandom: RandomNumberGenerator, Sendable {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
