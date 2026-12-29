import Foundation

public struct ChannelLoad: Identifiable, Hashable, Sendable {
    public let band: Band
    public let channel: Int
    /// 0…100. Stronger and more closely overlapping networks count for more.
    public let score: Double
    public let networkCount: Int
    public var id: String { "\(band.rawValue)-\(channel)" }
    public var label: String { score < 20 ? "Clear" : score < 50 ? "Busy" : "Crowded" }
}

public enum Congestion {
    /// The occupied frequency range of a network, in MHz.
    public static func span(channel: Int, band: Band, widthMHz: Int) -> ClosedRange<Int> {
        let w = max(widthMHz, 20)
        var center = band.centerMHz(channel: channel)
        if band == .ghz5, w > 20 {
            // Wider channels occupy fixed blocks that begin at 36, 100 and 149.
            let base = channel >= 149 ? 149 : channel >= 100 ? 100 : 36
            let step = w / 5
            let first = base + (channel - base) / step * step
            center = 5000 + first * 5 - 10 + w / 2
        } else if band == .ghz6, w > 20 {
            let step = w / 5
            let first = 1 + (channel - 1) / step * step
            center = 5950 + first * 5 - 10 + w / 2
        }
        return (center - w / 2) ... (center + w / 2)
    }

    public static func load(for band: Band, accessPoints: [AccessPoint]) -> [ChannelLoad] {
        let aps = accessPoints.filter { $0.band == band }
        return band.channels.map { ch in
            let me = span(channel: ch, band: band, widthMHz: 20)
            var sum = 0.0, n = 0
            for ap in aps {
                let s = span(channel: ap.channel, band: band, widthMHz: ap.widthMHz)
                let overlap = min(me.upperBound, s.upperBound) - max(me.lowerBound, s.lowerBound)
                guard overlap > 0 else { continue }
                n += 1
                sum += Double(overlap) / 20 * (0.15 + 0.85 * SignalQuality.fraction(rssi: ap.rssi)) * 40
            }
            return ChannelLoad(band: band, channel: ch, score: min(sum, 100), networkCount: n)
        }
    }

    /// The least crowded choice. 2.4 GHz only considers 1, 6 and 11, which do not overlap one another.
    public static func recommended(for band: Band, accessPoints: [AccessPoint]) -> ChannelLoad? {
        guard accessPoints.contains(where: { $0.band == band }) else { return nil }
        let all = load(for: band, accessPoints: accessPoints)
        let pool = band == .ghz24 ? all.filter { [1, 6, 11].contains($0.channel) } : all
        return pool.min { ($0.score, $0.channel) < ($1.score, $1.channel) }
    }
}
