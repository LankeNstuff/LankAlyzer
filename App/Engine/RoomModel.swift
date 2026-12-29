import Foundation
import LankCore

@MainActor @Observable
final class RoomModel {
    static let shared = RoomModel()
    /// Called for every real reading that arrives from Shortcuts.
    func received(_ reading: WiFiReading) {}
}
