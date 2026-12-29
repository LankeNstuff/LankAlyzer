import Foundation

public enum ScanMode: String, Codable, CaseIterable, Sendable {
    case passive, active
}

public enum DiscoverySource: String, Codable, CaseIterable, Sendable {
    case bonjour = "Bonjour", ping = "Ping", tcp = "TCP", dns = "DNS", sensor = "Sensor", system = "System"
}

public enum DeviceKind: String, Codable, CaseIterable, Sendable {
    case router = "Router", phone = "Phone", tablet = "Tablet", computer = "Computer", tv = "TV", speaker = "Speaker",
         printer = "Printer", camera = "Camera", smartHome = "Smart home", storage = "Storage", console = "Console",
         watch = "Watch", unknown = "Unknown"

    public var symbol: String {
        switch self {
        case .router: return "wifi.router"
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .computer: return "laptopcomputer"
        case .tv: return "tv"
        case .speaker: return "hifispeaker"
        case .printer: return "printer"
        case .camera: return "web.camera"
        case .smartHome: return "lightbulb"
        case .storage: return "externaldrive"
        case .console: return "gamecontroller"
        case .watch: return "applewatch"
        case .unknown: return "questionmark.square.dashed"
        }
    }
}

/// A client: a device on the joined network, or a transmitter the sensor saw talking to an access point.
public struct NetDevice: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var ip: IPv4?
    public var mac: MACAddress?
    public var name: String?
    public var hostname: String?
    public var model: String?
    public var vendor: String?
    public var kind: DeviceKind
    public var services: [String]
    public var openPorts: [Int]
    public var latencyMs: Double?
    public var rssi: Int?
    public var frames: Int?
    public var isGateway: Bool
    public var isSelf: Bool
    public var isNew: Bool
    public var sources: Set<DiscoverySource>
    public var firstSeen: Date
    public var lastSeen: Date
    /// What the person wrote, filled in by `labelled(_:)` for showing and exporting. `DeviceBook` holds the original.
    public var nickname: String?
    public var note: String?
    public var isTrusted: Bool?

    public init(id: String, ip: IPv4? = nil, mac: MACAddress? = nil, name: String? = nil, hostname: String? = nil,
                model: String? = nil, vendor: String? = nil, kind: DeviceKind = .unknown, services: [String] = [],
                openPorts: [Int] = [], latencyMs: Double? = nil, rssi: Int? = nil, frames: Int? = nil,
                isGateway: Bool = false, isSelf: Bool = false, isNew: Bool = false,
                sources: Set<DiscoverySource> = [], firstSeen: Date = .now, lastSeen: Date = .now) {
        self.id = id; self.ip = ip; self.mac = mac; self.name = name; self.hostname = hostname; self.model = model
        self.vendor = vendor; self.kind = kind; self.services = services; self.openPorts = openPorts
        self.latencyMs = latencyMs; self.rssi = rssi; self.frames = frames; self.isGateway = isGateway
        self.isSelf = isSelf; self.isNew = isNew; self.sources = sources; self.firstSeen = firstSeen; self.lastSeen = lastSeen
    }

    /// The device's own name, or the best description of it.
    public var displayName: String {
        if let n = name, !n.isEmpty { return n }
        if let h = hostname, !h.isEmpty { return h.hasSuffix(".local") ? String(h.dropLast(6)) : h }
        if isGateway { return "Router" }
        if let v = vendor { return "\(v) device" }
        if mac?.isRandomized == true { return "Private address" }
        return "Unnamed device"
    }

    /// Stable across DHCP changes where possible; used to decide whether a device has been seen before.
    public var identityKey: String {
        if let m = mac, !m.isRandomized { return "mac:\(m)" }
        if let h = hostname, !h.isEmpty { return "host:\(h.lowercased())" }
        if let n = name, !n.isEmpty { return "name:\(n.lowercased())" }
        if let m = mac { return "mac:\(m)" }
        return "ip:\(ip?.description ?? id)"
    }
}

public enum Security: UInt8, Codable, CaseIterable, Sendable {
    case unknown = 0, open = 1, wep = 2, wpa = 3, wpa2 = 4, wpa2wpa3 = 5, wpa3 = 6, enterprise = 7, owe = 8

    public var label: String {
        switch self {
        case .unknown: return "Unknown"
        case .open: return "Open"
        case .wep: return "WEP"
        case .wpa: return "WPA"
        case .wpa2: return "WPA2"
        case .wpa2wpa3: return "WPA2/WPA3"
        case .wpa3: return "WPA3"
        case .enterprise: return "Enterprise"
        case .owe: return "Enhanced Open"
        }
    }
    public var isWeak: Bool { self == .open || self == .wep || self == .wpa }
}

