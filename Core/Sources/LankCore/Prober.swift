import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Contacts devices on the local network with ping, plain TCP connections and reverse DNS. Used by active scans only.
/// Never sends a payload over TCP: a connection is opened and closed straight away.
/// Work runs on its own threads, so callers never block, and every call returns promptly when its task is cancelled.
/// Callbacks arrive on a background thread.
public struct Prober: Sendable {
    public enum PortState: Sendable { case open, refused }

    /// Ports used to find devices that ignore ping. A refusal is as good an answer as a connection.
    public static let sweepPorts = [443, 80, 62078, 445]
    /// Most telling first, because a scan that runs out of time drops the tail.
    public static let commonPorts = [80, 443, 445, 62078, 22, 8009, 7000, 631, 9100, 554, 5900, 53, 8080, 8443, 5000, 8060,
                                     8123, 32400, 548, 139, 3389, 8008, 1883]
    /// iOS allows a process about 256 file descriptors, and the app and Bonjour need some of them.
    public static let maxSockets = 72

    /// Keeps probes on this interface (Darwin only), so they cannot leave over a VPN or mobile data.
    public var interface: String?
    public init(interface: String? = nil) { self.interface = interface }

    // MARK: Ping

    /// Round-trip time in milliseconds, or nil when there was no answer in time.
    public func ping(_ ip: IPv4, timeout: TimeInterval = 1) async -> Double? {
        await pingSweep([ip], rounds: 1, timeout: timeout)[ip]
    }

    /// Pings every target once per round, skipping those that already answered.
    public func pingSweep(_ targets: [IPv4], rounds: Int = 2, spacing: TimeInterval = 0.003, timeout: TimeInterval = 1,
                          onReply: (@Sendable (IPv4, Double) -> Void)? = nil) async -> [IPv4: Double] {
        guard !targets.isEmpty else { return [:] }
        let ifc = interface
        return await onThread { stop in
            guard let p = Pinger(interface: ifc, onReply: onReply) else { return [:] }
            defer { p.finish() }
            for round in 0 ..< max(rounds, 1) {
                if round > 0 { p.listen(for: 0.3, stop: stop) }
                for t in targets where p.replies[t] == nil {
                    if stop.isStopped { return p.replies }
                    p.send(to: t, round: round)
                    if targets.count > 1 { p.listen(for: spacing, stop: stop) }
                }
            }
            p.listen(for: timeout, stop: stop, until: targets.count)
            return p.replies
        }
    }

    // MARK: TCP

    /// Tries every job and reports those that answered. `skip` is asked just before each connection.
    /// After `budget` seconds no new connections are started.
    @discardableResult
    public func tcpProbe(_ jobs: [(ip: IPv4, port: Int)], timeout: TimeInterval = 0.5, budget: TimeInterval = .infinity,
                         maxSockets: Int = Prober.maxSockets, skip: (@Sendable (IPv4) -> Bool)? = nil,
                         onProgress: (@Sendable (Double) -> Void)? = nil,
                         onAnswer: (@Sendable (IPv4, Int, PortState) -> Void)? = nil) async -> [IPv4: [Int: PortState]] {
        guard !jobs.isEmpty else { return [:] }
        let ifc = interface
        return await onThread { stop in
            var results: [IPv4: [Int: PortState]] = [:]
            var live: [(fd: Int32, job: Int, deadline: Double)] = []
            defer { for l in live { closeSocket(l.fd) } }
            var next = 0, starved = 0, reported = 0.0
            let began = uptime()

            func answer(_ job: Int, _ state: PortState) {
                let j = jobs[job]
                results[j.ip, default: [:]][j.port] = state
                onAnswer?(j.ip, j.port, state)
            }

            while !stop.isStopped {
                var launched = 0
                fill: while next < jobs.count, live.count < maxSockets, launched < 24, uptime() - began < budget {
                    let j = jobs[next]
                    if skip?(j.ip) == true { next += 1; continue }
                    switch startConnect(j.ip, j.port, interface: ifc) {
                    case let .pending(fd): live.append((fd, next, uptime() + timeout))
                    case let .done(state): if let state { answer(next, state) }
                    case .noDescriptor: break fill
                    }
                    next += 1; launched += 1
                }
                let more = next < jobs.count && uptime() - began < budget
                if live.isEmpty {
                    guard more else { break }
                    if launched == 0 {
                        // Out of file descriptors with none of our own to wait for. Give others two seconds to finish.
                        starved += 1
                        if starved > 100 { break }
                        usleep(20_000)
                    }
                    continue
                }
                starved = 0

                let wait = more && live.count < maxSockets ? 0.004 : min(0.05, max(0.001, live.map(\.deadline).min()! - uptime()))
                var fds = live.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
                _ = poll(&fds, nfds_t(fds.count), Int32((wait * 1000).rounded(.up)))
                let now = uptime()
                var keep: [(fd: Int32, job: Int, deadline: Double)] = []
                for (i, l) in live.enumerated() {
                    if fds[i].revents != 0 {
                        let e = socketError(l.fd)
                        if e == 0 { answer(l.job, .open) } else if e == ECONNREFUSED { answer(l.job, .refused) }
                        closeSocket(l.fd)
                    } else if now >= l.deadline {
                        closeSocket(l.fd)
                    } else {
                        keep.append(l)
                    }
                }
                live = keep

                let done = Double(next - live.count) / Double(jobs.count)
                if done - reported >= 0.01 { reported = done; onProgress?(done) }
            }
            return results
        }
    }

