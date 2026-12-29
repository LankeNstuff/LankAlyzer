import XCTest
@testable import LankCore

final class BonjourTests: XCTestCase {
    func txt(_ items: [String]) -> Data {
        var d = Data()
        for i in items { d.append(UInt8(i.utf8.count)); d.append(contentsOf: Array(i.utf8)) }
        return d
    }

    func testTXT() {
        XCTAssertEqual(TXTRecord.parse(txt(["Model=AppleTV14,1", "flag", "empty=", "=x", "model=second", "a=b=c"])),
                       ["model": "AppleTV14,1", "empty": "", "a": "b=c"])
        XCTAssertEqual(TXTRecord.parse(Data([200, 97, 61, 98])), ["a": "b"], "length past the end")
        XCTAssertEqual(TXTRecord.parse(Data()), [:])
        XCTAssertEqual(TXTRecord.parse(Data([0, 0, 0])), [:])
        var r = DemoRandom(state: 1)
        for _ in 0 ..< 200 { _ = TXTRecord.parse(Data((0 ..< 300).map { _ in UInt8.random(in: 0 ... 255, using: &r) })) }
        XCTAssertEqual(TXTRecord.parse((Data([9, 9]) + txt(["a=b"])).dropFirst(2)), ["a": "b"])
    }

    func testSightings() {
        let raop = BonjourSighting(service: "_raop._tcp.", instance: "A483E7010203@Living Room", hostname: "Living-Room.local.", txt: ["am": "AppleTV14,1", "md": "0,1,2"])
        XCTAssertEqual(raop.name, "Living Room"); XCTAssertEqual(raop.mac?.description, "A4:83:E7:01:02:03")
        XCTAssertEqual(raop.model, "AppleTV14,1"); XCTAssertEqual(raop.hostname, "Living-Room.local"); XCTAssertEqual(raop.service, "_raop._tcp")
        XCTAssertEqual(BonjourSighting(service: "_airplay._tcp", instance: "TV", txt: ["deviceid": "a4:83:e7:1:2:3"]).mac?.description, "A4:83:E7:01:02:03")
        XCTAssertNil(BonjourSighting(service: "_airplay._tcp", instance: "TV", txt: ["deviceid": "00:00:00:00:00:00"]).mac)
        let web = BonjourSighting(service: "_http._tcp", instance: "Admin page")
        XCTAssertNil(web.name); XCTAssertEqual(web.fallbackName, "Admin page")
        let cast = BonjourSighting(service: "_googlecast._tcp", instance: "Chromecast-0a1b2c3d4e5f", txt: ["fn": "Den", "md": "Chromecast"])
        XCTAssertEqual(cast.name, "Den"); XCTAssertEqual(cast.model, "Chromecast")
        let nas = BonjourSighting(service: "_workstation._tcp", instance: "nas [00:11:32:aa:bb:cc]")
        XCTAssertEqual(nas.name, "nas"); XCTAssertEqual(nas.mac?.description, "00:11:32:AA:BB:CC")
        let sync = BonjourSighting(service: "_apple-mobdev2._tcp", instance: "a4:83:e7:01:02:03@fe80::1-supportsRP")
        XCTAssertNil(sync.name); XCTAssertNil(sync.fallbackName); XCTAssertNotNil(sync.mac)
        XCTAssertNil(BonjourSighting(service: "_companion-link._tcp", instance: "3f2504e0-4f89-11d3-9a0c-0305e82c3301").name)
        XCTAssertEqual(BonjourSighting(service: "_airplay._tcp", instance: "\u{202E}TV\u{0}\n").name, "TV")
        XCTAssertNil(BonjourSighting(service: "_airplay._tcp", instance: " \u{200B} ").name)
        XCTAssertEqual(BonjourSighting(service: "_airplay._tcp", instance: String(repeating: "x", count: 9999)).name?.count, 80)
        XCTAssertNil(BonjourSighting(service: "_raop._tcp", instance: "@").name)
        XCTAssertNil(BonjourSighting(service: "_workstation._tcp", instance: "[]").name)
    }

