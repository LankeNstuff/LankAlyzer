import XCTest
@testable import LankCore

final class AirPortImportTests: XCTestCase {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    let now = ISO8601DateFormatter().date(from: "2026-12-29T18:40:00Z")!

    /// Layout copied from a real German-language export.
    func testRealLayout() {
        let t = """
        SSID, BSS, RSSI, Kanal, Datum
        "qwerz", "00:81:C4:E6:69:12", "-75", "11", "18:35:09"
        "qwerz", "00:81:C4:E6:69:12", "-59", "11", "18:36:30"
        "qwerz", "00:81:C4:E6:69:12", "0", "11", "18:36:40"
        "BVG Wi-Fi", "00:81:C4:7C:7C:7F", "-48", "36", "18:35:39"
        "Network name unavailable", "a4:83:e7:1:2:3", "-80", "37", "18:35:39"
        "", "a4:83:e7:1:2:4", "-81", "149", "23:59:00"
        """
        let r = AirPortImport.parse(t, now: now, calendar: cal)
        XCTAssertEqual(r.map(\.rssi), [-48, -59, -80, -81])
        XCTAssertEqual(r.map(\.band), [.ghz5, .ghz24, .ghz6, .ghz5])
        XCTAssertEqual(r.map(\.isHidden), [false, false, true, true])
        XCTAssertEqual(r[1].lastSeen.timeIntervalSince(r[1].firstSeen), 81)
        XCTAssertLessThan(r[3].lastSeen, now, "a time later than now is yesterday's")
    }
    func testAwkwardInput() {
        XCTAssertEqual(AirPortImport.parse("hello\n\n,,,,\n\"", now: now).count, 0)
        let r = AirPortImport.parse("\"a \"\"b\"\", c\", \"00:81:C4:E6:69:12\", \"-40\", \"6\", \"6:35:09 PM\"\r\nplain, name,00:81:C4:E6:69:13,-41,6,18:00\n", now: now, calendar: cal)
        XCTAssertEqual(r.map(\.ssid), ["a \"b\", c", "plain, name"])
        XCTAssertEqual(now.timeIntervalSince(r[0].lastSeen), 291)
        XCTAssertEqual(AirPortImport.parse("\"x\", \"00:81:C4:E6:69:12\", \"-40\", \"6\", \"٦:٣٥:٠٩\"", now: now).count, 1, "other digits must not crash")
        XCTAssertEqual(AirPortImport.parse("\"x\",\"00:81:C4:E6:69:12\",\"-40\",\"999\"", now: now).count, 0)
    }
    func testTwins() {
        func ap(_ m: String, _ n: String?) -> AccessPoint { AccessPoint(bssid: MACAddress(m)!, ssid: n, isHidden: n == nil, channel: 1, band: .ghz24, rssi: -50, security: .unknown) }
        let a = ap("FC:FC:48:00:00:01", "home"), b = ap("00:04:3C:00:00:01", "home"), c = ap("FC:FC:48:00:00:02", "home"), d = ap("00:04:3C:00:00:02", nil)
        XCTAssertEqual(NameTwins.find(for: a, in: [a, b, c, d]), [b])
        XCTAssertEqual(NameTwins.find(for: d, in: [a, b, c, d]), [])
    }
}