    public func openPorts(_ ip: IPv4, ports: [Int] = Prober.commonPorts, timeout: TimeInterval = 0.8) async -> [Int] {
        let r = await tcpProbe(ports.map { (ip, $0) }, timeout: timeout)
        return (r[ip] ?? [:]).filter { $0.value == .open }.keys.sorted()
    }

    // MARK: Reverse DNS

    public func reverseDNS(_ ip: IPv4, timeout: TimeInterval = 1.5) async -> String? {
        await reverseDNS([ip], timeout: timeout)[ip]
    }

    /// Looks up many names at once and returns whatever arrived within `timeout`.
    public func reverseDNS(_ ips: [IPv4], timeout: TimeInterval) async -> [IPv4: String] {
        guard !ips.isEmpty else { return [:] }
        let work = Lookups(ips)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                work.begin(c)
                // The system lookup cannot be interrupted. A stuck one is abandoned, and at most eight can be stuck.
                for _ in 0 ..< min(8, ips.count) {
                    let t = Thread { while let ip = work.next() { work.finish(ip, hostName(of: ip)) } }
                    t.name = "LankAlyzer names"
                    t.start()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { work.close() }
            }
        } onCancel: { work.close() }
    }
}

// MARK: - Threads

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}

private func onThread<T: Sendable>(_ body: @escaping @Sendable (StopFlag) -> T) async -> T {
    let flag = StopFlag()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { c in
            let t = Thread { c.resume(returning: body(flag)) }
            t.name = "LankAlyzer probe"
            t.start()
        }
    } onCancel: { flag.stop() }
}

private final class Lookups: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [IPv4], remaining: Int
    private var names: [IPv4: String] = [:]
    private var waiting: CheckedContinuation<[IPv4: String], Never>?
    private var closed = false

    init(_ ips: [IPv4]) { queue = ips.reversed(); remaining = ips.count }

    func begin(_ c: CheckedContinuation<[IPv4: String], Never>) {
        lock.lock()
        if closed { lock.unlock(); c.resume(returning: [:]); return }
        waiting = c
        lock.unlock()
    }
    func next() -> IPv4? { lock.lock(); defer { lock.unlock() }; return closed ? nil : queue.popLast() }
    func finish(_ ip: IPv4, _ name: String?) {
        lock.lock()
        if !closed { names[ip] = name }
        remaining -= 1
        let last = remaining == 0
        lock.unlock()
        if last { close() }
    }
    func close() {
        lock.lock()
        closed = true
        let c = waiting, n = names
        waiting = nil
        lock.unlock()
        c?.resume(returning: n)
    }
}

// MARK: - Sockets

private func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

private func closeSocket(_ fd: Int32) { _ = close(fd) }

