import Foundation

/// One visit to a room: either signal details that came from Shortcuts, or a connection test against the router.
public struct RoomMeasurement: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var date: Date
    /// How many readings the values were averaged from, or how many pings were sent.
    public var samples: Int
    public var rssi: Int?
    public var noise: Int?
    public var channel: Int?
    public var band: Band?
    public var bssid: MACAddress?
    public var txMbps: Double?
    public var delayMs: Double?
    public var jitterMs: Double?
    public var lossPercent: Double?

    public init(id: UUID = UUID(), date: Date = .now, samples: Int = 1, rssi: Int? = nil, noise: Int? = nil, channel: Int? = nil,
                band: Band? = nil, bssid: MACAddress? = nil, txMbps: Double? = nil, delayMs: Double? = nil,
                jitterMs: Double? = nil, lossPercent: Double? = nil) {
        self.id = id; self.date = date; self.samples = samples; self.rssi = rssi; self.noise = noise; self.channel = channel
        self.band = band; self.bssid = bssid; self.txMbps = txMbps; self.delayMs = delayMs
        self.jitterMs = jitterMs; self.lossPercent = lossPercent
    }

    /// nil when no reading carried a signal strength.
    public init?(averaging readings: [WiFiReading]) {
        guard let last = readings.map(\.date).max(), let rssi = Self.mean(readings.compactMap { $0.rssi.map(Double.init) }) else { return nil }
        // A phone can hop to another access point halfway. Channel and band must belong to the one it used most.
        let counts = Dictionary(readings.compactMap(\.bssid).map { ($0, 1) }, uniquingKeysWith: +)
        let bssid = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        let radio = readings.last { $0.channel != nil && (bssid == nil || $0.bssid == bssid) } ?? readings.last { $0.channel != nil }
        self.init(date: last, samples: readings.filter { $0.rssi != nil }.count, rssi: Int(rssi.rounded()),
                  noise: Self.mean(readings.compactMap { $0.noise.map(Double.init) }).map { Int($0.rounded()) },
                  channel: radio?.channel, band: radio?.band, bssid: bssid, txMbps: Self.mean(readings.compactMap(\.txMbps)))
    }

    /// `replies` holds one entry per ping in the order sent, nil for each that was lost. Returns nil when none came back.
    public init?(pings replies: [Double?], date: Date = .now) {
        let got = replies.compactMap { $0 }
        guard !got.isEmpty else { return nil }
        let sorted = got.sorted(), mid = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
        self.init(date: date, samples: replies.count, delayMs: median, jitterMs: Self.mean(zip(got.dropFirst(), got).map { abs($0 - $1) }),
                  lossPercent: Double(replies.count - got.count) / Double(replies.count) * 100)
    }

    public var isConnectionTest: Bool { delayMs != nil }
    public var snr: Int? { rssi.flatMap { r in noise.map { r - $0 } } }

    static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Each detail is optional, so one unreadable value never costs the rest.
        func read<T: Decodable>(_ key: CodingKeys) -> T? { try? c.decodeIfPresent(T.self, forKey: key) }
        self.init(id: read(.id) ?? UUID(), date: try c.decode(Date.self, forKey: .date), samples: read(.samples) ?? 1, rssi: read(.rssi),
                  noise: read(.noise), channel: read(.channel), band: read(.band), bssid: read(.bssid), txMbps: read(.txMbps),
                  delayMs: read(.delayMs), jitterMs: read(.jitterMs), lossPercent: read(.lossPercent))
    }
}

public struct Room: Identifiable, Codable, Hashable, Sendable {
    public static let measurementLimit = 50

    public var id: UUID
    public var name: String
    /// Place on the map, counted from the top left.
    public var col: Int
    public var row: Int
    /// Oldest first.
    public private(set) var measurements: [RoomMeasurement]

