import Foundation
import LankCore
import UIKit

/// One scan of the joined network. A passive session only listens to Bonjour; nothing here contacts a device unless the mode is active.
@MainActor
final class ScanSession {
    let link: LinkInfo
    let mode: ScanMode
    var onUpdate: ((ScanProgress, [NetDevice]) -> Void)?
    /// Something other than this phone was heard from.
    private(set) var heardAnything = false
    private(set) var isDenied = false

    private let prober: Prober
    private let bonjour: BonjourScanner
    private var merger: DeviceMerger
    private var fallbackNames: [IPv4: String] = [:]
    private var stage = "Listening for announcements"
    private var fraction = 0.0
    private var isOver = false

    private static let listening = 12.0

    init(link: LinkInfo, mode: ScanMode, interface: String) {
        self.link = link
        self.mode = mode
        prober = Prober(interface: interface)
        bonjour = BonjourScanner(subnet: link.subnet)
        merger = DeviceMerger(gateway: link.gateway, selfIP: link.ip)
    }

    var devices: [NetDevice] {
        var m = merger
        for (ip, name) in fallbackNames {
            if let d = m.devices[ip], d.name == nil { m.update(ip: ip, source: .bonjour, name: name, at: d.lastSeen) }
        }
        return m.sorted.map { d in
            var d = d
            if d.vendor == nil { d.vendor = BonjourSighting.vendor(forModel: d.model) }
            return d
        }
    }

    /// `trusted` skips the wait for the Local Network question when access is already known to work.
    func run(trusted: Bool) async {
        merger.update(ip: link.ip, source: .system, name: UIDevice.current.name, model: Self.phoneModel)
        if let g = link.gateway { merger.update(ip: g, source: .system) }
        bonjour.onFinding = { [weak self] ip, s in MainActor.assumeIsolated { self?.heard(s, from: ip) } }
        bonjour.onDenied = { [weak self] in MainActor.assumeIsolated { self?.isDenied = true } }

        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                self.publish()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        bonjour.start()
        switch mode {
        case .passive: await listen()
        case .active: await probe(trusted: trusted)
        }
        ticker.cancel()
        bonjour.stop()
        isOver = true
    }

    private func publish() {
        guard !isOver else { return }
        let list = devices
        onUpdate?(ScanProgress(fraction: min(max(fraction, 0), 1), stage: stage, found: list.count), list)
    }

    /// True while a system question such as Local Network access covers the app.
    private var isCovered: Bool { UIApplication.shared.applicationState == .inactive }

    private func listen() async {
        var spent = 0.0
        while spent < Self.listening, !Task.isCancelled, !(isDenied && !heardAnything) {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if !isCovered { spent += 0.1 }
            fraction = spent / Self.listening
        }
    }

    // MARK: Active

    private func probe(trusted: Bool) async {
        if !trusted { await waitForAccess() }
        guard !Task.isCancelled else { return }

        let targets = link.subnet.scanTargets()
        stage = "Contacting \(targets.count) address\(targets.count == 1 ? "" : "es")"
        let answered = AddressSet()
        let prober = prober
        async let pings = prober.pingSweep(targets, onReply: { ip, ms in
            answered.insert(ip)
            Task { @MainActor in self.pinged(ip, ms) }
        })
        // Let ping go first: whatever answers it needs no connections.
        try? await Task.sleep(nanoseconds: 900_000_000)
        let ports = targets.count > 300 ? [443, 62078] : Prober.sweepPorts
        let sweep = await prober.tcpProbe(ports.flatMap { p in targets.map { (ip: $0, port: p) } },
                                          skip: { answered.contains($0) },
                                          onProgress: { f in Task { @MainActor in self.advance(to: 0.05 + 0.6 * f) } },
                                          onAnswer: { ip, port, state in
                                              answered.insert(ip)
                                              Task { @MainActor in self.connected(ip, [port: state]) }
                                          })
        for (ip, ms) in await pings { pinged(ip, ms) }
        for (ip, r) in sweep { connected(ip, r) }
        guard !Task.isCancelled else { return }

        let hosts = merger.devices.keys.filter { $0 != link.ip }.sorted()
        stage = "Checking ports on \(hosts.count) device\(hosts.count == 1 ? "" : "s")"
        advance(to: 0.65)
        let found = await prober.tcpProbe(Prober.commonPorts.flatMap { p in hosts.map { (ip: $0, port: p) } }, budget: 5,
                                          onProgress: { f in Task { @MainActor in self.advance(to: 0.65 + 0.25 * f) } })
        for (ip, r) in found { connected(ip, r) }
        guard !Task.isCancelled else { return }

        stage = "Looking up names"
        advance(to: 0.92)
        let unnamed = merger.devices.values.filter { !$0.isSelf && $0.hostname == nil }.compactMap(\.ip)
        for (ip, name) in await prober.reverseDNS(unnamed, timeout: 1.5) { merger.update(ip: ip, source: .dns, hostname: name) }
        advance(to: 1)
    }

    /// Until the person answers iOS's Local Network question every probe fails at once, and the whole sweep would be wasted.
    private func waitForAccess() async {
        stage = "Checking the connection"
        var spent = 0.0
        while !heardAnything, spent < 4, !Task.isCancelled {
            if isCovered { stage = "Waiting for permission" }
            let began = Date()
            if let g = link.gateway {
                if let ms = await prober.ping(g, timeout: 0.4) {
                    pinged(g, ms)
                } else {
                    let r = await prober.tcpProbe([(ip: g, port: 80), (ip: g, port: 443), (ip: g, port: 53)], timeout: 0.4)
                    if let states = r[g] { connected(g, states) }
                }
            }
            if heardAnything { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if !isCovered { spent += Date().timeIntervalSince(began) }
        }
    }

    // MARK: Results

    private func advance(to f: Double) { fraction = max(fraction, f) }

    private func note(_ ip: IPv4) { if ip != link.ip { heardAnything = true } }

    private func heard(_ s: BonjourSighting, from ip: IPv4) {
        guard !isOver else { return }
        note(ip)
        merger.update(ip: ip, source: .bonjour, name: s.name, hostname: s.hostname, model: s.model, mac: s.mac, services: [s.service])
        if let f = s.fallbackName, fallbackNames[ip] == nil { fallbackNames[ip] = f }
    }

    private func pinged(_ ip: IPv4, _ ms: Double) {
        guard !isOver else { return }
        note(ip)
        merger.update(ip: ip, source: .ping, latencyMs: ms)
    }

    private func connected(_ ip: IPv4, _ ports: [Int: Prober.PortState]) {
        guard !isOver, !ports.isEmpty else { return }
        note(ip)
        merger.update(ip: ip, source: .tcp, openPorts: ports.filter { $0.value == .open }.map(\.key))
    }

    /// "iPhone17,1"
    private static let phoneModel: String? = {
        var u = utsname()
        guard uname(&u) == 0 else { return nil }
        return withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()
}

private final class AddressSet: @unchecked Sendable {
    private let lock = NSLock()
    private var all: Set<IPv4> = []
    func insert(_ ip: IPv4) { lock.lock(); all.insert(ip); lock.unlock() }
    func contains(_ ip: IPv4) -> Bool { lock.lock(); defer { lock.unlock() }; return all.contains(ip) }
}
