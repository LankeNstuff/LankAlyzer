import Foundation

/// Reads the text that Apple's AirPort Utility shares from its Wi-Fi scanner:
///
///     SSID, BSS, RSSI, Channel, Time
///     "home", "00:81:C4:E6:69:12", "-75", "11", "18:35:09"
///
/// The header is translated into the phone's language, so rows are recognised by their contents instead.
/// Each network has one row per sighting. An RSSI of 0 means it was not heard that time.
public enum AirPortImport {
    public static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> [AccessPoint] {
        var out: [MACAddress: AccessPoint] = [:]
        for line in text.split(whereSeparator: \.isNewline).prefix(200_000) {
            let f = fields(String(line))
            guard f.count >= 4, let m = f.indices.first(where: { $0 > 0 && isMAC(f[$0]) }), m + 2 < f.count,
                  let bssid = MACAddress(f[m]), let rssi = Int(f[m + 1]),
                  let ch = ReadingParser.number(f[m + 2]).map({ Int($0) }), (1...233).contains(ch) else { continue }
            guard (-120 ... -1).contains(rssi) else { continue }
            // An unquoted name may itself contain commas.
            let raw = f[..<m].joined(separator: ", ")
            let hidden = isHidden(raw)
            let seen = m + 3 < f.count ? time(f[m + 3], now: now, calendar: calendar) ?? now : now
            if var ap = out[bssid] {
                if seen >= ap.lastSeen { ap.rssi = rssi; ap.channel = ch; ap.band = band(ch); ap.lastSeen = seen }
                ap.firstSeen = min(ap.firstSeen, seen)
                if !hidden { ap.ssid = raw; ap.isHidden = false }
                out[bssid] = ap
            } else {
                out[bssid] = AccessPoint(bssid: bssid, ssid: hidden ? nil : raw, isHidden: hidden, channel: ch, band: band(ch),
                                         rssi: rssi, security: .unknown, firstSeen: seen, lastSeen: seen)
            }
        }
        return out.values.sorted { ($1.rssi, $0.bssid) < ($0.rssi, $1.bssid) }
    }

    /// The scan does not name the band. Numbers used only at 6 GHz are recognised; the few shared ones are taken as 2.4 or 5 GHz.
    static func band(_ ch: Int) -> Band {
        if ch <= 14 { return .ghz24 }
        return !Band.ghz5.channels.contains(ch) && (ch - 1) % 4 == 0 ? .ghz6 : .ghz5
    }

    static func isMAC(_ s: String) -> Bool { s.contains(":") && MACAddress(s) != nil }

    static func isHidden(_ s: String) -> Bool {
        s.isEmpty || s.utf8.allSatisfy { $0 == 0 } || ["network name unavailable", "(null)", "<hidden>"].contains(s.lowercased())
    }

    /// Only a time of day is given. One later than now must be from yesterday.
    static func time(_ s: String, now: Date, calendar: Calendar) -> Date? {
        guard let r = s.range(of: #"[0-9]{1,2}[:.][0-9]{2}([:.][0-9]{2})?"#, options: .regularExpression) else { return nil }
        let p = s[r].split(whereSeparator: { $0 == ":" || $0 == "." }).compactMap { Int($0) }
        guard p.count >= 2 else { return nil }
        var h = p[0]
        let l = s.lowercased()
        if l.contains("pm"), h < 12 { h += 12 } else if l.contains("am"), h == 12 { h = 0 }
        guard h < 24, p[1] < 60, let d = calendar.date(bySettingHour: h, minute: p[1], second: p.count > 2 ? min(p[2], 59) : 0, of: now) else { return nil }
        return d > now.addingTimeInterval(60) ? calendar.date(byAdding: .day, value: -1, to: d) : d
    }

    static func fields(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false, wasQuoted = false
        let c = Array(line)
        var i = 0
        func trimmed() -> String { wasQuoted ? cur : cur.trimmingCharacters(in: .whitespaces) }
        while i < c.count {
            if quoted {
                if c[i] == "\"" {
                    if i + 1 < c.count, c[i + 1] == "\"" { cur.append("\""); i += 1 } else { quoted = false }
                } else { cur.append(c[i]) }
            } else if c[i] == "\"" || c[i] == "\u{201C}", cur.allSatisfy(\.isWhitespace) { cur = ""; quoted = true; wasQuoted = true }
            else if c[i] == "," || c[i] == "\t" || c[i] == ";" { out.append(trimmed()); cur = ""; wasQuoted = false }
            else if !wasQuoted { cur.append(c[i]) }
            i += 1
        }
        out.append(trimmed())
        return out
    }
}

/// Networks that use the same name as another one but come from different router makers. Usually harmless
/// (mesh kits, extenders), sometimes a copycat, so it is worth a look and never proof.
public enum NameTwins {
    public static func find(for ap: AccessPoint, in all: [AccessPoint]) -> [AccessPoint] {
        guard let name = ap.ssid, !name.isEmpty, let v = ap.vendor else { return [] }
        return all.filter { $0.bssid != ap.bssid && $0.ssid == name && $0.vendor != nil && $0.vendor != v }
    }
}
