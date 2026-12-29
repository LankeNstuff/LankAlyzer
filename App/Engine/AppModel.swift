import SwiftUI
import UIKit
import LankCore

// Screens rely on exactly these names.

struct LinkInfo: Equatable, Sendable {
    var ip: IPv4
    var prefix: Int
    var gateway: IPv4?
    var ipv6: [String] = []
    /// Only when iOS lets the app read it (needs an entitlement most sideloads lack). Otherwise names come from Shortcuts.
    var systemSSID: String?
    var systemBSSID: MACAddress?
    var subnet: Subnet { Subnet(address: ip, prefix: prefix) }
}

struct ScanProgress: Equatable, Sendable {
    var fraction: Double
    /// Short, plain present-tense phrase: "Listening for announcements", "Contacting 253 addresses".
    var stage: String
    var found: Int
}

struct TrafficSample: Identifiable, Equatable, Sendable { let date: Date; let downMbps: Double; let upMbps: Double; var id: Date { date } }
struct LatencySample: Identifiable, Equatable, Sendable { let date: Date; let ms: Double?; var id: Date { date } }

enum SensorState: Equatable, Sendable {
    case off, bluetoothUnavailable(String), searching, connecting, connected(name: String), demo
}

/// Where the nearby networks on screen came from.
enum AirSource: Equatable, Sendable { case none, sensor, demo, imported(Date) }

enum LocalNetworkAccess: Equatable, Sendable { case unknown, allowed, probablyDenied }

@MainActor @Observable
final class AppModel {
    /// The one instance shared by the screens and the Shortcuts action.
    static let shared = AppModel()
    nonisolated static let unnamedNetwork = "This network"

    // Link
    private(set) var link: LinkInfo?                    // nil when not on Wi-Fi
    private(set) var localNetworkAccess: LocalNetworkAccess = .unknown
    /// Latest Shortcuts reading that belongs to the joined network and is under 12 h old.
    var currentReading: WiFiReading? { readings.last(where: Self.isRecent) }
    /// Best available name: Shortcuts, system, a name the user gave it, else "This network".
    var networkName: String {
        readName ?? link?.systemSSID ?? link.flatMap { networks.names[Self.addressKey($0)] } ?? Self.unnamedNetwork
    }

    // Scan of the joined network
    var mode: ScanMode = Preferences.mode {             // persisted
        didSet { if !isDemo { Preferences.mode = mode } }
    }
    private(set) var progress: ScanProgress?            // nil when idle
    var isScanning: Bool { progress != nil }
    private(set) var devices: [NetDevice] = []          // live during a scan
    private(set) var lastScan: ScanRecord?
    private(set) var scanError: String?
    private(set) var inspectingID: String?

    // Nearby networks (sensor, demo or an import from AirPort Utility)
    private(set) var accessPoints: [AccessPoint] = []
    private(set) var airSource: AirSource = .none
    private(set) var sensor: SensorState = .off
    private(set) var sensorBattery: Int?
    private(set) var sensorFirmware: String?
    var isDemo: Bool { sensor == .demo }
    private(set) var focusedBSSID: MACAddress?

    // Live graphs. Run only while the Live screen is visible.
    /// Only those taken on the joined network.
    private(set) var readings: [WiFiReading] = []       // oldest first, capped at 600
    private(set) var traffic: [TrafficSample] = []      // 1 Hz, capped at 120; reads iOS counters, sends nothing
    private(set) var latency: [LatencySample] = []      // 1 Hz, capped at 120; active, pings the router
    var latencyEnabled: Bool = Preferences.latency {    // persisted
        didSet {
            if !isDemo { Preferences.latency = latencyEnabled }
            if !latencyEnabled { latency = [] }
        }
    }

    // History
    private(set) var history: [ScanRecord] = []         // newest first, capped at 200, persisted

    // Names the person gave to devices. See `label(for:)`.
    private var labels = DeviceBook()                   // persisted
    /// Exist in memory only, and vanish when the demo ends.
    private var demoLabels = DeviceBook()
    /// Key of the joined network in `labels`. Kept, because working it out for every row of a list would be slow.
    private var labelNetwork: String?
    /// The last scan heard another place that uses the same addresses, so an address says nothing about a device here.
    private var isElsewhere = false

    // Alerts
    var alertsEnabled: Bool = Preferences.alerts {      // persisted; asks for permission when switched on
        didSet {
            Preferences.alerts = alertsEnabled
            guard alertsEnabled, !oldValue else { return }
            notifier.askPermission { [weak self] granted in
                MainActor.assumeIsolated { if !granted { self?.alertsEnabled = false } }
            }
        }
    }

    // MARK: Private state

