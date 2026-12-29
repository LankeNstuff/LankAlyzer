import Foundation

public enum TXTRecord {
    /// Keys are lowercased. The data comes from strangers, so damaged or oversized entries are simply cut short.
    public static func parse(_ data: Data) -> [String: String] {
        let b = [UInt8](data.prefix(8192))
        var out: [String: String] = [:], i = 0
        while i < b.count {
            let end = min(i + 1 + Int(b[i]), b.count)
            let entry = b[(i + 1) ..< end]
            i = end
            guard let eq = entry.firstIndex(of: UInt8(ascii: "=")), eq > entry.startIndex else { continue }
            let key = String(decoding: entry[..<eq], as: UTF8.self).lowercased()
            if out[key] == nil { out[key] = String(decoding: entry[entry.index(after: eq)...], as: UTF8.self) }
        }
        return out
    }
}

/// What one Bonjour announcement says about the device behind it.
public struct BonjourSighting: Equatable, Sendable {
    /// Without a trailing dot: "_airplay._tcp".
    public var service: String
    /// The name the owner gave the device.
    public var name: String?
    /// A service's own name. Better than nothing, but often a product or a web page.
    public var fallbackName: String?
    public var hostname: String?
    public var model: String?
    public var mac: MACAddress?

    /// Services whose instance name is the device's name.
    static let deviceNamed: Set<String> = ["_airplay._tcp", "_raop._tcp", "_companion-link._tcp", "_device-info._tcp", "_smb._tcp",
                                           "_afpovertcp._tcp", "_rfb._tcp", "_workstation._tcp", "_androidtvremote2._tcp", "_adisk._tcp"]
    /// Services whose instance name is an identifier, never worth showing.
    static let unnamed: Set<String> = ["_apple-mobdev2._tcp", "_matter._tcp", "_matterc._udp", "_spotify-connect._tcp", "_homekit._tcp",
                                       "_amzn-wplay._tcp", "_googlecast._tcp"]

    public init(service raw: String, instance: String, hostname: String? = nil, txt: [String: String] = [:]) {
        service = Self.trimDot(raw).lowercased()
        var label = instance
        switch service {
        case "_raop._tcp":
            // "A1B2C3D4E5F6@Living Room"
            if let at = instance.firstIndex(of: "@") {
                mac = Self.mac(String(instance[..<at]))
                label = String(instance[instance.index(after: at)...])
            }
        case "_apple-mobdev2._tcp":
            mac = Self.mac(String(instance.prefix { $0 != "@" }))
        case "_workstation._tcp":
            // "nas [a1:b2:c3:d4:e5:f6]"
            if let open = instance.lastIndex(of: "["), instance.hasSuffix("]") {
                mac = Self.mac(String(instance[instance.index(after: open)...].dropLast()))
                label = String(instance[..<open])
            }
        default: break
        }
        if mac == nil { mac = (txt["deviceid"] ?? txt["mac"]).flatMap(Self.mac) }

        let friendly = service == "_googlecast._tcp" ? txt["fn"] : service == "_amzn-wplay._tcp" ? txt["n"] : nil
        let shown = Self.clean(label).flatMap { Self.looksGenerated($0) ? nil : $0 }
        if let f = friendly.flatMap(Self.clean) {
            name = f
        } else if Self.deviceNamed.contains(service) {
            name = shown
        } else if !Self.unnamed.contains(service) {
            fallbackName = shown
        }
        self.hostname = hostname.map(Self.trimDot).flatMap(Self.clean)

        // On RAOP "md" lists metadata types and "am" is the model.
        let keys = service == "_raop._tcp" ? ["am"] : service == "_companion-link._tcp" ? ["rpmd"] : ["model", "md", "ty"]
        model = keys.lazy.compactMap { txt[$0] }.compactMap(Self.clean).first
    }

    static func trimDot(_ s: String) -> String { s.hasSuffix(".") ? String(s.dropLast()) : s }

    static func mac(_ s: String) -> MACAddress? {
        guard let m = MACAddress(s), !m.isMulticast, m.bytes.contains(where: { $0 != 0 }) else { return nil }
        return m
    }

    /// Drops control and text-direction characters, which could make one name imitate another, and limits the length.
    public static func clean(_ s: String) -> String? {
        let ok = s.unicodeScalars.filter { u in
            switch u.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse: return false
            case .format: return u.value == 0x200D // joins emoji
            default: return u.value != 0xFFFD
            }
        }
        let t = String(String.UnicodeScalarView(ok)).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(80))
    }

    /// Serial numbers and UUIDs.
    static func looksGenerated(_ s: String) -> Bool {
        let c = s.filter { $0 != "-" && $0 != ":" && $0 != "_" }
        return c.count >= 10 && c.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// Apple's own model codes name the maker even when no hardware address is known.
    public static func vendor(forModel model: String?) -> String? {
        guard let model, model.range(of: "^(iPhone|iPad|iPod|Mac|iMac|MacBook[A-Za-z]*|Macmini|MacPro|AppleTV|AudioAccessory|Watch|RealityDevice)[0-9]+,[0-9]+$",
                                     options: .regularExpression) != nil else { return nil }
        return "Apple"
    }
}