    public init(id: UUID = UUID(), name: String, col: Int = 0, row: Int = 0, measurements: [RoomMeasurement] = []) {
        self.id = id; self.name = name; self.col = col; self.row = row
        self.measurements = Array(measurements.sorted { $0.date < $1.date }.suffix(Self.measurementLimit))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  col: try c.decodeIfPresent(Int.self, forKey: .col) ?? 0, row: try c.decodeIfPresent(Int.self, forKey: .row) ?? 0,
                  measurements: (try c.decodeIfPresent([Lossy<RoomMeasurement>].self, forKey: .measurements) ?? []).compactMap(\.value))
    }

    mutating func add(_ m: RoomMeasurement) {
        measurements = Array((measurements + [m]).sorted { $0.date < $1.date }.suffix(Self.measurementLimit))
    }
    mutating func remove(measurement id: UUID) { measurements.removeAll { $0.id == id } }

    public var latest: RoomMeasurement? { measurements.last }
    public var latestSignal: RoomMeasurement? { measurements.last { $0.rssi != nil } }
    public var latestConnection: RoomMeasurement? { measurements.last(where: \.isConnectionTest) }
    /// The level that colours the room.
    public var rssi: Int? { latestSignal?.rssi }
    public var signalCount: Int { measurements.filter { $0.rssi != nil }.count }

    /// Over every sample ever taken here, so a long run counts for more than a single reading.
    public var averageRSSI: Int? {
        let all = measurements.compactMap { m in m.rssi.map { (sum: Double($0 * max(m.samples, 1)), count: max(m.samples, 1)) } }
        guard !all.isEmpty else { return nil }
        return Int((all.reduce(0) { $0 + $1.sum } / Double(all.reduce(0) { $0 + $1.count })).rounded())
    }

    /// "the bedroom" for everyday names, and the name as typed for others, such as "Emma's room".
    var spoken: String {
        RoomMap.suggestions.contains { $0.caseInsensitiveCompare(name) == .orderedSame } ? "the \(name.lowercased())" : name
    }
}

/// The rooms of one Wi-Fi network, laid out on a grid.
public struct RoomMap: Identifiable, Codable, Hashable, Sendable {
    public static let columns = 3
    public static let suggestions = ["Living room", "Kitchen", "Bedroom", "Bathroom", "Office", "Hallway", "Garden"]

    public var id: UUID
    public var name: String
    /// nil until the network's real name is known.
    public var ssid: String?
    public var addresses: [NetworkAddress]
    public private(set) var rooms: [Room]

