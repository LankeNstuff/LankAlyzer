import Darwin
import Foundation
import LankCore

/// Listens for devices announcing themselves. This sends the standard multicast question to the whole network
/// and never contacts a single device. Main thread only.
final class BonjourScanner: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var onFinding: ((IPv4, BonjourSighting) -> Void)?
    /// iOS refused because Local Network access is off.
    var onDenied: (() -> Void)?

    /// Every lookup holds a file descriptor, and an active scan needs most of them for itself.
    private static let maxLookups = 16
    private static let maxServices = 500
    /// These name devices best, so they go first.
    private static let first = ["_airplay._tcp", "_companion-link._tcp", "_googlecast._tcp", "_raop._tcp", "_smb._tcp", "_hap._tcp", "_ipp._tcp"]
    /// Machines offering these usually describe their model in a separate record of the same name.
    private static let describesModel: Set<String> = ["_smb._tcp", "_afpovertcp._tcp", "_rfb._tcp", "_ssh._tcp", "_sftp-ssh._tcp"]

    private let subnet: Subnet
    private var types: [String] = []
    private var timer: Timer?
    private var browsers: [NetServiceBrowser] = []
    private var waiting: [NetService] = []
    private var resolving: [ObjectIdentifier: NetService] = [:]
    private var describing: [ObjectIdentifier: (service: NetService, ip: IPv4)] = [:]
    private var seen: Set<String> = []

    init(subnet: Subnet) {
        self.subnet = subnet
        super.init()
    }

    func start() {
        types = Self.first + Classifier.serviceNames.keys.filter { !Self.first.contains($0) }.sorted()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.browseNext() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        types = []
        browsers.forEach { $0.delegate = nil; $0.stop() }
        browsers = []
        waiting = []
        let active = Array(resolving.values) + describing.values.map(\.service)
        resolving = [:]
        describing = [:]
        active.forEach { $0.delegate = nil; $0.stopMonitoring(); $0.stop() }
    }

    private func browseNext() {
        guard !types.isEmpty else { timer?.invalidate(); timer = nil; return }
        let b = NetServiceBrowser()
        b.delegate = self
        // The default mode pauses while the person scrolls.
        b.remove(from: .main, forMode: .default)
        b.schedule(in: .main, forMode: .common)
        browsers.append(b)
        b.searchForServices(ofType: types.removeFirst() + ".", inDomain: "local.")
    }

    private func resolveNext() {
        while resolving.count < Self.maxLookups, !waiting.isEmpty {
            let s = waiting.removeFirst()
            resolving[ObjectIdentifier(s)] = s
            s.delegate = self
            s.remove(from: .main, forMode: .default)
            s.schedule(in: .main, forMode: .common)
            s.resolve(withTimeout: 5)
        }
    }

    private func finish(_ s: NetService) {
        guard resolving.removeValue(forKey: ObjectIdentifier(s)) != nil else { return }
        s.delegate = nil
        s.stop()
        resolveNext()
    }

    // MARK: NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard seen.count < Self.maxServices, seen.insert(service.type + "|" + service.name).inserted else { return }
        waiting.append(service)
        resolveNext()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        // kDNSServiceErr_PolicyDenied
        if errorDict[NetService.errorCode]?.intValue == -65570 { onDenied?() }
    }

    // MARK: NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard resolving[ObjectIdentifier(sender)] != nil else { return }
        // IPv6 addresses often arrive first. Keep waiting for one we can match with the rest of the scan.
        guard let ip = (sender.addresses ?? []).lazy.compactMap(Self.ipv4).first(where: { self.subnet.contains($0) }) else { return }
        let found = BonjourSighting(service: sender.type, instance: sender.name, hostname: sender.hostName,
                                    txt: sender.txtRecordData().map { TXTRecord.parse($0) } ?? [:])
        onFinding?(ip, found)
        if Self.describesModel.contains(found.service), describing.count < Self.maxLookups, seen.insert("info|" + sender.name).inserted {
            let info = NetService(domain: "local.", type: "_device-info._tcp.", name: sender.name)
            describing[ObjectIdentifier(info)] = (info, ip)
            info.delegate = self
            info.remove(from: .main, forMode: .default)
            info.schedule(in: .main, forMode: .common)
            info.startMonitoring()
        }
        finish(sender)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) { finish(sender) }
    func netServiceDidStop(_ sender: NetService) { finish(sender) }

    func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        guard let d = describing.removeValue(forKey: ObjectIdentifier(sender)) else { return }
        sender.delegate = nil
        sender.stopMonitoring()
        onFinding?(d.ip, BonjourSighting(service: sender.type, instance: sender.name, txt: TXTRecord.parse(data)))
    }

    private static func ipv4(_ data: Data) -> IPv4? {
        data.withUnsafeBytes { raw -> IPv4? in
            guard raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
            let a = raw.loadUnaligned(as: sockaddr_in.self)
            guard Int32(a.sin_family) == AF_INET else { return nil }
            return IPv4(value: UInt32(bigEndian: a.sin_addr.s_addr))
        }
    }
}
