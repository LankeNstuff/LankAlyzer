import Foundation

public enum Band: String, Codable, CaseIterable, Sendable, Hashable {
    case ghz24 = "2.4 GHz"
    case ghz5 = "5 GHz"
    case ghz6 = "6 GHz"
}