    func testAppleModels() {
        XCTAssertEqual(BonjourSighting.vendor(forModel: "Mac15,3"), "Apple")
        XCTAssertNil(BonjourSighting.vendor(forModel: "Macaroni")); XCTAssertNil(BonjourSighting.vendor(forModel: nil))
        XCTAssertEqual(Classifier.kind(name: "Studio", hostname: nil, model: "Mac15,3", vendor: nil, services: ["_airplay._tcp"], ports: [], isGateway: false), .computer)
    }
}

final class EngineTests: XCTestCase {
    func testTraffic() {
        var m = TrafficMeter()
        XCTAssertNil(m.sample(rx: 4_000_000_000, tx: 0, time: 1), "the first sample has nothing to compare with")
        XCTAssertEqual(m.sample(rx: 4_001_250_000, tx: 125_000, time: 2)?.down ?? 0, 10, accuracy: 0.001)
        _ = m.sample(rx: UInt32.max - 624_999, tx: 0, time: 3)
        _ = m.sample(rx: UInt32.max - 624_999, tx: 0, time: 4)
        XCTAssertEqual(m.sample(rx: 625_000, tx: 0, time: 5)?.down ?? 0, 10, accuracy: 0.001, "wrapped")
        _ = m.sample(rx: 3_000_000_000, tx: 0, time: 6)
        XCTAssertNil(m.sample(rx: 0, tx: 0, time: 7), "restarted")
        XCTAssertNil(m.sample(rx: 10, tx: 0, time: 60), "gap")
    }

