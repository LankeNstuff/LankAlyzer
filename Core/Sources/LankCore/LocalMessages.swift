import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// An answer from a small web server inside a device.
public struct HTTPReply: Sendable {
    public let status: Int
    public let body: Data
    public var isOK: Bool { (200 ..< 300).contains(status) }
    public var text: String { String(decoding: body, as: UTF8.self) }
    public var json: Any? { try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) }
    public var object: [String: Any]? { json as? [String: Any] }

    public static func request(_ method: String, _ path: String, host: String, headers: [String: String] = [:], body: Data = Data()) -> Data {
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nAccept: */*\r\n"
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        if !body.isEmpty || method != "GET" { head += "Content-Length: \(body.count)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }

    /// Nil while the answer isn't complete. `isClosed` says that nothing more will come.
    public static func parse(_ data: Data, isClosed: Bool) -> HTTPReply? {
        let data = Data(data)
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", maxSplits: 2)
        guard first.count >= 2, first[0].hasPrefix("HTTP/"), let status = Int(first[1]) else { return nil }
        let rest = Data(data[split.upperBound...])
        // "Go ahead" comes before the real answer.
        if status == 100 { return parse(rest, isClosed: isClosed) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let c = line.firstIndex(of: ":") else { continue }
            headers[line[..<c].lowercased()] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        if status == 204 || status == 304 { return HTTPReply(status: status, body: Data()) }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            let (body, isWhole) = unchunk(rest)
            return isWhole || isClosed ? HTTPReply(status: status, body: body) : nil
        }
        if let n = headers["content-length"].flatMap({ Int($0) }), n >= 0 {
            return rest.count >= n ? HTTPReply(status: status, body: Data(rest.prefix(n))) : isClosed ? HTTPReply(status: status, body: rest) : nil
        }
        return isClosed ? HTTPReply(status: status, body: rest) : nil
    }

    private static func unchunk(_ data: Data) -> (Data, Bool) {
        let b = [UInt8](data)
        var out = Data(), i = 0
        while i < b.count {
            guard let end = b[i...].firstIndex(of: 10) else { return (out, false) }
            let size = String(decoding: b[i ..< end], as: UTF8.self).split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            guard let n = Int(size, radix: 16), n >= 0, n <= 1 << 24 else { return (out, false) }
            if n == 0 { return (out, true) }
            guard end + 1 + n <= b.count else { return (out, false) }
            out.append(contentsOf: b[(end + 1) ..< (end + 1 + n)])
            i = end + 1 + n + 2
        }
        return (out, false)
    }
}

/// A small, safe reading of an XML answer. Names come without their prefix.
public final class XMLNode {
    public let name: String
    public let attributes: [String: String]
    public fileprivate(set) var text = ""
    public fileprivate(set) var children: [XMLNode] = []
    init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }

    public static func parse(_ data: Data) -> XMLNode? {
        guard data.count <= 1 << 20 else { return nil }
        let reader = Reader(), parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        _ = parser.parse()
        return reader.root
    }

    /// The first with this name, at any depth.
    public func first(_ name: String) -> XMLNode? {
        for c in children {
            if c.name == name { return c }
            if let d = c.first(name) { return d }
        }
        return nil
    }
    public func all(_ name: String) -> [XMLNode] { children.flatMap { ($0.name == name ? [$0] : []) + $0.all(name) } }
    /// Trimmed, or nil when there is nothing.
    public func value(_ name: String) -> String? {
        guard let t = first(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: XMLNode?
        private var stack: [XMLNode] = [], count = 0
        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            count += 1
            guard count < 5000, stack.count < 40 else { p.abortParsing(); return }
            let node = XMLNode(name.split(separator: ":").last.map(String.init) ?? name, attributes)
            if let top = stack.last { top.children.append(node) } else if root == nil { root = node }
            stack.append(node)
        }
        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
        func parser(_ p: XMLParser, foundCharacters s: String) { stack.last?.text += s }
        func parser(_ p: XMLParser, foundCDATA d: Data) { stack.last?.text += String(decoding: d, as: UTF8.self) }
    }
}

/// UPnP, the shared standard most smart TVs, network speakers, receivers and routers understand.
public struct UPnPDevice: Sendable {
    public struct Service: Sendable, Hashable { public let type: String, path: String, port: Int }
    public let name: String?, maker: String?, model: String?
    public let services: [Service]

    /// Control addresses that point anywhere but this device are dropped.
    public init?(description: Data, page: URL) {
        guard let root = XMLNode.parse(description), root.name == "root", let host = page.host else { return nil }
        name = root.value("friendlyName").flatMap(BluetoothAdvert.cleanName)
        maker = root.value("manufacturer").flatMap(BluetoothAdvert.cleanName)
        model = root.value("modelName").flatMap(BluetoothAdvert.cleanName)
        let base = root.value("URLBase").flatMap(URL.init(string:)) ?? page
        services = root.all("service").prefix(64).compactMap { s in
            guard let type = s.value("serviceType"), let c = s.value("controlURL"), let url = URL(string: c, relativeTo: base)?.absoluteURL,
                  url.host == host, url.scheme == "http" else { return nil }
            return Service(type: type, path: url.path + (url.query.map { "?" + $0 } ?? ""), port: url.port ?? 80)
        }
    }

    /// For example "AVTransport", whatever its version.
    public func service(_ kind: String) -> Service? { services.first { $0.type.contains(":service:\(kind):") } }

    public static func call(_ action: String, on type: String, _ arguments: [(String, String)]) -> (headers: [String: String], body: Data) {
        let inner = arguments.map { "<\($0.0)>\(escape($0.1))</\($0.0)>" }.joined()
        let body = "<?xml version=\"1.0\" encoding=\"utf-8\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:\(action) xmlns:u=\"\(escape(type))\">\(inner)</u:\(action)></s:Body></s:Envelope>"
        return (["Content-Type": "text/xml; charset=\"utf-8\"", "SOAPACTION": "\"\(type)#\(action)\""], Data(body.utf8))
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// The printing standard behind AirPrint. Only asks for the printer's state; printing goes through iOS.
public enum IPP {
    public static func stateRequest(uri: String) -> Data {
        var d = Data([1, 1, 0, 0x0B, 0, 0, 0, 1, 1])
        func add(_ tag: UInt8, _ name: String, _ value: String) {
            d.append(tag)
            for s in [name, value] {
                let b = Data(s.utf8.prefix(1000))
                d.append(contentsOf: [UInt8(b.count >> 8), UInt8(b.count & 255)])
                d.append(b)
            }
        }
        add(0x47, "attributes-charset", "utf-8")
        add(0x48, "attributes-natural-language", "en")
        add(0x45, "printer-uri", uri)
        let wanted = ["printer-state", "printer-state-reasons", "printer-make-and-model", "printer-info", "marker-names", "marker-levels", "media-ready", "queued-job-count"]
        for (i, w) in wanted.enumerated() { add(0x44, i == 0 ? "requested-attributes" : "", w) }
        d.append(3)
        return d
    }

    public struct Status: Sendable {
        public struct Supply: Sendable, Hashable { public let name: String; public let percent: Int? }
        public var model: String?
        public var state: String
        public var problems: [String]
        public var supplies: [Supply]
        public var paper: [String]
        public var waiting: Int?
    }

    private enum Value { case number(Int), text(String) }

    public static func status(_ data: Data) -> Status? {
        let b = [UInt8](data)
        // The status code is below 0x0100 when the printer agreed.
        guard b.count > 9, b[2] == 0 else { return nil }
        var i = 8, all: [String: [Value]] = [:], last = ""
        func size() -> Int? {
            guard i + 2 <= b.count else { return nil }
            defer { i += 2 }
            return Int(b[i]) << 8 | Int(b[i + 1])
        }
        while i < b.count, b[i] != 3 {
            let tag = b[i]
            i += 1
            if tag < 0x10 { continue }
            guard let n = size(), i + n <= b.count else { break }
            if n > 0 { last = String(decoding: b[i ..< i + n], as: UTF8.self) }
            i += n
            guard let m = size(), i + m <= b.count else { break }
            let raw = b[i ..< i + m]
            i += m
            if (tag == 0x21 || tag == 0x23), m == 4 {
                all[last, default: []].append(.number(Int(Int32(bitPattern: raw.reduce(0) { $0 << 8 | UInt32($1) }))))
            } else if (0x41 ... 0x49).contains(tag) {
                all[last, default: []].append(.text(String(decoding: raw, as: UTF8.self)))
            }
        }
        func texts(_ key: String) -> [String] { (all[key] ?? []).compactMap { if case .text(let s) = $0 { return BluetoothAdvert.cleanName(s) } else { return nil } } }
        func numbers(_ key: String) -> [Int] { (all[key] ?? []).compactMap { if case .number(let n) = $0 { return n } else { return nil } } }
        guard let state = numbers("printer-state").first else { return nil }
        // Some printers put all names into one text.
        var names = texts("marker-names")
        if names.count == 1, names[0].contains(",") { names = names[0].split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) } }
        let levels = numbers("marker-levels")
        return Status(model: texts("printer-make-and-model").first ?? texts("printer-info").first,
                      state: state == 3 ? "Ready" : state == 4 ? "Printing" : "Stopped",
                      problems: texts("printer-state-reasons").compactMap(problem),
                      supplies: zip(names, levels).map { Status.Supply(name: $0.0, percent: (0 ... 100).contains($0.1) ? $0.1 : nil) },
                      paper: Array(texts("media-ready").prefix(4)), waiting: numbers("queued-job-count").first)
    }

    private static func problem(_ keyword: String) -> String? {
        var k = keyword
        for end in ["-report", "-warning", "-error"] where k.hasSuffix(end) { k.removeLast(end.count) }
        switch k {
        case "none", "": return nil
        case "media-empty", "media-needed": return "Out of paper"
        case "media-low": return "Paper is low"
        case "media-jam": return "Paper jam"
        case "toner-low": return "Toner is low"
        case "toner-empty": return "Toner is empty"
        case "marker-supply-low": return "Ink is low"
        case "marker-supply-empty": return "Ink is empty"
        case "door-open", "cover-open": return "A door or cover is open"
        case "paused": return "Paused"
        default:
            let words = k.replacingOccurrences(of: "-", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }
}

/// Google Cast messages: a length, then five small fields.
public enum CastWire {
    public static func encode(from: String = "sender-0", to: String, space: String, _ json: [String: Any]) -> Data {
        let text = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        var m = Data([0x08, 0])
        for (field, value) in [(UInt8(0x12), Data(from.utf8)), (0x1A, Data(to.utf8)), (0x22, Data(space.utf8))] { add(field, value, to: &m) }
        m.append(contentsOf: [0x28, 0])
        add(0x32, text, to: &m)
        let n = UInt32(m.count)
        return Data([UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]) + m
    }

    private static func add(_ field: UInt8, _ value: Data, to m: inout Data) {
        m.append(field)
        var n = value.count
        while n > 127 { m.append(UInt8(n & 127 | 128)); n >>= 7 }
        m.append(UInt8(n))
        m.append(value)
    }

    /// Takes whole messages off the front of the buffer. Nil when the stream makes no sense.
    public static func decode(_ buffer: inout Data) -> [(from: String, space: String, json: [String: Any])]? {
        var out: [(from: String, space: String, json: [String: Any])] = []
        while buffer.count >= 4 {
            let head = [UInt8](buffer.prefix(4))
            let n = Int(head[0]) << 24 | Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            guard n <= 1 << 20 else { return nil }
            guard buffer.count >= 4 + n else { break }
            let m = [UInt8](buffer.dropFirst(4).prefix(n))
            buffer = Data(buffer.dropFirst(4 + n))
            var i = 0, from = "", space = "", json: [String: Any] = [:]
            func number() -> Int? {
                var v = 0, shift = 0
                while i < m.count, shift < 35 {
                    let b = m[i]; i += 1
                    v |= Int(b & 127) << shift
                    if b < 128 { return v }
                    shift += 7
                }
                return nil
            }
            while i < m.count {
                guard let key = number() else { break }
                if key & 7 == 0 { guard number() != nil else { break }; continue }
                guard key & 7 == 2, let size = number(), i + size <= m.count else { break }
                let value = Data(m[i ..< i + size])
                i += size
                switch key >> 3 {
                case 2: from = String(decoding: value, as: UTF8.self)
                case 4: space = String(decoding: value, as: UTF8.self)
                case 6: json = (try? JSONSerialization.jsonObject(with: value)) as? [String: Any] ?? [:]
                default: break
                }
            }
            out.append((from, space, json))
        }
        return out
    }
}

/// TP-Link Kasa messages: a length, then lightly scrambled text.
public enum KasaWire {
    public static func encode(_ json: [String: Any]) -> Data {
        let text = [UInt8]((try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        var key: UInt8 = 171
        let body = text.map { b -> UInt8 in key ^= b; return key }
        let n = UInt32(body.count)
        return Data([UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + body)
    }
    /// Nil until the whole answer is there.
    public static func decode(_ data: Data) -> [String: Any]? {
        let b = [UInt8](data)
        guard b.count >= 4 else { return nil }
        let n = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
        guard n <= 1 << 20, b.count >= 4 + n else { return nil }
        var key: UInt8 = 171
        let text = b[4 ..< 4 + n].map { c -> UInt8 in defer { key = c }; return key ^ c }
        return (try? JSONSerialization.jsonObject(with: Data(text))) as? [String: Any]
    }
}
