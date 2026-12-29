import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import LankCore

// Outside the test class, where `bind` would mean NSObject's method on a Mac.
/// A socket listening on a free localhost port.
private func listener() -> (fd: Int32, port: Int) {
    #if canImport(Darwin)
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    var a = sockaddr_in()
    #if canImport(Darwin)
    a.sin_len = 16
    #endif
    a.sin_family = sa_family_t(AF_INET)
    a.sin_addr.s_addr = IPv4("127.0.0.1")!.value.bigEndian
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &a) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            XCTAssertEqual(bind(fd, $0, len), 0)
            XCTAssertEqual(listen(fd, 64), 0)
            XCTAssertEqual(getsockname(fd, $0, &len), 0)
        }
    }
    return (fd, Int(UInt16(bigEndian: a.sin_port)))
}

/// A port nobody uses. It has to be fully closed: Darwin silently drops connections to a port that is bound but not listening.
private func refusedPort() -> Int {
    let l = listener()
    close(l.fd)
    return l.port
}

final class ProberTests: XCTestCase {
    let home = IPv4("127.0.0.1")!
    let nowhere = IPv4("192.0.2.1")! // reserved for documentation, never answers

    func openDescriptors() -> Int { (0 ..< 1024).filter { fcntl($0, F_GETFD) != -1 }.count }
    func jobs(_ n: Int, _ port: Int = 80) -> [(ip: IPv4, port: Int)] { (0 ..< n).map { (ip: IPv4(value: nowhere.value + UInt32($0)), port: port) } }

    func testOpenAndRefused() async {
        let a = listener(), refused = refusedPort()
        defer { close(a.fd) }
        let r = await Prober().tcpProbe([(home, a.port), (home, refused)])
        XCTAssertEqual(r[home], [a.port: .open, refused: .refused])
        let open = await Prober().openPorts(home, ports: [refused, a.port])
        XCTAssertEqual(open, [a.port])
    }

    func testManyConnectionsLeakNothing() async {
        let a = listener(), refused = refusedPort()
        defer { close(a.fd) }
        _ = await Prober().tcpProbe([(home, a.port)])
        let before = openDescriptors()
        let work = (0 ..< 40).map { _ in (ip: home, port: a.port) } + (0 ..< 1000).map { _ in (ip: home, port: refused) } + jobs(60)
        _ = await Prober().tcpProbe(work, timeout: 0.1)
        XCTAssertEqual(openDescriptors(), before)
    }

    func testSkipAndBudget() async {
        let refused = refusedPort()
        let skipped = await Prober().tcpProbe([(home, refused)], skip: { _ in true })
        XCTAssertTrue(skipped.isEmpty)
        let late = await Prober().tcpProbe([(home, refused)], budget: 0)
        XCTAssertTrue(late.isEmpty)
    }

    func testCancellationIsPromptAndLeaksNothing() async throws {
        let before = openDescriptors()
        let work = jobs(253), targets = work.map(\.ip), dead = nowhere
        let t0 = Date()
        let tcp = Task { await Prober().tcpProbe(work, timeout: 20) }
        let ping = Task { await Prober().pingSweep(targets, spacing: 0.05, timeout: 20) }
        let dns = Task { await Prober().reverseDNS([dead], timeout: 20) }
        try await Task.sleep(nanoseconds: 200_000_000)
        tcp.cancel(); ping.cancel(); dns.cancel()
        _ = await tcp.value; _ = await ping.value; _ = await dns.value
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
        // An abandoned name lookup may keep its own socket until the system gives up on it.
        XCTAssertLessThanOrEqual(openDescriptors(), before + 1)
        let already = Task { () -> Bool in
            while !Task.isCancelled { await Task.yield() }
            return await Prober().tcpProbe([(dead, 80)], timeout: 20).isEmpty
        }
        already.cancel()
        let empty = await already.value
        XCTAssertTrue(empty)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2)
    }

    func testRunningOutOfDescriptors() async {
        let refused = refusedPort()
        var old = rlimit()
        #if canImport(Darwin)
        let kind = RLIMIT_NOFILE
        #else
        let kind = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
        #endif
        XCTAssertEqual(getrlimit(kind, &old), 0)
        var low = old
        low.rlim_cur = rlim_t(((0 ..< 1024).last { fcntl($0, F_GETFD) != -1 } ?? 0) + 6)
        XCTAssertEqual(setrlimit(kind, &low), 0)
        let r = await Prober().tcpProbe(jobs(40) + [(home, refused)], timeout: 0.05)
        XCTAssertEqual(setrlimit(kind, &old), 0)
        XCTAssertEqual(r[home], [refused: .refused], "should wait for free descriptors instead of dropping work")
    }

    /// 253 silent addresses on four ports have to fit in the time an active scan allows.
    func testSilentNetworkSweepTime() async {
        let targets = Subnet(address: nowhere, prefix: 24).scanTargets()
        let t0 = Date()
        _ = await Prober().tcpProbe(Prober.sweepPorts.flatMap { p in targets.map { (ip: $0, port: p) } })
        XCTAssertLessThan(Date().timeIntervalSince(t0), 9)
    }

    func testPing() async throws {
        guard let ms = await Prober().ping(home, timeout: 1) else { throw XCTSkip("this machine does not allow unprivileged ping") }
        XCTAssertLessThan(ms, 100)
        #if canImport(Darwin)
        let other = home // 127.0.0.2 is not set up on Apple systems
        #else
        let other = IPv4("127.0.0.2")!
        #endif
        let r = await Prober().pingSweep([home, nowhere, other], timeout: 0.3)
        XCTAssertEqual(Set(r.keys), [home, other])
    }

    func testEchoPackets() {
        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        var p = ICMPEcho.request(sequence: 513, token: token)
        XCTAssertEqual(ICMPEcho.checksum(p), 0, "a packet including its checksum sums to zero")
        XCTAssertNil(ICMPEcho.replySequence(in: p[...], token: token), "a request is not a reply")
        p[0] = 0
        XCTAssertEqual(ICMPEcho.replySequence(in: p[...], token: token), 513)
        let withHeader = [0x46] + [UInt8](repeating: 0, count: 23) + p
        XCTAssertEqual(ICMPEcho.replySequence(in: withHeader[...], token: token), 513, "Darwin includes the IP header")
        XCTAssertNil(ICMPEcho.replySequence(in: p[...], token: token.reversed()))
        for n in 0 ..< 16 { XCTAssertNil(ICMPEcho.replySequence(in: p[0 ..< n], token: token)) }
        XCTAssertNil(ICMPEcho.replySequence(in: [0x4F, 1, 2][...], token: token))
    }

    func testReverseDNS() async {
        let none = await Prober().reverseDNS([], timeout: 1)
        XCTAssertTrue(none.isEmpty)
        let t0 = Date()
        _ = await Prober().reverseDNS([nowhere, home], timeout: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
    }

    func testEveryProbedPortHasAName() {
        for p in Prober.commonPorts + Prober.sweepPorts { XCTAssertFalse(Classifier.portName(p).hasPrefix("Port ")) }
        XCTAssertEqual(Set(Prober.commonPorts).count, 23)
    }
}
