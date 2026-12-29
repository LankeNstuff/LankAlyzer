import Foundation

/// Offline manufacturer lookup from the bundled IEEE registry extract.
public final class VendorDB: Sendable {
    public static let shared = VendorDB()
    private let table: [String: String]

    init() {
        var t: [String: String] = [:]
        if let url = Bundle.module.url(forResource: "oui", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            t.reserveCapacity(56_000)
            for line in text.split(separator: "\n") {
                guard let tab = line.firstIndex(of: "\t") else { continue }
                t[String(line[..<tab])] = String(line[line.index(after: tab)...])
            }
        }
        table = t
    }

    public var count: Int { table.count }

    public func vendor(for mac: MACAddress) -> String? {
        guard !mac.isRandomized else { return nil }
        let h = mac.hex
        for n in [9, 7, 6] { if let v = table[String(h.prefix(n))] { return v } }
        return nil
    }
}