    /// A shortcut may send the name only now and then, so an earlier reading can still supply it.
    private var readName: String? { readings.last { $0.ssid != nil && Self.isRecent($0) }?.ssid }
    private static func isRecent(_ r: WiFiReading) -> Bool { Date().timeIntervalSince(r.date) < 12 * 3600 }

    private var networks = Store.Networks()
    @ObservationIgnored private let store = Store()
    @ObservationIgnored let monitor = NetworkMonitor()
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private var known = KnownDevices()
    /// Every stored reading, whichever network it came from.
    @ObservationIgnored private var allReadings: [WiFiReading] = []
    /// The network really joined, also while the demo shows an invented one.
    @ObservationIgnored private(set) var realLink: LinkInfo?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var isLoaded = false
    /// Changes whenever results still on their way would belong to another network.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var scan: (id: UUID, task: Task<Void, Never>, session: ScanSession?)?
    /// Kept so that changing networks or starting the demo stops it at once.
    @ObservationIgnored private var inspectWork: Task<(best: Double?, answers: [Int: Prober.PortState], name: String?), Never>?
    @ObservationIgnored private var liveTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var meter = TrafficMeter()

    @ObservationIgnored private var sensorLink: SensorLink?
    @ObservationIgnored private var air = AirState()
    @ObservationIgnored private var airChanged = false
    @ObservationIgnored private var airTask: Task<Void, Never>?
    @ObservationIgnored private var lastFocus = Date.distantPast
    @ObservationIgnored private var airImport: Store.AirImport?

    private struct RealState { var history: [ScanRecord], access: LocalNetworkAccess, mode: ScanMode, latencyEnabled: Bool }
    @ObservationIgnored private var real: RealState?
    @ObservationIgnored private var demoAir = DemoAir()
    @ObservationIgnored private var demoSignals = DemoSignals()
    @ObservationIgnored private var demoTicks = 0

    // MARK: Start

