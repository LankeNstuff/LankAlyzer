import Foundation

/// Nicknames, notes and trust appear for devices that carry them. See `ScanRecord.labelled(_:)`.
public enum Exporter {
    public static func json(_ records: [ScanRecord]) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(records)
    }

    public static func csv(_ record: ScanRecord) -> String {
        let f = ISO8601DateFormatter()
        var rows = [["type", "network", "name", "kind", "ip", "mac", "vendor", "rssi_dbm", "channel", "band", "security", "latency_ms",
                     "open_ports", "services", "new", "first_seen", "last_seen", "nickname", "trusted", "note"]]
        func client(_ d: NetDevice, _ net: String) -> [String] {
            ["device", net, d.displayName, d.kind.rawValue, d.ip?.description ?? "", d.mac?.description ?? "", d.vendor ?? "",
             d.rssi.map(String.init) ?? "", "", "", "", d.latencyMs.map { String(format: "%.1f", $0) } ?? "",
             d.openPorts.map(String.init).joined(separator: " "), d.services.joined(separator: " "), d.isNew ? "yes" : "no",
             f.string(from: d.firstSeen), f.string(from: d.lastSeen), d.nickname ?? "", d.isTrusted == true ? "yes" : "no", d.note ?? ""]
        }
        rows += record.devices.map { client($0, record.networkName) }
        for ap in record.accessPoints {
            rows.append(["network", ap.displayName, ap.displayName, ap.isHidden ? "Hidden" : "Visible", "", ap.bssid.description, ap.vendor ?? "",
                         String(ap.rssi), String(ap.channel), ap.band.rawValue, ap.security.label, "", "", "", "",
                         f.string(from: ap.firstSeen), f.string(from: ap.lastSeen), "", "", ""])
            rows += ap.clients.map { client($0, ap.displayName) }
        }
        return rows.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Quotes fields, and defuses names a stranger could broadcast to run as a spreadsheet formula.
    static func escape(_ s: String) -> String {
        var t = s
        if let c = t.first, "=+@\t\r".contains(c) || (c == "-" && Double(t) == nil) { t = "'" + t }
        return t.contains(where: { ",\"\n\r\r\n".contains($0) }) ? "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : t
    }
}