    func testStore() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = JSONFileStore(directory: dir)
        let missing = await s.load([Int].self, named: "a"); XCTAssertNil(missing)
        for i in 0 ..< 50 { s.save([i], named: "a") }
        let last = await s.load([Int].self, named: "a"); XCTAssertEqual(last, [49])
        try Data("{oops".utf8).write(to: dir.appendingPathComponent("a.json"))
        let bad = await s.load([Int].self, named: "a"); XCTAssertNil(bad)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("a.json.bak"), encoding: .utf8), "{oops")
        s.save([1], named: "a"); await s.flush()
        let fresh = await s.load([Int].self, named: "a"); XCTAssertEqual(fresh, [1])
        // Present but unreadable: leave it alone.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("b.json"), withIntermediateDirectories: true)
        let locked = await s.load([Int].self, named: "b"); XCTAssertNil(locked)
        s.save([1], named: "b"); await s.flush()
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("b.json").path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testFirstSeenIsKept() {
        var k = KnownDevices()
        let old = Date(timeIntervalSince1970: 1000), later = Date(timeIntervalSince1970: 9000)
        _ = k.reconcile([NetDevice(id: "1", ip: IPv4("10.0.0.5"), firstSeen: old)], networkKey: "n", at: old)
        let named = NetDevice(id: "1", ip: IPv4("10.0.0.5"), hostname: "printer.local", firstSeen: later)
        XCTAssertEqual(k.reconcile([named], networkKey: "n", at: later)[0].firstSeen, old)
        XCTAssertEqual(k.reconcile([named], networkKey: "n", at: later)[0].firstSeen, old, "kept once the address entry is used up")
        XCTAssertEqual(k.reconcile([named], networkKey: "other", at: later)[0].firstSeen, later)
    }

    func testAirStateBounds() {
        var s = AirState()
        func mac(_ i: Int) -> MACAddress { MACAddress(bytes: [0, 0, 0, 0, UInt8(i >> 8), UInt8(i & 255)])! }
        for i in 0 ..< 1000 {
            let t = Date(timeIntervalSince1970: Double(i))
            s.apply(.accessPoint(bssid: mac(i), ssid: "x", channel: 1, band: .ghz24, widthMHz: 20, rssi: -50, security: .open), at: t)
            s.apply(.client(bssid: mac(0), mac: mac(5000 + i), rssi: -50, frames: 1), at: t)
        }
        XCTAssertEqual(s.accessPoints.count, AirState.maxAccessPoints)
        XCTAssertEqual(s.accessPoints[mac(0)]!.clients.count, AirState.maxClients)
        XCTAssertTrue(s.accessPoints[mac(0)]!.clients.contains { $0.mac == mac(5999) }, "the quietest make room for new ones")
        s.prune(before: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(s.accessPoints.count, 100)
    }

    func testDemoAir() {
        var air = DemoAir(), state = AirState()
        func run(_ seconds: Int, focus: MACAddress? = nil) {
            for _ in 0 ..< seconds * 4 {
                for e in air.advance(by: 0.25, focus: focus) {
                    let back = SensorProtocol.decode(SensorProtocol.encode(e))
                    XCTAssertEqual(back, e)
                    if let back { state.apply(back) }
                }
            }
        }
        run(8)
        XCTAssertEqual(state.sorted.count, 14)
        XCTAssertEqual(state.sorted.filter { $0.isHidden && $0.ssid == nil }.count, 3)
        XCTAssertNotNil(state.status)
        run(60)
        XCTAssertEqual(state.sorted.filter(\.isHidden).count, 3)
        XCTAssertEqual(state.sorted.filter { $0.ssid == nil }.count, 2)
        let clients = state.sorted.flatMap(\.clients)
        XCTAssertTrue((28 ... 34).contains(clients.count), "\(clients.count)")
        XCTAssertGreaterThan(clients.filter { $0.mac!.isRandomized }.count, 8)
        XCTAssertEqual(clients.filter { $0.vendor == nil && !$0.mac!.isRandomized }.map(\.id), [])
        XCTAssertTrue(state.sorted.allSatisfy { $0.bssid.isRandomized || $0.vendor != nil })
        XCTAssertEqual(Set(state.sorted.map(\.band)), Set(Band.allCases))
        XCTAssertTrue(state.sorted.allSatisfy { (-100 ... -25).contains($0.rssi) && $0.band.channels.contains($0.channel) })
        let quiet = state.accessPoints[DemoHome.bssid]!.lastSeen
        run(5, focus: state.sorted.last!.bssid)
        XCTAssertEqual(state.accessPoints[DemoHome.bssid]!.lastSeen, quiet)
    }

    func testDemoHome() {
        for mode in ScanMode.allCases {
            var m = DeviceMerger(gateway: DemoHome.gateway, selfIP: DemoHome.phone)
            DemoHome.sightings(mode: mode).forEach { $0.apply(to: &m) }
            XCTAssertEqual(m.sorted.count, mode == .active ? 14 : 11)
            XCTAssertTrue(DemoHome.newDevices.allSatisfy { m.devices[$0] != nil })
            XCTAssertTrue(m.sorted[0].isGateway && m.sorted[1].isSelf)
            let kinds = Dictionary(uniqueKeysWithValues: m.sorted.map { ($0.displayName, $0.kind) })
            XCTAssertEqual(kinds["Reading Nook"], .speaker); XCTAssertEqual(kinds["Lounge TV"], .tv); XCTAssertEqual(kinds["Moss's MacBook"], .computer)
            XCTAssertEqual(kinds["Paper Dragon"], .printer); XCTAssertEqual(kinds["Fern's iPad"], .tablet); XCTAssertEqual(kinds["Shoebox"], .storage)
            XCTAssertEqual(kinds["This iPhone"], .phone); XCTAssertEqual(kinds["Mystery Teacup"], .smartHome)
            if mode == .passive {
                XCTAssertTrue(m.sorted.allSatisfy { $0.openPorts.isEmpty && $0.latencyMs == nil && $0.sources.isSubset(of: [.bonjour, .system]) })
            }
        }
    }

    func testDemoSignals() {
        var s = DemoSignals()
        for _ in 0 ..< 500 {
            let r = s.reading(at: .now), t = s.traffic()
            XCTAssertTrue((-75 ... -35).contains(r.rssi!)); XCTAssertGreaterThan(t.down, 0); XCTAssertGreaterThan(t.up, 0)
            if let l = s.latency() { XCTAssertTrue((2 ... 50).contains(l)) }
        }
    }
}
