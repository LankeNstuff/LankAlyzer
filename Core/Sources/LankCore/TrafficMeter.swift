import Foundation

/// Turns an interface's running byte counters into speeds. The counters are 32-bit and wrap about every 4 GB.
public struct TrafficMeter: Sendable {
    private var last: (rx: UInt32, tx: UInt32, time: TimeInterval)?
    public init() {}

    /// Megabits per second since the previous call. nil for the first sample, after a long pause, and when the counters restarted.
    public mutating func sample(rx: UInt32, tx: UInt32, time: TimeInterval) -> (down: Double, up: Double)? {
        defer { last = (rx, tx, time) }
        guard let l = last else { return nil }
        let dt = time - l.time
        guard dt >= 0.2, dt <= 5 else { return nil }
        let down = Double(rx &- l.rx) * 8 / dt / 1e6, up = Double(tx &- l.tx) * 8 / dt / 1e6
        // Faster than any phone's Wi-Fi, so the counters went back to zero instead of wrapping.
        guard down < 6000, up < 6000 else { return nil }
        return (down, up)
    }
}
