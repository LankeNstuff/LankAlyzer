import Foundation

/// A Bluetooth device the person chose to keep. The identifier is made up by iOS and can change when the device changes its address.
public struct BluetoothFavourite: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var alerts: Bool
    public var lastHeard: Date?
    public var lastLevel: Int?

    public static let maxName = 60

    public init(id: UUID, name: String, alerts: Bool = false, lastHeard: Date? = nil, lastLevel: Int? = nil) {
        self.id = id; self.name = name; self.alerts = alerts; self.lastHeard = lastHeard; self.lastLevel = lastLevel
    }
}

/// Decides when a watched device has come or gone. Devices speak at their own pace, so silence has to last before it counts.
public struct PresenceWatch: Sendable {
    public enum Change: Sendable { case arrived, left }
    public static let leaveAfter: TimeInterval = 45
    /// How long to listen before a device that wasn't heard counts as away.
    public static let settleTime: TimeInterval = 12

    /// Missing until known.
    private var isHere: [UUID: Bool] = [:]
    private var since: Date

    public init(now: Date) { since = now }

    /// Call when listening starts again, so the time spent not listening isn't taken for silence.
    public mutating func resume(at now: Date) { since = now }

    public mutating func update(_ ids: Set<UUID>, now: Date, lastHeard: (UUID) -> Date?) -> [(id: UUID, change: Change)] {
        isHere = isHere.filter { ids.contains($0.key) }
        var out: [(id: UUID, change: Change)] = []
        for id in ids {
            let last = lastHeard(id).flatMap { $0 >= since ? $0 : nil }
            let isFresh = last.map { now.timeIntervalSince($0) < Self.leaveAfter } ?? false
            switch isHere[id] {
            case nil:
                if isFresh { isHere[id] = true } else if now.timeIntervalSince(since) > Self.settleTime { isHere[id] = false }
            case false?:
                if isFresh { isHere[id] = true; out.append((id, .arrived)) }
            case true?:
                if now.timeIntervalSince(last ?? since) >= Self.leaveAfter { isHere[id] = false; out.append((id, .left)) }
            }
        }
        return out
    }
}

/// Where the phone was, only used to tell how far a device has come along. Never stored.
public struct Spot: Hashable, Sendable {
    public let latitude, longitude, accuracy: Double
    public init(latitude: Double, longitude: Double, accuracy: Double) {
        self.latitude = latitude; self.longitude = longitude; self.accuracy = accuracy
    }

    /// Metres that were certainly covered, after taking off what either position may be wrong by.
    public func distance(to o: Spot) -> Double {
        let r = Double.pi / 180
        let a = pow(sin((o.latitude - latitude) * r / 2), 2) + cos(latitude * r) * cos(o.latitude * r) * pow(sin((o.longitude - longitude) * r / 2), 2)
        return max(0, 2 * 6_371_000 * asin(min(1, sqrt(a))) - accuracy - o.accuracy)
    }
}