    /// Called once from the app entry point.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        notifier.start()
        if alertsEnabled { notifier.ifDenied { [weak self] in MainActor.assumeIsolated { self?.alertsEnabled = false } } }
        // Reading the vendor list takes a moment, so do it before a screen needs it.
        Task.detached(priority: .utility) { _ = VendorDB.shared.count }
        monitor.onChange = { [weak self] l in MainActor.assumeIsolated { self?.linkChanged(to: l) } }
        monitor.start()
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.refresh() }
        }
        load()
        if ProcessInfo.processInfo.arguments.contains("-demo") { setDemo(true) }
    }

    private func load() {
        guard loading == nil else { return }
        loading = Task {
            let saved = await store.load()
            known = saved.known
            labels = saved.labels
            networks = saved.networks
            let fresh = saved.readings.filter { Date().timeIntervalSince($0.date) < 24 * 3600 }
            let arrived = !allReadings.isEmpty
            allReadings = Array((fresh + allReadings).sorted { $0.date < $1.date }.suffix(600))
            if isDemo { real?.history += saved.history } else { history += saved.history }
            if airImport == nil { airImport = saved.airImport }
            isLoaded = true
            if arrived { store.save(allReadings) }
            guard !isDemo else { return }
            if airSource == .none { showAirImport() }
            refreshReadings()
            if scan == nil, lastScan == nil { showLastScan() }
        }
    }

    // MARK: Link

    /// For a network whose name is unknown.
    private static func addressKey(_ l: LinkInfo) -> String {
        NetworkIdentity.key(ssid: nil, subnet: l.subnet.description, gateway: l.gateway?.description)
    }

    private func networkKey(_ l: LinkInfo) -> String {
        let ssid = readName ?? l.systemSSID ?? networks.ssids[Self.addressKey(l)]
        return NetworkIdentity.key(ssid: ssid, subnet: l.subnet.description, gateway: l.gateway?.description)
    }

    private func linkChanged(to new: LinkInfo?) {
        let old = realLink
        realLink = new
        if let new, let ssid = new.systemSSID { remember(ssid: ssid, for: new) }
        guard !isDemo else { return }
        link = new
        // iOS may report the router a moment after the address, which is not a change of network.
        let gainedRouter = old?.gateway == nil && new?.gateway != nil
        let moved = old?.ip != new?.ip || old?.prefix != new?.prefix || (old?.gateway != new?.gateway && !gainedRouter)
        refreshReadings()
        if moved { localNetworkAccess = .unknown; isElsewhere = false; inspectWork?.cancel() }
        guard moved else {
            if gainedRouter, scan == nil, lastScan == nil { showLastScan() }
            return
        }
        epoch += 1
        let interrupted = scan != nil
        cancelScan()
        traffic = []
        latency = []
        meter = TrafficMeter()
        showLastScan()
        scanError = !interrupted ? nil
            : new == nil ? "Wi-Fi disconnected during the scan. Join a network, then scan again."
            : "This iPhone changed networks during the scan. Scan again to see this network."
    }

    /// Shows the latest saved scan of the joined network, or nothing. Many networks use the same addresses,
    /// so this phone must also still have the address it had then.
    private func showLastScan() {
        lastScan = link.flatMap { l in
            let key = networkKey(l)
            return history.first { r in r.networkKey == key && r.devices.contains { $0.isSelf && $0.ip == l.ip } }
        }
        devices = lastScan?.devices ?? []
    }

    private func remember(ssid: String, for l: LinkInfo) {
        let address = Self.addressKey(l)
        guard l.gateway != nil, networks.ssids[address] != ssid else { return }
        if networks.ssids[address] == nil {
            // The network was only known by its addresses until now. Keep what was learned about it.
            let named = NetworkIdentity.key(ssid: ssid, subnet: nil, gateway: nil)
            if labels.hasLabels(networkKey: address) {
                labels.move(from: address, to: named)
                saveLabels()
            }
            if known.knows(networkKey: address), !known.knows(networkKey: named) {
                known.move(from: address, to: named)
                if networks.activelyScanned.remove(address) != nil { networks.activelyScanned.insert(named) }
                if isLoaded { store.save(known) }
                if !isDemo {
                    for i in history.indices where history[i].networkKey == address { history[i].networkKey = named }
                    if lastScan?.networkKey == address { lastScan?.networkKey = named }
                    saveHistory()
                }
            }
        }
        networks.ssids[address] = ssid
        saveNetworks()
        updateLabelNetwork()
    }

    private func saveNetworks() { if isLoaded { store.save(networks) } }

    func renameNetwork(_ name: String) {
        guard !isDemo, let link else { return }
        let key = Self.addressKey(link), records = networkKey(link), old = networks.names[key] ?? Self.unnamedNetwork
        let new = BonjourSighting.clean(name)
        networks.names[key] = new
        saveNetworks()
        // Scans saved under the earlier name take the new one.
        for i in history.indices where history[i].networkKey == records && history[i].networkName == old {
            history[i].networkName = new ?? Self.unnamedNetwork
        }
        if let id = lastScan?.id, let r = history.first(where: { $0.id == id }) { lastScan = r }
        saveHistory()
    }

    // MARK: Scan

    func startScan() {
        guard scan == nil, inspectingID == nil else { return }
        scanError = nil
        if isDemo { startDemoScan(); return }
        monitor.refresh()
        guard let link else {
            scanError = "This iPhone is not on Wi-Fi. Join a network, then scan again."
            return
        }
        let session = ScanSession(link: link, mode: mode, interface: monitor.interface)
        let id = UUID(), trusted = localNetworkAccess == .allowed, began = Date()
        session.onUpdate = { [weak self] p, found in
            guard let self, self.scan?.id == id else { return }
            self.progress = p
            self.devices = found
        }
        devices = []
        progress = ScanProgress(fraction: 0, stage: "Starting", found: 0)
        scan = (id, Task {
            await session.run(trusted: trusted)
            await loading?.value
            guard scan?.id == id else { return }
            finish(session, began: began)
        }, session)
    }

    /// Keeps what was found on screen, but saves nothing.
    func cancelScan() {
        scan?.task.cancel()
        scan?.session?.onUpdate = nil
        scan = nil
        progress = nil
    }

    private func finish(_ session: ScanSession, began: Date) {
        scan = nil
        progress = nil
        if session.heardAnything {
            localNetworkAccess = .allowed
        } else if session.isDenied || session.mode == .active {
            // Silence alone proves nothing: some networks stop devices from reaching each other.
            localNetworkAccess = session.isDenied ? .probablyDenied : .unknown
            devices = lastScan?.devices ?? []
            scanError = session.isDenied
                ? "iOS is blocking LankAlyzer from the local network. Turn it on in Settings > Privacy & Security > Local Network, then scan again."
                : session.link.subnet.scanTargets().isEmpty
                ? "This network gives your iPhone an address with no neighbours, so there is nothing to contact."
                : "Nothing answered, not even the router. This network may keep devices apart, as many public ones do. If it's your own, check that LankAlyzer is turned on in Settings > Privacy & Security > Local Network."
            return
        }
        if let ssid = readName ?? session.link.systemSSID { remember(ssid: ssid, for: session.link) }
        let key = networkKey(session.link), now = Date()
        let isNamed = (readName ?? session.link.systemSSID) != nil
        // A scan that heard nothing must not become the list later scans are compared with, and neither must another
        // place that happens to use the same addresses.
        let isComparable = session.heardAnything && (isNamed || !known.looksLikeAnotherPlace(session.devices, networkKey: key))
        isElsewhere = session.heardAnything && !isComparable
        updateLabelNetwork()
        var found = isComparable ? known.reconcile(session.devices, networkKey: key, at: now) : session.devices
        if isComparable, session.mode == .active, !networks.activelyScanned.contains(key) {
            // The first active scan also turns up devices that earlier passive scans could not have noticed.
            for i in found.indices where !found[i].sources.contains(.bonjour) { found[i].isNew = false }
            networks.activelyScanned.insert(key)
            saveNetworks()
        }
        if isComparable, labels.hasLabels(networkKey: key) {
            labels.learn(found, networkKey: key)
            saveLabels()
            for i in found.indices where found[i].isNew && labels.label(for: found[i], networkKey: key)?.isTrusted == true { found[i].isNew = false }
        }
        store.save(known)
        devices = found
        let record = ScanRecord(date: began, durationSeconds: now.timeIntervalSince(began), mode: session.mode, networkKey: key,
                                networkName: networkName, subnet: session.link.subnet.description, reading: currentReading, devices: found)
        lastScan = record
        add(record)
        if alertsEnabled { notifier.announce(found.filter(\.isNew).map { $0.labelled(label(for: $0)) }, on: networkName) }
    }

    /// Active: contacts one device again to check ports and latency.
    func inspect(_ device: NetDevice) async {
        guard scan == nil, inspectingID == nil, let ip = device.ip, let link, link.subnet.contains(ip),
              devices.contains(where: { $0.id == device.id }) else { return }
        inspectingID = device.id
        defer { inspectingID = nil }
        let started = epoch
        var ports: [Int] = [], best: Double?, name: String?, isAlive = false
        if isDemo {
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            let s = DemoHome.sightings(mode: .active).first { $0.ip == ip }
            ports = s?.ports ?? []
            best = s?.latencyMs.map { ($0 * Double.random(in: 0.8 ... 1.3) * 10).rounded() / 10 }
            name = s?.hostname
            isAlive = true
        } else {
            let prober = Prober(interface: monitor.interface)
            let work = Task { () -> (best: Double?, answers: [Int: Prober.PortState], name: String?) in
                async let checked = prober.tcpProbe(Prober.commonPorts.map { (ip: ip, port: $0) }, timeout: 0.8)
                async let looked = prober.reverseDNS(ip, timeout: 1.5)
                var fastest: Double?
                for _ in 0 ..< 4 where !Task.isCancelled {
                    if let ms = await prober.ping(ip, timeout: 0.6) { fastest = min(ms, fastest ?? ms) }
                }
                return (fastest, await checked[ip] ?? [:], await looked)
            }
            inspectWork = work
            let r = await work.value
            inspectWork = nil
            best = r.best
            name = r.name
            ports = r.answers.filter { $0.value == .open }.map(\.key)
            isAlive = best != nil || !r.answers.isEmpty
        }
        guard started == epoch, scan == nil, isAlive, let i = devices.firstIndex(where: { $0.id == device.id }) else { return }
        var d = devices[i]
        if best != nil { d.latencyMs = best; d.sources.insert(.ping) }
        if !ports.isEmpty { d.sources.insert(.tcp) }
        if d.hostname == nil, let name { d.hostname = name; d.sources.insert(.dns) }
        d.openPorts = ports.sorted()
        d.lastSeen = Date()
        let kind = Classifier.kind(name: d.name, hostname: d.hostname, model: d.model, vendor: d.vendor, services: d.services,
                                   ports: d.openPorts, isGateway: d.isGateway)
        if kind != .unknown { d.kind = kind }
        devices[i] = d
        learnLabel(of: d)
        guard var r = lastScan, let j = r.devices.firstIndex(where: { $0.id == d.id }) else { return }
        r.devices[j] = d
        lastScan = r
        if let h = history.firstIndex(where: { $0.id == r.id }) { history[h] = r; saveHistory() }
    }

    // MARK: Nearby networks

    func connectSensor() {
        if isDemo { setDemo(false) }
        let l = sensorLink ?? SensorLink()
        sensorLink = l
        l.onState = { [weak self] s in
            MainActor.assumeIsolated {
                guard let self, !self.isDemo, self.sensorLink != nil else { return }
                self.sensor = s
                if case .connected = s {} else { self.sensorBattery = nil }
            }
        }
        l.onMessage = { [weak self] data in MainActor.assumeIsolated { self?.receive(data, at: Date()) } }
        l.start()
        startAir()
    }

    func disconnectSensor() {
        guard !isDemo else { setDemo(false); return }
        sensorLink?.stop()
        sensor = .off
        clearAir()
        showAirImport()
    }

    /// Takes the text shared from the Wi-Fi scanner in Apple's AirPort Utility. Returns how many networks were read. 0 leaves everything as it was.
    @discardableResult
    func importAirScan(_ text: String) -> Int {
        let found = AirPortImport.parse(text)
        guard !found.isEmpty else { return 0 }
        // Live results would replace the import at once.
        if isDemo { setDemo(false) } else if sensor != .off { disconnectSensor() }
        let new = Store.AirImport(date: Date(), accessPoints: found)
        airImport = new
        store.save(new)
        showAirImport()
        return found.count
    }

    func clearImportedAirScan() {
        airImport = nil
        store.save(nil as Store.AirImport?)
        if case .imported = airSource {
            accessPoints = []
            airSource = .none
        }
    }

    private func showAirImport() {
        guard let i = airImport else { return }
        accessPoints = i.accessPoints
        airSource = .imported(i.date)
    }

    /// Listens to one network only, to collect its clients faster. nil returns to scanning everything.
    func focus(on ap: AccessPoint?) {
        guard airSource == .sensor || airSource == .demo, focusedBSSID != ap?.bssid else { return }
        focusedBSSID = ap?.bssid
        lastFocus = Date()
        guard !isDemo else { return }
        sensorLink?.send(ap.map { .focus(bssid: $0.bssid, channel: $0.channel, band: $0.band) } ?? .scanAll)
    }

    /// Stores accessPoints as a ScanRecord.
    func saveAirScan() {
        guard !accessPoints.isEmpty else { return }
        var end = Date()
        if case .imported = airSource { end = accessPoints.map(\.lastSeen).max() ?? end }
        let began = accessPoints.map(\.firstSeen).min() ?? end
        add(ScanRecord(durationSeconds: end.timeIntervalSince(began), mode: .passive, networkKey: "air", networkName: "Nearby networks",
                       accessPoints: accessPoints, isDemo: isDemo))
    }

    private func receive(_ data: Data, at date: Date) {
        guard let e = SensorProtocol.decode(data) else { return }
        air.apply(e, at: date)
        airChanged = true
    }

    /// The sensor may report hundreds of times a second, so the screens are updated four times a second instead.
    private func startAir() {
        guard airTask == nil else { return }
        airTask = Task {
            while !Task.isCancelled {
                if isDemo { demoAir.advance(by: 0.25, focus: focusedBSSID).forEach { receive(SensorProtocol.encode($0), at: Date()) } }
                publishAir()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func publishAir() {
        // While the sensor listens to one network the others only seem silent, and afterwards it needs time to hear them again.
        if focusedBSSID != nil { lastFocus = Date() }
        let cutoff = Date().addingTimeInterval(-300)
        if lastFocus.timeIntervalSinceNow < -60, air.accessPoints.values.contains(where: { $0.lastSeen < cutoff }) {
            air.prune(before: cutoff)
            airChanged = true
        }
        guard airChanged else { return }
        airChanged = false
        let source: AirSource = isDemo ? .demo : .sensor
        // An import stays until the sensor has a network to show.
        if airSource == source || !air.accessPoints.isEmpty {
            accessPoints = air.sorted
            if airSource != source { airSource = source }
        }
        if let s = air.status {
            if sensorBattery != s.battery { sensorBattery = s.battery }
            let firmware = BonjourSighting.clean(s.firmware)
            if sensorFirmware != firmware { sensorFirmware = firmware }
        }
    }

    private func clearAir() {
        airTask?.cancel()
        airTask = nil
        air = AirState()
        airChanged = false
        accessPoints = []
        airSource = .none
        focusedBSSID = nil
        lastFocus = .distantPast
        sensorBattery = nil
        sensorFirmware = nil
    }

    // MARK: Live

    func startLive() {
        guard liveTasks.isEmpty else { return }
        if isDemo {
            fillDemoGraphs()
        } else if let last = traffic.last, Date().timeIntervalSince(last.date) > 3 {
            traffic = []
            latency = []
        }
        meter = TrafficMeter()
        liveTasks = [
            Task {
                while !Task.isCancelled {
                    measureTraffic()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            },
            Task {
                while !Task.isCancelled {
                    let began = Date()
                    await measureLatency()
                    let left = 1 - Date().timeIntervalSince(began)
                    if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
                }
            },
        ]
    }

    func stopLive() {
        liveTasks.forEach { $0.cancel() }
        liveTasks = []
    }

    private func measureTraffic() {
        if isDemo {
            let t = demoSignals.traffic()
            append(TrafficSample(date: Date(), downMbps: t.down, upMbps: t.up))
            demoTicks += 1
            if demoTicks % 4 == 0 { readings = Array((readings + [demoSignals.reading(at: Date())]).suffix(600)) }
        } else if link != nil, let c = NetworkMonitor.byteCounters(monitor.interface),
                  let s = meter.sample(rx: c.rx, tx: c.tx, time: ProcessInfo.processInfo.systemUptime) {
            append(TrafficSample(date: Date(), downMbps: s.down, upMbps: s.up))
        }
    }

    private func measureLatency() async {
        guard latencyEnabled else { return }
        if isDemo { append(LatencySample(date: Date(), ms: demoSignals.latency())); return }
        guard let router = link?.gateway else { return }
        let started = epoch, date = Date()
        let ms = await Prober(interface: monitor.interface).ping(router, timeout: 0.9)
        guard started == epoch, latencyEnabled, !Task.isCancelled else { return }
        if ms != nil, localNetworkAccess != .allowed { localNetworkAccess = .allowed }
        append(LatencySample(date: date, ms: ms))
    }

    private func append(_ s: TrafficSample) { traffic = Array((traffic + [s]).suffix(120)) }
    private func append(_ s: LatencySample) { latency = Array((latency + [s]).suffix(120)) }

    // MARK: Readings

    func ingest(_ reading: WiFiReading) {
        guard !reading.isEmpty else { return }
        var r = reading
        if r.localIP == nil { r.localIP = Self.currentIP(monitor.interface) }
        // Without an address there is no telling which network it belongs to.
        guard r.localIP != nil else { return }
        if let last = allReadings.last, last.date >= r.date { allReadings.removeAll { $0.date == r.date } }
        allReadings = Array((allReadings + [r]).sorted { $0.date < $1.date }.suffix(600))
        if isLoaded { store.save(allReadings) }
        RoomModel.shared.received(r)
        if let l = realLink, let ssid = r.ssid, r.localIP == l.ip.description { remember(ssid: ssid, for: l) }
        if !isDemo { refreshReadings() }
    }

    func ingest(url: URL) {
        if let r = ReadingParser.parse(url: url, localIP: Self.currentIP(monitor.interface)) { ingest(r) }
    }

    /// For the Shortcuts action, which may have launched the app in the background and lets it be suspended right afterwards.
    /// Returns false when this phone is not on Wi-Fi.
    func record(_ reading: WiFiReading) async -> Bool {
        load()
        await loading?.value
        guard let ip = Self.currentIP(monitor.interface) else { return false }
        var r = reading
        r.localIP = ip
        ingest(r)
        await store.flush()
        return true
    }

    func runShortcut() {                                // opens shortcuts://run-shortcut?name=LankAlyzer
        if let url = URL(string: "shortcuts://run-shortcut?name=LankAlyzer") { UIApplication.shared.open(url) }
    }

    private static func currentIP(_ interface: String) -> String? { NetworkMonitor.addresses(interface)?.ip.description }

    /// Another network can hand out the same address, so readings that carry a different name than the latest are left out.
    private func refreshReadings() {
        let mine = realLink.map { l in allReadings.filter { $0.localIP == l.ip.description } } ?? []
        let ssid = realLink?.systemSSID ?? mine.last { $0.ssid != nil }?.ssid
        let joined = mine.filter { $0.ssid == nil || $0.ssid == ssid }
        if joined != readings { readings = joined }
        updateLabelNetwork()
    }

    // MARK: Device names

    /// What the person wrote about a device found on the joined network or heard by the sensor.
    func label(for d: NetDevice) -> DeviceLabel? {
        guard let key = labelKey(for: d) else { return nil }
        return isDemo ? demoLabels.label(for: d, networkKey: key) : labels.label(for: d, networkKey: key, byAddress: !isElsewhere)
    }

    /// The same for a device in a saved scan.
    func label(for d: NetDevice, in networkKey: String, isDemo: Bool) -> DeviceLabel? {
        isDemo ? demoLabels.label(for: d, networkKey: networkKey) : labels.label(for: d, networkKey: currentKey(networkKey))
    }

    /// Learning a network's name moves its labels, but an older scan or an open editor may still have the key from before.
    private func currentKey(_ key: String) -> String {
        networks.ssids[key].map { NetworkIdentity.key(ssid: $0, subnet: nil, gateway: nil) } ?? key
    }

    /// A saved scan with today's nicknames, for showing and exporting. Never store it.
    func labelled(_ record: ScanRecord) -> ScanRecord {
        record.labelled { label(for: $0, in: record.networkKey, isDemo: record.isDemo) }
    }

    /// False for this iPhone, and where nothing would find the device again.
    func canLabel(_ d: NetDevice) -> Bool {
        guard !d.isSelf, labelKey(for: d) != nil else { return false }
        return DeviceBook.hold(on: d) != .addressOnly || (d.ip != nil && !isElsewhere)
    }

    /// Where the label of a device is kept. An editor holds on to this, in case Wi-Fi drops before the person has finished.
    func labelKey(for d: NetDevice) -> String? {
        let joined = isDemo ? "demo" : labelNetwork
        if d.ip != nil { return joined }
        guard d.mac != nil else { return nil }
        // The sensor also hears devices of the joined network, which may have a name there.
        let book = isDemo ? demoLabels : labels
        if let joined, book.label(for: d, networkKey: DeviceBook.airKey) == nil, book.label(for: d, networkKey: joined) != nil { return joined }
        return DeviceBook.airKey
    }

    /// A blank label removes the old one. `key` is an earlier answer of `labelKey(for:)`.
    func setLabel(_ label: DeviceLabel, for d: NetDevice, key: String? = nil) {
        guard let key = key ?? labelKey(for: d) else { return }
        if isDemo { demoLabels.setLabel(label, for: d, networkKey: key); return }
        labels.setLabel(label, for: d, networkKey: currentKey(key), byAddress: !isElsewhere)
        saveLabels()
    }

    func removeLabel(for d: NetDevice, key: String? = nil) { setLabel(DeviceLabel(), for: d, key: key) }

    private func learnLabel(of d: NetDevice) {
        if isDemo {
            demoLabels.learn([d], networkKey: "demo")
        } else if !isElsewhere, let key = labelNetwork, labels.hasLabels(networkKey: key) {
            labels.learn([d], networkKey: key)
            saveLabels()
        }
    }

    private func updateLabelNetwork() {
        guard !isDemo else { return }
        let key = realLink.map { networkKey($0) }
        if key != labelNetwork { labelNetwork = key }
    }

    private func saveLabels() { if isLoaded { store.save(labels) } }

    // MARK: History

    private func add(_ record: ScanRecord) {
        history = Array(([record] + history).prefix(200))
        saveHistory()
    }

    private func saveHistory() { if !isDemo, isLoaded { store.save(history) } }

    func delete(_ record: ScanRecord) {
        history.removeAll { $0.id == record.id }
        saveHistory()
        if lastScan?.id == record.id { forgetLastScan() }
    }

    func deleteAllHistory() {
        history = []
        saveHistory()
        forgetLastScan()
    }

    private func forgetLastScan() {
        lastScan = nil
        if scan == nil { devices = [] }
    }

    /// Writes a temp file for the share sheet.
    func exportCSV(_ record: ScanRecord) -> URL? {
        write(Data(Exporter.csv(labelled(record)).utf8), name: Self.fileName(record), ext: "csv")
    }

    func exportJSON(_ records: [ScanRecord]) -> URL? {
        guard !records.isEmpty, let data = try? Exporter.json(records.map { labelled($0) }) else { return nil }
        return write(data, name: records.count == 1 ? Self.fileName(records[0]) : "LankAlyzer \(records.count) scans", ext: "json")
    }

    private static func fileName(_ r: ScanRecord) -> String {
        let safe = r.networkName.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : " " }
        let name = String(safe).split(separator: " ").joined(separator: " ").prefix(40)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return ["LankAlyzer", r.isDemo ? "demo" : "", String(name), f.string(from: r.date)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func write(_ data: Data, name: String, ext: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name).appendingPathExtension(ext)
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return url
    }

    func forgetKnownDevices() {
        guard !isDemo else { return }
        known.forgetAll()
        networks.activelyScanned = []
        saveNetworks()
        if isLoaded { store.save(known) }
    }

    // MARK: Demo

    /// While on, nothing is sent over the network and nothing real is changed or saved.
    func setDemo(_ on: Bool) {
        guard on != isDemo else { return }
        epoch += 1
        cancelScan()
        inspectWork?.cancel()
        clearAir()
        scanError = nil
        demoLabels = DeviceBook()
        if on {
            sensorLink?.stop()
            real = RealState(history: history, access: localNetworkAccess, mode: mode, latencyEnabled: latencyEnabled)
            sensor = .demo
            link = LinkInfo(ip: DemoHome.phone, prefix: DemoHome.prefix, gateway: DemoHome.gateway, ipv6: ["2001:db8:50::23", "fe80::23"],
                            systemSSID: nil, systemBSSID: nil)
            localNetworkAccess = .allowed
            latencyEnabled = true
            demoAir = DemoAir()
            demoSignals = DemoSignals()
            let now = Date()
            readings = (0 ..< 90).map { demoSignals.reading(at: now.addingTimeInterval(Double($0 - 90) * 4)) }
            for i in 1 ... 48 {
                let at = now.addingTimeInterval(Double(i - 48) / 4)
                demoAir.advance(by: 0.25).forEach { receive(SensorProtocol.encode($0), at: at) }
            }
            publishAir()
            fillDemoGraphs()
            makeDemoHistory(now)
            startAir()
        } else {
            sensor = .off
            if let r = real {
                history = r.history
                localNetworkAccess = r.access
                mode = r.mode
                latencyEnabled = r.latencyEnabled
            }
            real = nil
            traffic = []
            latency = []
            meter = TrafficMeter()
            link = realLink
            readings = []
            refreshReadings()
            showLastScan()
            showAirImport()
        }
    }

    private func fillDemoGraphs() {
        let now = Date()
        traffic = (0 ..< 119).map { i in
            let t = demoSignals.traffic()
            return TrafficSample(date: now.addingTimeInterval(Double(i - 119)), downMbps: t.down, upMbps: t.up)
        }
        latency = latencyEnabled ? (0 ..< 119).map { LatencySample(date: now.addingTimeInterval(Double($0 - 119)), ms: demoSignals.latency()) } : []
    }

    private func demoDevices(_ mode: ScanMode, count: Int = .max, finished: Bool, at date: Date) -> [NetDevice] {
        var m = DeviceMerger(gateway: DemoHome.gateway, selfIP: DemoHome.phone)
        DemoHome.sightings(mode: mode).prefix(count).forEach { $0.apply(to: &m, at: date) }
        return m.sorted.map { d in
            var d = d
            d.vendor = d.vendor ?? BonjourSighting.vendor(forModel: d.model)
            let isNew = d.ip.map { DemoHome.newDevices.contains($0) } ?? false
            d.isNew = finished && isNew
            if !isNew { d.firstSeen = date.addingTimeInterval(-9 * 86400) }
            return d
        }
    }

    private func demoRecord(_ mode: ScanMode, devices: [NetDevice], date: Date, seconds: Double) -> ScanRecord {
        ScanRecord(date: date, durationSeconds: seconds, mode: mode, networkKey: "demo", networkName: DemoHome.ssid,
                   subnet: Subnet(address: DemoHome.phone, prefix: DemoHome.prefix).description,
                   reading: readings.last.map { r in var r = r; r.date = date; return r }, devices: devices, isDemo: true)
    }

    private func makeDemoHistory(_ now: Date) {
        let recent = now.addingTimeInterval(-40)
        let record = demoRecord(.active, devices: demoDevices(.active, finished: true, at: recent), date: recent, seconds: 12.6)
        // Earlier scans, before the two new devices turned up.
        let past: [(hours: Double, mode: ScanMode)] = [(21, .passive), (46, .active), (75, .active)]
        let earlier = past.map { e -> ScanRecord in
            let date = now.addingTimeInterval(-e.hours * 3600)
            let old = demoDevices(e.mode, finished: true, at: date).filter { !$0.isNew }
            return demoRecord(e.mode, devices: old, date: date, seconds: e.mode == .active ? 12.9 : 12)
        }
        let air = ScanRecord(date: now.addingTimeInterval(-22 * 3600), durationSeconds: 95, mode: .passive, networkKey: "air",
                             networkName: "Nearby networks", accessPoints: accessPoints, isDemo: true)
        history = [record, earlier[0], air] + earlier.dropFirst()
        lastScan = record
        devices = record.devices
    }

    private func startDemoScan() {
        let id = UUID(), mode = mode, began = Date()
        let total = DemoHome.sightings(mode: mode).count, seconds = mode == .active ? 8.0 : 6.0
        devices = []
        progress = ScanProgress(fraction: 0, stage: "Starting", found: 0)
        scan = (id, Task {
            while true {
                let f = min(Date().timeIntervalSince(began) / seconds, 1)
                var stage = "Listening for announcements"
                if mode == .active {
                    stage = f < 0.6 ? "Contacting 253 addresses" : f < 0.9 ? "Checking ports on \(total - 1) devices" : "Looking up names"
                }
                let found = min(total, 2 + Int(f / 0.75 * Double(total - 2)))
                if devices.count != found { devices = demoDevices(mode, count: found, finished: false, at: began) }
                progress = ScanProgress(fraction: f, stage: stage, found: found)
                if f >= 1 { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard scan?.id == id else { return }
            }
            scan = nil
            progress = nil
            let now = Date()
            devices = demoDevices(mode, finished: true, at: now)
            demoLabels.learn(devices, networkKey: "demo")
            let record = demoRecord(mode, devices: devices, date: began, seconds: now.timeIntervalSince(began))
            lastScan = record
            add(record)
        }, nil)
    }
}
