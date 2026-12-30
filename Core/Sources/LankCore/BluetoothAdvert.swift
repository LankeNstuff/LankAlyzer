import Foundation

/// What a device most likely is. Only from services that say so outright, never from habits or timing.
public enum BluetoothKind: String, Sendable, CaseIterable {
    case smartTag = "Samsung SmartTag"
    case tile = "Tile tracker"
    case heartRate = "Heart rate sensor"
    case cycling = "Cycling sensor"
    case input = "Keyboard, mouse or controller"
    case environment = "Environment sensor"
    case beacon = "Beacon"
    case fastPair = "Fast Pair accessory"
    case googleServices = "Uses Google services"

    public var label: String { rawValue }

    /// Most specific first.
    static let services: [(kind: BluetoothKind, ids: Set<UInt16>)] = [
        (.smartTag, [0xFD5A]), (.tile, [0xFEED, 0xFEEC]), (.heartRate, [0x180D]), (.cycling, [0x1816, 0x1818]),
        (.input, [0x1812]), (.environment, [0x181A]), (.fastPair, [0xFE2C]),
        // Phones of every brand send these, so they say nothing about the maker.
        (.googleServices, [0xFE9F, 0xFEF3, 0xFCF1]),
    ]
}

/// The useful parts of what a Bluetooth device broadcasts. The data comes from strangers, so everything is
/// checked and cut short, and anything that would tell what a person is doing is left alone.
public struct BluetoothAdvert: Hashable, Sendable {
    public private(set) var name: String?
    /// The company number at the start of the manufacturer data.
    public private(set) var companyID: UInt16?
    /// Short service numbers, sorted. Long ones are private to a maker and mean nothing here.
    public private(set) var services: [UInt16] = []
    public private(set) var isConnectable: Bool?
    /// Power the device says it sends with, in dBm.
    public private(set) var txPower: Int?
    /// Sensor values the device broadcasts for anyone to hear.
    public private(set) var readings: [BluetoothService.Line] = []
    private var isBeacon = false
    /// The company number belongs to the message format, not to the maker of the device.
    private var isBorrowedID = false

    static let maxServices = 32

    /// Service identifiers are the text form that `CBUUID.uuidString` gives.
    public init(localName: String? = nil, manufacturerData: Data? = nil, serviceUUIDs: [String] = [], serviceData: [String: Data] = [:],
                isConnectable: Bool? = nil, txPower: Int? = nil) {
        name = localName.flatMap(Self.cleanName)
        self.isConnectable = isConnectable
        self.txPower = txPower.flatMap { (-100...20).contains($0) ? $0 : nil }

        let b = [UInt8]((manufacturerData ?? Data()).prefix(8))
        if b.count >= 2 {
            let id = UInt16(b[0]) | UInt16(b[1]) << 8
            // 0xFFFF is reserved for testing.
            if id != 0xFFFF { companyID = id }
            if id == 0x004C, b.count >= 3 {
                isBeacon = b.count >= 4 && b[2] == 0x02 && b[3] == 0x15
                // iBeacon and HomeKit accessories of any maker carry Apple's number.
                isBorrowedID = isBeacon || b[2] == 0x06
            } else if id == 0x0006, b.count >= 3 {
                // Swift Pair accessories of any maker carry Microsoft's number.
                isBorrowedID = b[2] == 0x03
            }
        }
        let ids = serviceUUIDs.prefix(Self.maxServices) + serviceData.keys.prefix(Self.maxServices)
        services = Self.limited(Set(ids.compactMap(Self.shortID)))
        var data: [UInt16: [UInt8]] = [:]
        for (key, value) in serviceData.prefix(Self.maxServices) {
            if let id = Self.shortID(key) { data[id] = [UInt8](value.prefix(64)) }
        }
        readings = BluetoothReadings.decode(name: name, manufacturer: [UInt8]((manufacturerData ?? Data()).prefix(64)), services: data)
    }

    /// Devices spread their details over several broadcasts. Newer values win, missing ones are kept.
    public mutating func merge(_ newer: BluetoothAdvert) {
        name = newer.name ?? name
        if newer.companyID != nil {
            companyID = newer.companyID
            isBorrowedID = newer.isBorrowedID
        }
        isBeacon = isBeacon || newer.isBeacon
        if !Set(newer.services).isSubset(of: services) { services = Self.limited(Set(services).union(newer.services)) }
        // Many devices alternate between messages that do and don't take connections.
        isConnectable = isConnectable == true ? true : newer.isConnectable ?? isConnectable
        txPower = newer.txPower ?? txPower
        // Some sensors send one value at a time.
        for line in newer.readings {
            if let i = readings.firstIndex(where: { $0.label == line.label }) { readings[i].value = line.value } else { readings.append(line) }
        }
    }

