import Foundation

public enum Band: String, Codable, CaseIterable, Sendable, Hashable {
    case ghz24 = "2.4 GHz"
    case ghz5 = "5 GHz"
    case ghz6 = "6 GHz"

    /// Best guess from a channel number alone. 6 GHz reuses low numbers, so callers that know the band should pass it on.
    public init(channel: Int) { self = channel <= 14 ? .ghz24 : .ghz5 }

    public var channels: [Int] {
        switch self {
        case .ghz24: return Array(1...13)
        case .ghz5: return [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165]
        case .ghz6: return Array(stride(from: 1, through: 233, by: 4))
        }
    }

    public func centerMHz(channel: Int) -> Int {
        switch self {
        case .ghz24: return channel == 14 ? 2484 : 2407 + channel * 5
        case .ghz5: return 5000 + channel * 5
        case .ghz6: return 5950 + channel * 5
        }
    }
}
