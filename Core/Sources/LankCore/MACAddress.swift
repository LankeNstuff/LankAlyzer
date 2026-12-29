import Foundation

public struct MACAddress: Hashable, Codable, Sendable, CustomStringConvertible, Comparable {
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.bytes = bytes
    }

    /// Accepts "AA:BB:CC:DD:EE:FF", "aa-bb-…", "aabbccddeeff", and Apple's unpadded "a:b:c:1:2:3".
    public init?(_ text: String) {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "-" })
        if parts.count == 6 {
            let b = parts.compactMap { $0.count <= 2 ? UInt8($0, radix: 16) : nil }
            guard b.count == 6 else { return nil }
            bytes = b
        } else {
            let c = Array(text)
            guard c.count == 12, c.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
            bytes = stride(from: 0, to: 12, by: 2).map { UInt8(String(c[$0...$0 + 1]), radix: 16)! }
        }
    }

    public var description: String { bytes.map { String(format: "%02X", $0) }.joined(separator: ":") }
    public var hex: String { bytes.map { String(format: "%02X", $0) }.joined() }
    /// Locally administered: a private/randomised address, so a vendor lookup would be meaningless.
    public var isRandomized: Bool { bytes[0] & 0x02 != 0 }
    public var isMulticast: Bool { bytes[0] & 0x01 != 0 }

    public static func < (a: Self, b: Self) -> Bool { a.bytes.lexicographicallyPrecedes(b.bytes) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let m = MACAddress(s) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad MAC \(s)") }
        self = m
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