    public var kind: BluetoothKind? {
        BluetoothKind.services.first { !$0.ids.isDisjoint(with: services) }?.kind
            ?? (isBeacon ? .beacon : readings.contains { $0.label == "Temperature" } ? .environment : nil)
    }

    public var maker: String? {
        if !isBorrowedID, let id = companyID, let known = Self.companies[id] { return known }
        switch kind {
        case .smartTag: return "Samsung"
        case .tile: return "Tile"
        default: return nil
        }
    }

    /// Brands only. Chip makers' numbers turn up in all sorts of products, so naming those would mislead.
    static let companies: [UInt16: String] = [
        0x0006: "Microsoft", 0x004C: "Apple", 0x0057: "Harman", 0x0065: "HP", 0x0067: "Jabra", 0x006B: "Polar", 0x0075: "Samsung",
        0x0087: "Garmin", 0x009E: "Bose", 0x00C4: "LG", 0x00E0: "Google", 0x0103: "Bang & Olufsen", 0x012D: "Sony", 0x015D: "Estimote",
        0x0171: "Amazon", 0x01AB: "Meta", 0x01DA: "Logitech", 0x027D: "Huawei", 0x02E1: "Victron Energy", 0x038F: "Xiaomi",
        0x0494: "Sennheiser", 0x0499: "Ruuvi", 0x05A7: "Sonos",
    ]

    /// Nil when nothing readable is left.
    public static func cleanName(_ s: String) -> String? {
        guard let t = BonjourSighting.clean(String(String.UnicodeScalarView(s.unicodeScalars.prefix(256)))),
              t.unicodeScalars.contains(where: { $0.value != 0x200D && !$0.properties.isWhitespace }) else { return nil }
        return t
    }

    /// Accepts "180D", "0000180D" and the full form on the Bluetooth base address.
    static func shortID(_ s: String) -> UInt16? {
        guard s.utf8.count <= 36 else { return nil }
        var t = Substring(s.uppercased())
        if t.utf8.count == 36 {
            guard t.hasSuffix("-0000-1000-8000-00805F9B34FB") else { return nil }
            t = t.prefix(8)
        }
        if t.utf8.count == 8 {
            guard t.hasPrefix("0000") else { return nil }
            t = t.dropFirst(4)
        }
        guard t.utf8.count == 4, t.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt16(t, radix: 16)
    }

    private static func limited(_ ids: Set<UInt16>) -> [UInt16] { Array(ids.sorted().prefix(maxServices)) }
}

/// Follows one device's signal and says whether it is getting closer.
public struct SignalFollower: Equatable, Sendable {
    public enum Word: String, Sendable {
        case listening = "Listening", warmer = "Warmer", colder = "Colder", steady = "Steady", veryClose = "Very close", lost = "Lost the signal"
    }
    public struct Sample: Equatable, Sendable {
        public let date: Date
        public let level: Double
    }

    public static let window: TimeInterval = 60
    public static let lostAfter: TimeInterval = 10

    public private(set) var word = Word.listening
    /// The last minute, oldest first.
    public private(set) var samples: [Sample] = []
    public private(set) var now: Date
    private var lastHeard: Date
    private var changed = Date.distantPast

    public init(now: Date) {
        self.now = now
        lastHeard = now
    }

    /// Call a few times a second. `level` is the smoothed signal in dBm, or nil when nothing was heard since the last call.
    public mutating func update(level: Double?, now date: Date) {
        now = date
        if let level, level.isFinite {
            samples.append(Sample(date: date, level: level))
            lastHeard = date
        }
        // Also drops samples from the future, left behind when the clock is set back.
        samples.removeAll { !(0...Self.window).contains(date.timeIntervalSince($0.date)) }
        if lastHeard > date { lastHeard = date }

        let next = judge()
        guard next != word else { return }
        // Hold each word for a moment, so it can be read.
        let held = date.timeIntervalSince(changed)
        if next == .lost || word == .lost || word == .listening || !(0..<1.5).contains(held) {
            word = next
            changed = date
        }
    }

    private func judge() -> Word {
        if now.timeIntervalSince(lastHeard) >= Self.lostAfter { return .lost }
        guard let recent = mean(from: 0, to: 1.5) else { return word == .lost ? .listening : word }
        if recent >= (word == .veryClose ? -50 : -45) { return .veryClose }
        guard let before = mean(from: 3, to: 6) else { return [.warmer, .colder, .steady].contains(word) ? word : .listening }
        let change = recent - before
        if change >= 3 { return .warmer }
        if change <= -3 { return .colder }
        // Between the two limits, keep saying the same thing.
        if abs(change) > 1.5, word == (change > 0 ? .warmer : .colder) { return word }
        return .steady
    }

    private func mean(from: TimeInterval, to: TimeInterval) -> Double? {
        let part = samples.filter { (from...to).contains(now.timeIntervalSince($0.date)) }
        return part.isEmpty ? nil : part.reduce(0) { $0 + $1.level } / Double(part.count)
    }
}
