import Foundation

/// The standard Bluetooth services the app can name, and the few public values it reads after connecting.
/// Answers come from strangers' devices, so everything is checked and cut short.
public enum BluetoothService {
    public struct Line: Equatable, Hashable, Sendable {
        public let label: String
        public var value: String
    }

    public static let alert: UInt16 = 0x1802
    public static let alertLevel: UInt16 = 0x2A06

    /// What to read, by service. Serial numbers and anything about a person's body are left out on purpose.
    public static let reads: [UInt16: [UInt16]] = [
        0x180A: [0x2A29, 0x2A24, 0x2A26, 0x2A27, 0x2A28],
        0x180F: [0x2A19],
        0x181A: [0x2A6E, 0x2A6F, 0x2A6D],
    ]

    private static let names: [UInt16: String] = [
        0x1802: "Alert", 0x1803: "Lost link alert", 0x1804: "Sending power", 0x1805: "Clock", 0x1808: "Glucose meter",
        0x1809: "Thermometer", 0x180A: "Device details", 0x180D: "Heart rate", 0x180F: "Battery", 0x1810: "Blood pressure",
        0x1812: "Keyboard, mouse or controller", 0x1814: "Running sensor", 0x1816: "Cycling speed", 0x1818: "Cycling power",
        0x181A: "Environment sensor", 0x181D: "Scale", 0x1826: "Fitness machine", 0x1844: "Volume control", 0x184E: "Audio stream",
        0x1854: "Hearing aid",
    ]
    /// Every device has these two, so they say nothing.
    private static let plumbing: Set<UInt16> = [0x1800, 0x1801]

    /// Plain names for the services a device offers, and how many are private to its maker.
    public static func describe(_ uuids: [String]) -> (names: [String], other: Int) {
        var found: [String] = [], other = 0
        for uuid in uuids.prefix(64) {
            let id = BluetoothAdvert.shortID(uuid)
            if let id, plumbing.contains(id) { continue }
            if let id, let name = names[id] { if !found.contains(name) { found.append(name) } } else { other += 1 }
        }
        return (found, other)
    }

    public static func shortID(_ uuid: String) -> UInt16? { BluetoothAdvert.shortID(uuid) }

    /// Nil when the answer is missing, malformed or out of range.
    public static func line(_ characteristic: UInt16, _ data: Data) -> Line? {
        let b = [UInt8](data.prefix(256))
        func text(_ label: String) -> Line? {
            BluetoothAdvert.cleanName(String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)).map { Line(label: label, value: String($0.prefix(80))) }
        }
        switch characteristic {
        case 0x2A29: return text("Made by")
        case 0x2A24: return text("Model")
        case 0x2A26: return text("Firmware")
        case 0x2A27: return text("Hardware version")
        case 0x2A28: return text("Software")
        case 0x2A19:
            guard let level = b.first, level <= 100 else { return nil }
            return Line(label: "Battery", value: "\(level)%")
        case 0x2A6E:
            guard b.count >= 2 else { return nil }
            let v = Double(Int16(bitPattern: UInt16(b[0]) | UInt16(b[1]) << 8)) / 100
            return (-100...200).contains(v) ? Line(label: "Temperature", value: String(format: "%.1f °C", v)) : nil
        case 0x2A6F:
            guard b.count >= 2 else { return nil }
            let v = Double(UInt16(b[0]) | UInt16(b[1]) << 8) / 100
            return v <= 100 ? Line(label: "Humidity", value: String(format: "%.0f%%", v)) : nil
        case 0x2A6D:
            guard b.count >= 4 else { return nil }
            let v = Double(UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24) / 1000
            return (300...1200).contains(v) ? Line(label: "Air pressure", value: String(format: "%.0f hPa", v)) : nil
        default: return nil
        }
    }
}
