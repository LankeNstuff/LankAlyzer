import XCTest
@testable import LankCore

final class CoreTests: XCTestCase {
    func testMAC() {
        XCTAssertEqual(MACAddress("a:b:c:1:2:3")?.description, "0A:0B:0C:01:02:03")
        XCTAssertEqual(MACAddress("FCFC48aabbcc")?.description, "FC:FC:48:AA:BB:CC")
        XCTAssertNil(MACAddress("zz:00:00:00:00:00")); XCTAssertNil(MACAddress("12345")); XCTAssertNil(MACAddress(""))
        XCTAssertTrue(MACAddress("02:00:00:00:00:01")!.isRandomized)
    }
    func testVendor() {
        XCTAssertGreaterThan(VendorDB.shared.count, 50_000)
        XCTAssertEqual(VendorDB.shared.vendor(for: MACAddress("FC:FC:48:01:02:03")!), "Apple")
        XCTAssertNil(VendorDB.shared.vendor(for: MACAddress("FE:FC:48:01:02:03")!), "private addresses have no vendor")
    }
    func testSubnet() {
        let s = Subnet(address: IPv4("192.168.1.37")!, netmask: IPv4("255.255.255.0")!)
        XCTAssertEqual(s.description, "192.168.1.0/24")
        XCTAssertEqual(s.scanTargets().count, 253)
        XCTAssertFalse(s.scanTargets().contains(s.address))
        let big = Subnet(address: IPv4("10.20.30.40")!, prefix: 8)
        XCTAssertEqual(big.scanTargets().count, 1021)
        XCTAssertTrue(big.scanTargets().allSatisfy(big.contains))
        XCTAssertEqual(Subnet(address: IPv4("10.0.0.0")!, prefix: 31).scanTargets().map(\.description), ["10.0.0.1"])
        XCTAssertEqual(Subnet(address: IPv4("1.2.3.4")!, prefix: 32).scanTargets(), [])
        XCTAssertNil(IPv4("1.2.3")); XCTAssertNil(IPv4("1.2.3.999"))
    }
    func testReading() {
        let r = ReadingParser.parse(url: URL(string: "lankalyzer://wifi?ssid=My%20Net&bssid=a4:83:e7:1:2:3&rssi=-52%20dBm&noise=-95&channel=37%20(6%20GHz)&tx=1,200.5&rx=864%20Mbps&standard=802.11be")!)!
        XCTAssertEqual(r.ssid, "My Net"); XCTAssertEqual(r.rssi, -52); XCTAssertEqual(r.snr, 43)
        XCTAssertEqual(r.band, .ghz6); XCTAssertEqual(r.rxMbps, 864)
        XCTAssertNil(ReadingParser.parse(url: URL(string: "lankalyzer://wifi?rssi=banana")!))
        XCTAssertNil(ReadingParser.parse(url: URL(string: "https://wifi?rssi=-50")!))
        XCTAssertNil(ReadingParser.make(rssi: "40").rssi)
        XCTAssertNil(ReadingParser.make(channel: "99999999999999999999").channel)
    }
    func testThousandsSeparators() {
        XCTAssertEqual(ReadingParser.make(tx: "1,200").txMbps, 1200)
        XCTAssertEqual(ReadingParser.make(tx: "1,200.5").txMbps, 1200.5)
        XCTAssertEqual(ReadingParser.make(tx: "1.200,5").txMbps, 1200.5)
        XCTAssertEqual(ReadingParser.make(tx: "864,5").txMbps, 864.5)
    }
    func testCongestion() {
        func ap(_ n: Int, _ ch: Int, _ b: Band, _ w: Int = 20, _ r: Int = -40) -> AccessPoint {
            AccessPoint(bssid: MACAddress(bytes: [0, 0, 0, 0, 0, UInt8(n)])!, ssid: "n\(n)", isHidden: false, channel: ch, band: b, widthMHz: w, rssi: r, security: .wpa2)
        }
        XCTAssertEqual(Congestion.recommended(for: .ghz24, accessPoints: [ap(1, 1, .ghz24), ap(2, 6, .ghz24)])?.channel, 11)
        XCTAssertNil(Congestion.recommended(for: .ghz5, accessPoints: [ap(1, 1, .ghz24)]))
        // An 80 MHz network on 44 fills 36-48 and nothing else.
        let l = Congestion.load(for: .ghz5, accessPoints: [ap(1, 44, .ghz5, 80)])
        XCTAssertEqual(l.filter { $0.networkCount > 0 }.map(\.channel), [36, 40, 44, 48])
        XCTAssertEqual(Congestion.span(channel: 100, band: .ghz5, widthMHz: 160), 5490...5650)
        XCTAssertEqual(Congestion.span(channel: 5, band: .ghz6, widthMHz: 40), 5945...5985)
    }
    func testKnownDevices() {
        var k = KnownDevices()
        let a = NetDevice(id: "1", ip: IPv4("10.0.0.2"), hostname: "tv.local")
        XCTAssertFalse(k.reconcile([a], networkKey: "n")[0].isNew, "first scan is the baseline")
        var moved = a; moved.ip = IPv4("10.0.0.9")
        let b = NetDevice(id: "2", ip: IPv4("10.0.0.2"), hostname: "stranger.local")
        XCTAssertEqual(k.reconcile([moved, b], networkKey: "n").map(\.isNew), [false, true])
        XCTAssertEqual(k.reconcile([moved, b], networkKey: "n").map(\.isNew), [false, false])
    }
    /// A quiet scan may only learn an address; a later deep scan that also learns the name must not raise an alarm.
    func testDeviceThatGainsANameIsNotNew() {
        var k = KnownDevices()
        _ = k.reconcile([NetDevice(id: "1", ip: IPv4("10.0.0.5"))], networkKey: "n")
        XCTAssertFalse(k.reconcile([NetDevice(id: "1", ip: IPv4("10.0.0.5"), hostname: "printer.local")], networkKey: "n")[0].isNew)
    }
    func testSensorRoundTrip() {
        let b = MACAddress("A4:83:E7:00:00:01")!, m = MACAddress("FC:FC:48:01:02:03")!
        let all: [SensorProtocol.Event] = [
            .accessPoint(bssid: b, ssid: "Café 📶", channel: 149, band: .ghz5, widthMHz: 80, rssi: -61, security: .wpa3),
            .accessPoint(bssid: b, ssid: nil, channel: 6, band: .ghz24, widthMHz: 20, rssi: -90, security: .open),
            .client(bssid: b, mac: m, rssi: -70, frames: 40_000), .reveal(bssid: b, ssid: "secret"),
            .status(channel: 11, batteryPercent: 80, firmware: "1.0"), .status(channel: 11, batteryPercent: nil, firmware: "")]
        for e in all {
            let d = SensorProtocol.encode(e)
            XCTAssertEqual(SensorProtocol.decode(d), e)
            for n in 0 ..< d.count { XCTAssertNil(SensorProtocol.decode(d.prefix(n)), "truncated message accepted") }
        }
    }
    func testAirState() {
        var s = AirState()
        let b = MACAddress("A4:83:E7:00:00:01")!, m = MACAddress("FC:FC:48:01:02:03")!
        s.apply(.client(bssid: b, mac: m, rssi: -50, frames: 1)); XCTAssertTrue(s.sorted.isEmpty)
        s.apply(.accessPoint(bssid: b, ssid: nil, channel: 6, band: .ghz24, widthMHz: 20, rssi: -50, security: .wpa2))
        s.apply(.client(bssid: b, mac: m, rssi: -50, frames: 2)); s.apply(.client(bssid: b, mac: m, rssi: -40, frames: 3))
        XCTAssertEqual(s.sorted[0].displayName, "Hidden network")
        XCTAssertEqual(s.sorted[0].clients.count, 1); XCTAssertEqual(s.sorted[0].clients[0].frames, 5)
        XCTAssertEqual(s.sorted[0].clients[0].vendor, "Apple")
        s.apply(.reveal(bssid: b, ssid: "attic"))
        s.apply(.accessPoint(bssid: b, ssid: nil, channel: 6, band: .ghz24, widthMHz: 20, rssi: -50, security: .wpa2))
        XCTAssertEqual(s.sorted[0].displayName, "attic"); XCTAssertTrue(s.sorted[0].isHidden)
    }
    func testMergerAndClassifier() {
        let gw = IPv4("10.0.0.1")!, me = IPv4("10.0.0.7")!, tv = IPv4("10.0.0.3")!
        var m = DeviceMerger(gateway: gw, selfIP: me)
        m.update(ip: tv, source: .ping, latencyMs: 9); m.update(ip: tv, source: .dns, hostname: "host3.lan")
        m.update(ip: tv, source: .bonjour, name: "Living Room", hostname: "Apple-TV.local", services: ["_airplay._tcp"], latencyMs: 12)
        m.update(ip: me, source: .system); m.update(ip: gw, source: .ping)
        XCTAssertEqual(m.sorted.map(\.kind), [.router, .phone, .tv])
        XCTAssertEqual(m.sorted[2].hostname, "Apple-TV.local"); XCTAssertEqual(m.sorted[2].latencyMs, 9)
    }
    func testExport() throws {
        let r = ScanRecord(mode: .active, networkKey: "k", networkName: "Home, sweet", devices: [NetDevice(id: "1", ip: IPv4("10.0.0.2"), name: "=HYPERLINK(\"x\")")])
        let csv = Exporter.csv(r)
        XCTAssertTrue(csv.contains("\"Home, sweet\"")); XCTAssertTrue(csv.contains("\"'=HYPERLINK(\"\"x\"\")\""))
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try d.decode([ScanRecord].self, from: Exporter.json([r]))[0].devices, [NetDevice(id: "1", ip: IPv4("10.0.0.2"), name: "=HYPERLINK(\"x\")", firstSeen: Date(timeIntervalSince1970: floor(r.devices[0].firstSeen.timeIntervalSince1970)), lastSeen: Date(timeIntervalSince1970: floor(r.devices[0].lastSeen.timeIntervalSince1970)))])
    }
}