    public init(id: UUID = UUID(), name: String, ssid: String? = nil, addresses: [NetworkAddress] = [], rooms: [Room] = []) {
        self.id = id; self.name = name; self.ssid = ssid; self.addresses = addresses; self.rooms = []
        append(rooms)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "This network",
                  ssid: try c.decodeIfPresent(String.self, forKey: .ssid),
                  addresses: (try c.decodeIfPresent([Lossy<NetworkAddress>].self, forKey: .addresses) ?? []).compactMap(\.value),
                  rooms: (try c.decodeIfPresent([Lossy<Room>].self, forKey: .rooms) ?? []).compactMap(\.value))
    }

    // MARK: Layout

    /// One spare row below the last room, so there is always somewhere to move one.
    public var rowCount: Int { max((rooms.map(\.row).max() ?? -1) + 2, 2) }

    public func room(col: Int, row: Int) -> Room? { rooms.first { $0.col == col && $0.row == row } }
    public func room(_ id: UUID) -> Room? { rooms.first { $0.id == id } }
    public func hasRoom(named name: String, except id: UUID? = nil) -> Bool {
        rooms.contains { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private var freeSpot: (col: Int, row: Int) {
        var i = 0
        while room(col: i % Self.columns, row: i / Self.columns) != nil { i += 1 }
        return (i % Self.columns, i / Self.columns)
    }

    /// Keeps each room's place where it is free, and finds another where it is not.
    mutating func append(_ more: [Room]) {
        for var r in more where room(r.id) == nil {
            if !(0 ..< Self.columns).contains(r.col) || !(0 ..< 100).contains(r.row) || room(col: r.col, row: r.row) != nil {
                (r.col, r.row) = freeSpot
            }
            rooms.append(r)
        }
    }

    @discardableResult
    public mutating func addRoom(named name: String) -> UUID {
        let spot = freeSpot, r = Room(name: name, col: spot.col, row: spot.row)
        rooms.append(r)
        return r.id
    }

    public func canMove(_ id: UUID, toCol col: Int, row: Int) -> Bool {
        guard let r = room(id) else { return false }
        return (0 ..< Self.columns).contains(col) && (0 ..< rowCount).contains(row) && (r.col, r.row) != (col, row)
    }

    /// A room already at that place takes the empty one.
    @discardableResult
    public mutating func move(_ id: UUID, toCol col: Int, row: Int) -> Bool {
        guard canMove(id, toCol: col, row: row), let i = rooms.firstIndex(where: { $0.id == id }) else { return false }
        if let other = rooms.firstIndex(where: { $0.col == col && $0.row == row }) {
            rooms[other].col = rooms[i].col
            rooms[other].row = rooms[i].row
        }
        rooms[i].col = col
        rooms[i].row = row
        return true
    }

    public mutating func rename(_ id: UUID, to name: String) {
        if let i = rooms.firstIndex(where: { $0.id == id }) { rooms[i].name = name }
    }
    public mutating func remove(_ id: UUID) { rooms.removeAll { $0.id == id } }
    public mutating func add(_ m: RoomMeasurement, to id: UUID) {
        if let i = rooms.firstIndex(where: { $0.id == id }) { rooms[i].add(m) }
    }
    public mutating func remove(measurement: UUID, from id: UUID) {
        if let i = rooms.firstIndex(where: { $0.id == id }) { rooms[i].remove(measurement: measurement) }
    }

    // MARK: Statistics

    /// Rooms with a signal reading, weakest first.
    public var weakestFirst: [Room] {
        rooms.filter { $0.rssi != nil }.sorted { ($0.rssi ?? 0, $0.name) < ($1.rssi ?? 0, $1.name) }
    }
    /// The same, then the rooms that still need one.
    public var sorted: [Room] { weakestFirst + rooms.filter { $0.rssi == nil }.sorted { ($0.row, $0.col) < ($1.row, $1.col) } }
    public var weakest: Room? { weakestFirst.first }
    public var strongest: Room? { weakestFirst.last }

    /// Plain sentences drawn only from what was measured. Empty when there is nothing to say.
    public var advice: [String] {
        let measured = weakestFirst
        var out: [String] = []
        if let w = measured.first, let rssi = w.rssi {
            if measured.count == 1 {
                out.append("Only \(w.spoken) has a signal reading so far, at \(rssi) dBm. Measure another room to compare.")
            } else {
                let start = "\(Self.capitalized(w.spoken)) is weakest at \(rssi) dBm"
                switch SignalQuality(rssi: rssi) {
                case .weak:
                    out.append("\(start). Moving the router closer or adding a mesh point near it would help.")
                    let others = measured.dropFirst().filter { r in r.rssi.map { SignalQuality(rssi: $0) == .weak } ?? false }
                    if !others.isEmpty { out.append("\(Self.capitalized(Self.list(others.map(\.spoken)))) \(others.count == 1 ? "is" : "are") weak too.") }
                case .fair: out.append("\(start), which is only fair. Moving the router closer could help.")
                case .good, .excellent: out.append("\(start), which is still \(SignalQuality(rssi: rssi).rawValue.lowercased()).")
                }
            }
        }
        out += radioNotes(measured)
        if let r = rooms.max(by: { ($0.latestConnection?.lossPercent ?? 0) < ($1.latestConnection?.lossPercent ?? 0) }),
           let loss = r.latestConnection?.lossPercent, loss >= 5 {
            out.append("In \(r.spoken), \(Int(loss.rounded()))% of pings to the router got no reply.")
        }
        return out
    }

    private func radioNotes(_ measured: [Room]) -> [String] {
        var out: [String] = []
        let banded = measured.filter { $0.latestSignal?.band != nil }
        let slow = banded.filter { $0.latestSignal?.band == .ghz24 }
        if !slow.isEmpty, slow.count < banded.count {
            out.append("\(Self.capitalized(Self.list(slow.map(\.spoken)))) used 2.4 GHz, which reaches further but is slower. The other measured rooms used a faster band.")
        }
        // One router has a different address on each band, so only addresses on the same band can tell access points apart.
        for band in Band.allCases {
            let here = banded.filter { $0.latestSignal?.band == band && $0.latestSignal?.bssid != nil }
            let points = Set(here.compactMap { $0.latestSignal?.bssid }).count
            guard points > 1 else { continue }
            out.append(here.count == 2
                ? "\(Self.capitalized(Self.list(here.map(\.spoken)))) used different access points on \(band.rawValue)."
                : "Your rooms used \(points) different access points on \(band.rawValue).")
        }
        return out
    }

    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
    static func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
}

// MARK: - Which network a map belongs to

public struct NetworkAddress: Codable, Hashable, Sendable {
    public var subnet: String
    /// iOS can report the router a moment later than the address.
    public var gateway: String?
    public init(subnet: String, gateway: String?) { self.subnet = subnet; self.gateway = gateway }

    func matches(_ other: NetworkAddress) -> Bool {
        subnet == other.subnet && (gateway == nil || other.gateway == nil || gateway == other.gateway)
    }
}

/// What is known about the joined network right now. The name comes and goes with the readings, the address does not.
public struct NetworkHint: Equatable, Sendable {
    public var ssid: String?
    public var address: NetworkAddress
    public init(ssid: String?, address: NetworkAddress) { self.ssid = ssid; self.address = address }
}

/// One map for every network.
public struct RoomBook: Codable, Equatable, Sendable {
    public private(set) var maps: [RoomMap] = []
    /// The map used most recently, shown while away from Wi-Fi.
    public private(set) var lastID: UUID?

    public init(maps: [RoomMap] = []) { self.maps = maps; lastID = maps.first?.id }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maps = (try c.decodeIfPresent([Lossy<RoomMap>].self, forKey: .maps) ?? []).compactMap(\.value)
        lastID = try c.decodeIfPresent(UUID.self, forKey: .lastID)
    }

    public var last: RoomMap? { maps.first { $0.id == lastID } ?? maps.last }
    public func map(holding room: UUID) -> RoomMap? { maps.first { $0.room(room) != nil } }
    public func map(for hint: NetworkHint) -> RoomMap? { index(for: hint).map { maps[$0] } }

    private func index(for hint: NetworkHint) -> Int? {
        guard let ssid = hint.ssid else { return maps.firstIndex { $0.addresses.contains { $0.matches(hint.address) } } }
        return maps.firstIndex { $0.ssid == ssid } ?? unnamed(at: hint.address)
    }
    private func unnamed(at address: NetworkAddress) -> Int? {
        maps.firstIndex { $0.ssid == nil && $0.addresses.contains { $0.matches(address) } }
    }

    /// Ties the joined network to its map, and carries over rooms made before the network's name was known.
    /// `name` is used for a new map, which is only made when given.
    @discardableResult
    public mutating func claim(_ hint: NetworkHint, creatingWith name: String? = nil) -> UUID? {
        if let ssid = hint.ssid, let old = unnamed(at: hint.address) {
            if let i = maps.firstIndex(where: { $0.ssid == ssid }) {
                maps[i].append(maps[old].rooms)
                maps.remove(at: old)
            } else {
                maps[old].ssid = ssid
                maps[old].name = ssid
            }
        }
        var found = index(for: hint)
        if found == nil, let name {
            maps.append(RoomMap(name: hint.ssid ?? name, ssid: hint.ssid))
            found = maps.count - 1
        }
        guard let i = found else { return nil }
        // Other places may use the same addresses. The latest network known to have them wins.
        if hint.address.gateway != nil || maps[i].addresses.isEmpty {
            for j in maps.indices { maps[j].addresses.removeAll { $0.matches(hint.address) } }
            maps[i].addresses.append(hint.address)
        }
        lastID = maps[i].id
        return maps[i].id
    }

    public mutating func update(_ id: UUID, _ body: (inout RoomMap) -> Void) {
        if let i = maps.firstIndex(where: { $0.id == id }) { body(&maps[i]) }
    }
    public mutating func update(holding room: UUID, _ body: (inout RoomMap) -> Void) {
        if let id = map(holding: room)?.id { update(id, body) }
    }
}

// MARK: - A measurement on its way

/// A room waiting for readings from Shortcuts. Saved, because the app may be closed in the meantime.
public struct PendingRoom: Codable, Equatable, Sendable {
    public static let window: TimeInterval = 120
    public static let quiet: TimeInterval = 5

    public let roomID: UUID
    public let began: Date
    public private(set) var samples: [WiFiReading] = []
    /// Set when a reading turned out to come from a network other than the room's.
    public var otherNetwork: String?

    public init(roomID: UUID, began: Date = .now) { self.roomID = roomID; self.began = began }

    public var ends: Date { began.addingTimeInterval(Self.window) }
    public func accepts(_ r: WiFiReading) -> Bool { r.date >= began.addingTimeInterval(-1) && r.date <= ends }

    public mutating func add(_ r: WiFiReading) {
        guard samples.count < 300, !samples.contains(where: { $0.date == r.date }) else { return }
        samples.append(r)
        otherNetwork = nil
    }

    /// The moment to stop by itself: shortly after the last reading, or when time is up.
    public var finishes: Date { samples.map(\.date).max().map { min($0.addingTimeInterval(Self.quiet), ends) } ?? ends }
}

/// Skips an item that cannot be read instead of losing the whole file.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