private func withAddress<R>(_ ip: IPv4, _ port: Int, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
    var a = sockaddr_in()
    #if canImport(Darwin)
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = in_port_t(UInt16(truncatingIfNeeded: port).bigEndian)
    a.sin_addr.s_addr = ip.value.bigEndian
    return withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
}

private func makeSocket(_ kind: Int32, _ proto: Int32, interface: String?) -> Int32? {
    let fd = socket(AF_INET, kind, proto)
    guard fd >= 0 else { return nil }
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { closeSocket(fd); return nil }
    #if canImport(Darwin)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    if let interface {
        var index = Int32(if_nametoindex(interface))
        if index > 0 { setsockopt(fd, Int32(IPPROTO_IP), IP_BOUND_IF, &index, socklen_t(MemoryLayout<Int32>.size)) }
    }
    #endif
    return fd
}

#if canImport(Darwin)
private let streamKind = SOCK_STREAM, datagramKind = SOCK_DGRAM
#else
private let streamKind = Int32(SOCK_STREAM.rawValue), datagramKind = Int32(SOCK_DGRAM.rawValue)
#endif

private func socketError(_ fd: Int32) -> Int32 {
    var e: Int32 = 0
    var n = socklen_t(MemoryLayout<Int32>.size)
    return getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n) == 0 ? e : errno
}

private enum Started { case pending(Int32), done(Prober.PortState?), noDescriptor }

private func startConnect(_ ip: IPv4, _ port: Int, interface: String?) -> Started {
    guard let fd = makeSocket(streamKind, 6, interface: interface) else {
        return [EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(errno) ? .noDescriptor : .done(nil)
    }
    let r = withAddress(ip, port) { connect(fd, $0, $1) }
    let e = errno
    if r != 0 && (e == EINPROGRESS || e == EINTR) { return .pending(fd) }
    closeSocket(fd)
    return .done(r == 0 ? .open : e == ECONNREFUSED ? .refused : nil)
}

private func hostName(of ip: IPv4) -> String? {
    var out = [CChar](repeating: 0, count: 1025)
    let r = withAddress(ip, 0) { getnameinfo($0, $1, &out, socklen_t(out.count), nil, 0, NI_NAMEREQD) }
    guard r == 0 else { return nil }
    let name = out.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    let clean = BonjourSighting.clean(name.hasSuffix(".") ? String(name.dropLast()) : name)
    return clean == ip.description ? nil : clean
}

/// One ICMP echo socket. Confined to the thread that made it.
private final class Pinger {
    private let fd: Int32
    private let onReply: (@Sendable (IPv4, Double) -> Void)?
    /// Other pings may be running, and every ICMP socket on Darwin sees every reply, so ours carry a marker.
    private let token = (0 ..< 8).map { _ in UInt8.random(in: 0 ... 255) }
    private var sent: [IPv4: [Int: Double]] = [:]
    private var buffer = [UInt8](repeating: 0, count: 2048)
    private(set) var replies: [IPv4: Double] = [:]

    init?(interface: String?, onReply: (@Sendable (IPv4, Double) -> Void)?) {
        guard let fd = makeSocket(datagramKind, 1, interface: interface) else { return nil }
        self.fd = fd
        self.onReply = onReply
    }
    func finish() { closeSocket(fd) }

    func send(to ip: IPv4, round: Int) {
        let p = ICMPEcho.request(sequence: UInt16(truncatingIfNeeded: round), token: token)
        sent[ip, default: [:]][round] = uptime()
        for attempt in 0 ..< 3 {
            let n = p.withUnsafeBytes { raw in withAddress(ip, 0) { sendto(fd, raw.baseAddress!, raw.count, 0, $0, $1) } }
            // Unanswered address lookups can fill the send queue for a moment.
            guard n < 0, errno == ENOBUFS || errno == EAGAIN, attempt < 2 else { return }
            usleep(5_000)
        }
    }

    /// Collects replies for a while. `until` ends early once that many hosts have answered.
    func listen(for seconds: Double, stop: StopFlag, until count: Int = .max) {
        let end = uptime() + seconds
        while !stop.isStopped, replies.count < count {
            let left = end - uptime()
            guard left > 0 else { return }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, Int32((min(left, 0.05) * 1000).rounded(.up))) > 0 { receive() }
        }
    }

    private func receive() {
        for _ in 0 ..< 64 {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &len) }
            }
            if n < 0 { return }
            let ip = IPv4(value: UInt32(bigEndian: from.sin_addr.s_addr))
            guard let seq = ICMPEcho.replySequence(in: buffer[0 ..< n], token: token), replies[ip] == nil,
                  let start = sent[ip]?[Int(seq)] else { continue }
            let ms = (uptime() - start) * 1000
            replies[ip] = ms
            onReply?(ip, ms)
        }
    }
}