final class KnownDeviceTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func dev(_ ip: String, host: String? = nil, name: String? = nil, me: Bool = false) -> NetDevice {
        NetDevice(id: ip, ip: IPv4(ip), name: name, hostname: host, isSelf: me, firstSeen: t0.addingTimeInterval(9e6))
    }
    func testNamedDeviceThatAnswersWithoutItsName() {
        var k = KnownDevices()
        _ = k.reconcile([dev("10.0.0.20", host: "tv.local")], networkKey: "n", at: t0)
        XCTAssertFalse(k.reconcile([dev("10.0.0.20")], networkKey: "n", at: t0 + 3600)[0].isNew)
        XCTAssertTrue(k.reconcile([dev("10.0.0.21")], networkKey: "n", at: t0 + 3600)[0].isNew)
        XCTAssertTrue(k.reconcile([dev("10.0.0.20")], networkKey: "n", at: t0 + 30 * 86400)[0].isNew, "an address says nothing after a month")
    }
    func testStrangerAtAKnownAddress() {
        var k = KnownDevices()
        _ = k.reconcile([dev("10.0.0.20", host: "tv.local")], networkKey: "n", at: t0)
        XCTAssertTrue(k.reconcile([dev("10.0.0.20", host: "stranger.local")], networkKey: "n", at: t0 + 60)[0].isNew)
    }
    func testSameHostHeardTwoWays() {
        var k = KnownDevices()
        _ = k.reconcile([dev("10.0.0.20", host: "TV.lan")], networkKey: "n", at: t0)
        XCTAssertFalse(k.reconcile([dev("10.0.0.33", host: "tv.local")], networkKey: "n", at: t0 + 60)[0].isNew)
    }
    func testOwnNameDoesNotVouchForStrangers() {
        var k = KnownDevices()
        _ = k.reconcile([dev("10.0.0.2", name: "iPhone", me: true)], networkKey: "n", at: t0)
        let r = k.reconcile([dev("10.0.0.2", name: "iPhone", me: true), dev("10.0.0.9", host: "iPhone-2.local", name: "iPhone")], networkKey: "n", at: t0 + 60)
        XCTAssertEqual(r.map(\.isNew), [false, true])
    }
    func testAddressBasedHostnamesIdentifyNobody() {
        XCTAssertNil(KnownDevices.hostLabel(dev("10.0.0.20", host: "host-10-0-0-20.lan")))
    }
    func testAnotherPlaceAndMove() {
        var k = KnownDevices()
        let home = ["a", "b", "c"].enumerated().map { dev("10.0.0.\($0.offset + 2)", host: $0.element + ".local") }
        let friend = ["x", "y", "z"].enumerated().map { dev("10.0.0.\($0.offset + 2)", host: $0.element + ".local") }
        _ = k.reconcile(home, networkKey: "net", at: t0)
        XCTAssertTrue(k.looksLikeAnotherPlace(friend, networkKey: "net"))
        XCTAssertFalse(k.looksLikeAnotherPlace(friend + [home[0]], networkKey: "net"))
        k.move(from: "net", to: "ssid:home")
        XCTAssertFalse(k.knows(networkKey: "net"))
        XCTAssertEqual(k.reconcile([home[0], friend[0]], networkKey: "ssid:home", at: t0 + 60).map(\.isNew), [false, true])
    }
}
