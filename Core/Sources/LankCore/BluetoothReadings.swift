import Foundation

/// Values that some sensors broadcast openly, so nobody has to connect to them. Only formats with a published layout.
/// Anything that tells what a person is doing, such as motion or door contacts, is skipped.
enum BluetoothReadings {
    typealias Line = BluetoothService.Line

    /// `manufacturer` still starts with the two bytes of the company number.
    static func decode(name: String?, manufacturer: [UInt8], services: [UInt16: [UInt8]]) -> [Line] {
        if let b = services[0xFCD2] { return btHome(b) }
        if let b = services[0x181A] { return thermometer(b) }
        if let b = services[0xFD3D] { return switchBot(b) }
        if let b = services[0xFEAA] { return eddystone(b) }
        guard manufacturer.count > 2 else { return [] }
        let body = Array(manufacturer.dropFirst(2))
        switch UInt16(manufacturer[0]) | UInt16(manufacturer[1]) << 8 {
        case 0x0499: return ruuvi(body)
        case 0xEC88: return govee(name, body)
        default: return []
        }
    }

    // MARK: Lines, or nothing when a value makes no sense

    private static let usesFahrenheit = Locale.current.measurementSystem == .us

    static func temperature(_ c: Double) -> Line? {
        guard (-60...150).contains(c) else { return nil }
        return Line(label: "Temperature", value: usesFahrenheit ? String(format: "%.1f °F", c * 9 / 5 + 32) : String(format: "%.1f °C", c))
    }
    static func humidity(_ v: Double) -> Line? { (0...100).contains(v) ? Line(label: "Humidity", value: String(format: "%.0f%%", v)) : nil }
    static func pressure(_ hPa: Double) -> Line? { (300...1200).contains(hPa) ? Line(label: "Air pressure", value: String(format: "%.0f hPa", hPa)) : nil }
    static func battery(_ v: Int) -> Line? { (0...100).contains(v) ? Line(label: "Battery", value: "\(v)%") : nil }
    private static func volts(_ v: Double) -> Line? { (0.5...20).contains(v) ? Line(label: "Battery voltage", value: String(format: "%.2f V", v)) : nil }

    private static func big(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }
    private static func little(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }

    // MARK: Formats

    /// BTHome version 2. Values come one after another, each with its number in front.
    private static func btHome(_ b: [UInt8]) -> [Line] {
        guard let info = b.first, info >> 5 == 2, info & 1 == 0 else { return [] }
        var out: [Line] = [], i = 1
        func add(_ line: Line?) { if let line, !out.contains(where: { $0.label == line.label }) { out.append(line) } }
        while i < b.count {
            let id = b[i]
            let size: Int
            switch id {
            case 0x00, 0x01, 0x09, 0x0F...0x11, 0x15...0x2F: size = 1
            case 0x02, 0x03, 0x06, 0x07, 0x08, 0x0C...0x0E, 0x12...0x14, 0x45: size = 2
            case 0x04, 0x05, 0x0A, 0x0B: size = 3
            // Its length isn't known, so what follows can't be read either.
            default: return out
            }
            guard i + size < b.count else { return out }
            let one = Int(b[i + 1]), two = size >= 2 ? little(b, i + 1) : 0
            let three = size == 3 ? Double(UInt32(two) | UInt32(b[i + 3]) << 16) : 0
            switch id {
            case 0x01: add(battery(one))
            case 0x02: add(temperature(Double(Int16(bitPattern: two)) / 100))
            case 0x45: add(temperature(Double(Int16(bitPattern: two)) / 10))
            case 0x03: add(humidity(Double(two) / 100))
            case 0x2E: add(humidity(Double(one)))
            case 0x04: add(pressure(three / 100))
            case 0x05: add(Line(label: "Light", value: String(format: "%.0f lux", three / 100)))
            case 0x0C: add(volts(Double(two) / 1000))
            case 0x12: add(Line(label: "CO2", value: "\(two) ppm"))
            case 0x14: if two <= 10_000 { add(Line(label: "Moisture", value: String(format: "%.0f%%", Double(two) / 100))) }
            case 0x2F: if one <= 100 { add(Line(label: "Moisture", value: "\(one)%")) }
            default: break
            }
            i += size + 1
        }
        return out
    }

    /// Small Xiaomi-style thermometers running the open ATC or pvvx software. Both start with the device's address.
    private static func thermometer(_ b: [UInt8]) -> [Line] {
        switch b.count {
        case 13: return [temperature(Double(Int16(bitPattern: big(b, 6))) / 10), humidity(Double(b[8])), battery(Int(b[9]))].compactMap { $0 }
        case 15: return [temperature(Double(Int16(bitPattern: little(b, 6))) / 100), humidity(Double(little(b, 8)) / 100), battery(Int(b[12]))].compactMap { $0 }
        default: return []
        }
    }

    /// SwitchBot Meter and Meter Plus.
    private static func switchBot(_ b: [UInt8]) -> [Line] {
        guard b.count >= 6, [0x54, 0x69].contains(b[0] & 0x7F) else { return [] }
        let size = Double(b[4] & 0x7F) + Double(b[3] & 0x0F) / 10
        return [temperature(b[4] & 0x80 != 0 ? size : -size), humidity(Double(b[5] & 0x7F)), battery(Int(b[2] & 0x7F))].compactMap { $0 }
    }

    /// The status message of an Eddystone beacon.
    private static func eddystone(_ b: [UInt8]) -> [Line] {
        guard b.count >= 14, b[0] == 0x20, b[1] == 0 else { return [] }
        let t = big(b, 4)
        return [t == 0x8000 ? nil : temperature(Double(Int16(bitPattern: t)) / 256), volts(Double(big(b, 2)) / 1000)].compactMap { $0 }
    }

    /// RuuviTag, data format 5.
    private static func ruuvi(_ b: [UInt8]) -> [Line] {
        guard b.count >= 24, b[0] == 5 else { return [] }
        let t = big(b, 1), h = big(b, 3), p = big(b, 5), power = big(b, 13) >> 5
        return [t == 0x8000 ? nil : temperature(Double(Int16(bitPattern: t)) * 0.005), h == 0xFFFF ? nil : humidity(Double(h) * 0.0025),
                p == 0xFFFF ? nil : pressure((Double(p) + 50_000) / 100), power == 2047 ? nil : volts((Double(power) + 1600) / 1000)].compactMap { $0 }
    }

    /// Govee H5072 and H5075, which put temperature and humidity in one number. Other models use other layouts.
    private static func govee(_ name: String?, _ b: [UInt8]) -> [Line] {
        guard let name, name.hasPrefix("GVH5072") || name.hasPrefix("GVH5075"), b.count >= 5 else { return [] }
        let raw = Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3]), v = raw & 0x7F_FFFF
        let t = Double(v / 1000) / 10
        return [temperature(raw & 0x80_0000 != 0 ? -t : t), humidity(Double(v % 1000) / 10), battery(Int(b[4] & 0x7F))].compactMap { $0 }
    }
}