enum ICMPEcho {
    static func request(sequence: UInt16, token: [UInt8]) -> [UInt8] {
        var p: [UInt8] = [8, 0, 0, 0, token[0], token[1], UInt8(sequence >> 8), UInt8(sequence & 255)] + token
        p += [UInt8](repeating: 0, count: 40)
        let c = checksum(p)
        p[2] = UInt8(c >> 8); p[3] = UInt8(c & 255)
        return p
    }

    /// Darwin hands over the IP header as well, Linux does not. An echo reply starts with 0, an IPv4 header with 4.
    static func replySequence(in packet: ArraySlice<UInt8>, token: [UInt8]) -> UInt16? {
        var p = packet
        if let f = p.first, f >> 4 == 4 { p = p.dropFirst(Int(f & 15) * 4) }
        let b = Array(p)
        guard b.count >= 8 + token.count, b[0] == 0, b[1] == 0, Array(b[8 ..< 8 + token.count]) == token else { return nil }
        return UInt16(b[6]) << 8 | UInt16(b[7])
    }

    static func checksum(_ b: [UInt8]) -> UInt16 {
        var s: UInt32 = 0
        for i in stride(from: 0, to: b.count, by: 2) { s += UInt32(b[i]) << 8 | (i + 1 < b.count ? UInt32(b[i + 1]) : 0) }
        while s >> 16 != 0 { s = s & 0xFFFF + s >> 16 }
        return ~UInt16(s)
    }
}

// MARK: - Asking one device for its control page

extension Prober {
    /// Asks this one device, not the whole network, where it describes itself. That works without Apple's multicast permission.
    /// Returns only addresses on the device itself.
    public func descriptionPages(of ip: IPv4, timeout: TimeInterval = 1.6) async -> [URL] {
        let interface = interface
        return await withCheckedContinuation { done in
            Thread.detachNewThread { done.resume(returning: askForDescriptions(ip, interface: interface, timeout: timeout)) }
        }
    }
}

private func askForDescriptions(_ ip: IPv4, interface: String?, timeout: TimeInterval) -> [URL] {
    guard let fd = makeSocket(datagramKind, 0, interface: interface) else { return [] }
    defer { closeSocket(fd) }
    for target in ["upnp:rootdevice", "ssdp:all"] {
        let ask = [UInt8]("M-SEARCH * HTTP/1.1\r\nHOST: \(ip):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: \(target)\r\n\r\n".utf8)
        _ = withAddress(ip, 1900) { sendto(fd, ask, ask.count, 0, $0, $1) }
    }
    var found: [URL] = [], buffer = [UInt8](repeating: 0, count: 2048)
    let end = Date().addingTimeInterval(timeout)
    while found.count < 8 {
        let left = end.timeIntervalSinceNow
        guard left > 0 else { break }
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, Int32(left * 1000) + 1) > 0 else { break }
        var from = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &len) }
        }
        guard n > 0 else { break }
        guard IPv4(value: UInt32(bigEndian: from.sin_addr.s_addr)) == ip else { continue }
        for line in String(decoding: buffer[0 ..< n], as: UTF8.self).components(separatedBy: "\r\n") where line.lowercased().hasPrefix("location:") {
            if let url = URL(string: line.dropFirst(9).trimmingCharacters(in: .whitespaces)), url.scheme == "http", url.host == ip.description, !found.contains(url) {
                found.append(url)
            }
        }
    }
    return found
}
