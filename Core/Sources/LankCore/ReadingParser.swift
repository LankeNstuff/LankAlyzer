import Foundation

/// Turns loosely formatted text from Shortcuts into a reading. Units, spaces and stray text are tolerated.
public enum ReadingParser {
    public static func make(ssid: String? = nil, bssid: String? = nil, rssi: String? = nil, noise: String? = nil,
                            channel: String? = nil, tx: String? = nil, rx: String? = nil, standard: String? = nil,
                            date: Date = .now, localIP: String? = nil) -> WiFiReading {
        let ch = number(channel).map(Int.init).flatMap { (1...233).contains($0) ? $0 : nil }
        return WiFiReading(date: date, ssid: clean(ssid), bssid: clean(bssid).flatMap(MACAddress.init),
                           rssi: dBm(rssi), noise: dBm(noise), channel: ch, band: ch.map { band($0, channel ?? "") },
                           txMbps: positive(tx), rxMbps: positive(rx), standard: clean(standard), localIP: localIP)
    }

    /// lankalyzer://wifi?ssid=…&bssid=…&rssi=…&noise=…&channel=…&tx=…&rx=…&standard=…
    public static func parse(url: URL, date: Date = .now, localIP: String? = nil) -> WiFiReading? {
        guard url.scheme?.lowercased() == "lankalyzer", url.host?.lowercased() == "wifi",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var q: [String: String] = [:]
        for i in items { q[i.name.lowercased()] = i.value }
        let r = make(ssid: q["ssid"], bssid: q["bssid"], rssi: q["rssi"], noise: q["noise"], channel: q["channel"],
                     tx: q["tx"], rx: q["rx"], standard: q["standard"], date: date, localIP: localIP)
        return r.isEmpty ? nil : r
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return String(t.prefix(128))
    }

    static func number(_ s: String?) -> Double? {
        guard let s else { return nil }
        let t = s.replacingOccurrences(of: "\u{2212}", with: "-")
        guard let r = t.range(of: #"-?\d[\d.,]*"#, options: .regularExpression) else { return nil }
        var n = String(t[r])
        while let l = n.last, l == "." || l == "," { n.removeLast() }
        // Whichever separator comes last is the decimal point, except a lone comma before exactly three digits ("1,200").
        if let comma = n.lastIndex(of: ","), let dot = n.lastIndex(of: ".") {
            n = comma > dot ? n.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
                            : n.replacingOccurrences(of: ",", with: "")
        } else if let comma = n.lastIndex(of: ",") {
            n = n.replacingOccurrences(of: ",", with: n.distance(from: comma, to: n.endIndex) == 4 ? "" : ".")
        }
        guard let v = Double(n), abs(v) < 1e6 else { return nil }
        return v
    }
    static func positive(_ s: String?) -> Double? { number(s).flatMap { $0 > 0 ? $0 : nil } }
    static func dBm(_ s: String?) -> Int? { number(s).map { Int($0.rounded()) }.flatMap { (-120 ... -1).contains($0) ? $0 : nil } }

    static func band(_ ch: Int, _ text: String) -> Band {
        // Look for an explicit "6 GHz"/"5 GHz"/"2.4 GHz" label next to the channel number.
        let t = text.lowercased().replacingOccurrences(of: " ", with: "")
        if t.contains("2.4ghz") || t.contains("2ghz") { return .ghz24 }
        if t.contains("6ghz") { return .ghz6 }
        if t.contains("5ghz") { return .ghz5 }
        return Band(channel: ch)
    }
}