/// A network heard by the sensor.
public struct AccessPoint: Identifiable, Codable, Hashable, Sendable {
    public var bssid: MACAddress
    /// nil while a hidden network's name is still unknown.
    public var ssid: String?
    /// True when beacons do not carry the name, even if a client has since revealed it.
    public var isHidden: Bool
    public var channel: Int
    public var band: Band
    public var widthMHz: Int
    public var rssi: Int
    public var security: Security
    public var firstSeen: Date
    public var lastSeen: Date
    public var clients: [NetDevice]

    public var id: MACAddress { bssid }

    public init(bssid: MACAddress, ssid: String?, isHidden: Bool, channel: Int, band: Band, widthMHz: Int = 20, rssi: Int,
                security: Security, firstSeen: Date = .now, lastSeen: Date = .now, clients: [NetDevice] = []) {
        self.bssid = bssid; self.ssid = ssid; self.isHidden = isHidden; self.channel = channel; self.band = band
        self.widthMHz = widthMHz; self.rssi = rssi; self.security = security
        self.firstSeen = firstSeen; self.lastSeen = lastSeen; self.clients = clients
    }

    public var displayName: String { ssid.flatMap { $0.isEmpty ? nil : $0 } ?? "Hidden network" }
    public var vendor: String? { VendorDB.shared.vendor(for: bssid) }
}

/// One set of radio details for the joined network, delivered by Apple's Shortcuts app.
public struct WiFiReading: Codable, Hashable, Sendable, Identifiable {
    public var date: Date
    public var ssid: String?
    public var bssid: MACAddress?
    public var rssi: Int?
    public var noise: Int?
    public var channel: Int?
    public var band: Band?
    public var txMbps: Double?
    public var rxMbps: Double?
    public var standard: String?
    /// This phone's address when the reading arrived, so a reading is never shown against a different network.
    public var localIP: String?

    public var id: Date { date }
    public var snr: Int? { rssi.flatMap { r in noise.map { r - $0 } } }

    public init(date: Date = .now, ssid: String? = nil, bssid: MACAddress? = nil, rssi: Int? = nil, noise: Int? = nil,
                channel: Int? = nil, band: Band? = nil, txMbps: Double? = nil, rxMbps: Double? = nil,
                standard: String? = nil, localIP: String? = nil) {
        self.date = date; self.ssid = ssid; self.bssid = bssid; self.rssi = rssi; self.noise = noise; self.channel = channel
        self.band = band; self.txMbps = txMbps; self.rxMbps = rxMbps; self.standard = standard; self.localIP = localIP
    }

    public var isEmpty: Bool { ssid == nil && bssid == nil && rssi == nil && channel == nil && txMbps == nil && rxMbps == nil }
}

public enum SignalQuality: String, Sendable, CaseIterable {
    case excellent = "Excellent", good = "Good", fair = "Fair", weak = "Weak"
    public init(rssi: Int) {
        switch rssi {
        case (-55)...: self = .excellent
        case (-67)...: self = .good
        case (-75)...: self = .fair
        default: self = .weak
        }
    }
    /// 0…1 for gauges, from -90 dBm to -30 dBm.
    public static func fraction(rssi: Int) -> Double { min(max(Double(rssi + 90) / 60, 0), 1) }
}

public struct ScanRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var date: Date
    public var durationSeconds: Double
    public var mode: ScanMode
    /// Storage key for known-device history. See `NetworkIdentity`.
    public var networkKey: String
    public var networkName: String
    public var subnet: String?
    public var reading: WiFiReading?
    public var devices: [NetDevice]
    public var accessPoints: [AccessPoint]
    public var isDemo: Bool

    public init(id: UUID = UUID(), date: Date = .now, durationSeconds: Double = 0, mode: ScanMode, networkKey: String,
                networkName: String, subnet: String? = nil, reading: WiFiReading? = nil, devices: [NetDevice] = [],
                accessPoints: [AccessPoint] = [], isDemo: Bool = false) {
        self.id = id; self.date = date; self.durationSeconds = durationSeconds; self.mode = mode
        self.networkKey = networkKey; self.networkName = networkName; self.subnet = subnet; self.reading = reading
        self.devices = devices; self.accessPoints = accessPoints; self.isDemo = isDemo
    }
    public var newDeviceCount: Int { devices.filter(\.isNew).count }
}
