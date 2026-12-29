import CoreBluetooth
import Foundation
import Observation
import LankCore

/// One device heard nearby. `id` is made up by iOS, which never reveals the real address.
struct BluetoothDevice: Identifiable, Hashable {
    let id: UUID
    var advert: BluetoothAdvert
    /// A name iOS already knew, used when the device doesn't broadcast one.
    var knownName: String?
    /// Smoothed signal in dBm.
    var level: Double
    let firstSeen: Date
    var lastSeen: Date

    var name: String? { advert.name ?? knownName }
    var displayName: String { name ?? "Unnamed device" }
    var rssi: Int { Int(level.rounded()) }
}

enum BluetoothState: Equatable {
    case off, starting, unauthorised, poweredOff, unsupported, scanning
}

/// A connection the person asked for, and what the device answered.
struct BluetoothVisit: Equatable {
    enum Stage: Equatable {
        case connecting, reading, open
        /// Over, with the reason in words.
        case ended(String)
    }
    let id: UUID
    var stage = Stage.connecting
    var details: [BluetoothService.Line] = []
    var offers: [String] = []
    var otherOffers = 0
    var canRing = false
    var isRinging = false

    var isLive: Bool { if case .ended = stage { return false } else { return true } }
}

/// Lists Bluetooth devices nearby by listening to what they broadcast. Connects only to a device the person picks
/// and confirms, one at a time, and stores nothing.
@MainActor @Observable
final class BluetoothModel {
    static let shared = BluetoothModel()

    private(set) var state = BluetoothState.off
    /// While paused the list stands still: nothing is added, updated or dropped. The finder still follows its one device.
    private(set) var isPaused = false
    /// In the order they were first heard.
    private(set) var devices: [BluetoothDevice] = []
    /// The device open in the finder. Kept on its last known data when it goes quiet.
    private(set) var followed: BluetoothDevice?
    private(set) var follower: SignalFollower?
    private(set) var visit: BluetoothVisit?

    private static let limit = 500
    private static let forgetAfter: TimeInterval = 60

    @ObservationIgnored private var ear: BluetoothEar?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var sceneActive = false
    @ObservationIgnored private var viewers: Set<String> = []
    @ObservationIgnored private var heard: [UUID: BluetoothDevice] = [:]
    @ObservationIgnored private var followedID: UUID?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var visitTimer: Task<Void, Never>?
    @ObservationIgnored private var ringTimer: Task<Void, Never>?
    @ObservationIgnored private var listeningSince = Date.distantPast

    /// The first call makes iOS ask for Bluetooth access.
    func start() {
        guard !wanted else { return }
        wanted = true
        if ear == nil {
            let e = BluetoothEar()
            e.onState = { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
            e.onHeard = { [weak self] sighting in
                MainActor.assumeIsolated { self?.take(sighting) }
            }
            e.onLink = { [weak self] id, event in
                MainActor.assumeIsolated { self?.handle(event, from: id) }
            }
            ear = e
            e.open()
        }
        refresh()
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        refresh()
    }

    func stop() {
        wanted = false
        isPaused = false
        refresh()
        heard = [:]
        devices = []
    }

    /// Listening only runs while one of these views is on screen and the app is in front.
    func show(_ viewer: String, sceneActive active: Bool) {
        viewers.insert(viewer)
        sceneActive = active
        refresh()
    }

    func hide(_ viewer: String) {
        viewers.remove(viewer)
        refresh()
    }

    func setSceneActive(_ active: Bool) {
        sceneActive = active
        refresh()
    }

    func follow(_ device: BluetoothDevice) {
        followedID = device.id
        followed = heard[device.id] ?? device
        follower = SignalFollower(now: Date())
    }

    func unfollow(_ id: UUID) {
        guard followedID == id else { return }
        disconnect("")
        visit = nil
        followedID = nil
        followed = nil
        follower = nil
    }

    // MARK: Connecting

    /// Only after the person has confirmed it. Reads a few public details, then stays connected until they leave.
    func connect(_ id: UUID) {
        guard state == .scanning, followedID == id, visit?.isLive != true else { return }
        guard let ear, ear.connect(id) else {
            visit = BluetoothVisit(id: id, stage: .ended("iOS no longer knows this device. Go back and wait for it to appear again."))
            return
        }
        visit = BluetoothVisit(id: id)
        visitTimer?.cancel()
        visitTimer = Task { [weak self] in
            var seconds = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let stage = self.visit?.stage else { return }
                seconds += 1
                switch stage {
                case .connecting:
                    if seconds >= 12 { self.disconnect("It didn't answer. It may be busy, out of range or only talk to devices it knows.") }
                case .reading, .open:
                    // Some devices stop broadcasting while connected, so the finder asks for the signal instead.
                    self.ear?.askSignal()
                    if stage == .reading, seconds >= 25 { self.visit?.stage = .open }
                case .ended: return
                }
            }
        }
    }

    /// Ends the connection, if there is one, and says why.
    func disconnect(_ reason: String) {
        guard visit?.isLive == true else { return }
        ringTimer?.cancel()
        ear?.disconnect(quietFirst: visit?.isRinging == true)
        end(reason)
    }

    private func end(_ reason: String) {
        visitTimer?.cancel()
        ringTimer?.cancel()
        visit?.isRinging = false
        visit?.stage = .ended(reason)
    }

    /// Asks the device to beep or flash. Stops by itself after 15 seconds.
    func ring(_ on: Bool) {
        guard visit?.isLive == true, visit?.canRing == true else { return }
        ringTimer?.cancel()
        ear?.ring(on)
        visit?.isRinging = on
        guard on else { return }
        ringTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.ring(false) }
        }
    }

    private func handle(_ event: BluetoothEar.LinkEvent, from id: UUID) {
        guard visit?.id == id, visit?.isLive == true else { return }
        switch event {
        case .connected: visit?.stage = .reading
        case .failed: end("The device refused the connection.")
        case .dropped: end("The device ended the connection.")
        case .offers(let uuids):
            let all = BluetoothService.describe(uuids)
            visit?.offers = all.names
            visit?.otherOffers = all.other
        case .canRing: visit?.canRing = true
        case .line(let line):
            if let i = visit?.details.firstIndex(where: { $0.label == line.label }) {
                // Earbuds report one battery each.
                if let old = visit?.details[i].value, old != line.value, old.count < 40 { visit?.details[i].value = old + ", " + line.value }
            } else {
                visit?.details.append(line)
            }
        case .done: if visit?.stage == .reading { visit?.stage = .open }
        case .name(let name):
            guard let name = BluetoothAdvert.cleanName(name) else { return }
            heard[id]?.knownName = name
            if followed?.id == id { followed?.knownName = name }
        case .signal(let rssi):
            if heard[id] == nil, let f = followed, f.id == id { heard[id] = f }
            take(.init(id: id, knownName: nil, advert: BluetoothAdvert(), rssi: rssi))
        }
    }

    // MARK: Listening

    private func refresh() {
        let next = currentState
        if state != next { state = next }
        if next != .scanning { disconnect("Bluetooth stopped.") }
        let listen = next == .scanning && sceneActive && (isPaused ? viewers.contains("finder") : !viewers.isEmpty)
        if listen, ticker == nil {
            ear?.listen()
            listeningSince = Date()
            // Coming back after a pause is not the same as losing the device.
            if follower != nil { follower = SignalFollower(now: Date()) }
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(330))
                    if Task.isCancelled { return }
                    self?.tick()
                }
            }
        } else if !listen, let t = ticker {
            t.cancel()
            ticker = nil
            ear?.rest()
        }
    }

    private var currentState: BluetoothState {
        guard wanted, let ear else { return .off }
        switch ear.power {
        case .poweredOn: return .scanning
        case .poweredOff: return .poweredOff
        case .unauthorized: return .unauthorised
        case .unsupported: return .unsupported
        default: return .starting
        }
    }

    private func take(_ s: BluetoothEar.Sighting) {
        // 127 means the phone couldn't measure it.
        guard ticker != nil, (-126...20).contains(s.rssi) else { return }
        let now = Date(), level = Double(s.rssi)
        if var d = heard[s.id] {
            d.advert.merge(s.advert)
            if d.advert.name == nil, let n = s.knownName { d.knownName = BluetoothAdvert.cleanName(n) }
            // Smoothed over about a second and a half, however often the device speaks.
            let gap = max(0, now.timeIntervalSince(d.lastSeen))
            d.level += (level - d.level) * (1 - exp(-gap / 1.5))
            d.lastSeen = now
            heard[s.id] = d
        } else {
            guard heard.count < Self.limit || makeRoom(now) else { return }
            heard[s.id] = BluetoothDevice(id: s.id, advert: s.advert, knownName: s.knownName.flatMap(BluetoothAdvert.cleanName),
                                          level: level, firstSeen: now, lastSeen: now)
        }
    }

    /// When full, a newcomer only replaces a device that has gone quiet, so a flood of made-up devices can't push out real ones.
    private func makeRoom(_ now: Date) -> Bool {
        guard let quiet = heard.values.filter({ $0.id != followedID }).min(by: { $0.lastSeen < $1.lastSeen }),
              now.timeIntervalSince(quiet.lastSeen) > 10 else { return false }
        heard[quiet.id] = nil
        return true
    }

    /// Everything on screen changes here, about three times a second, however busy the air is.
    private func tick() {
        let now = Date()
        if !isPaused {
            // Time spent not listening doesn't count as silence.
            heard = heard.filter { now.timeIntervalSince(max($0.value.lastSeen, listeningSince)) <= Self.forgetAfter }
            let next = heard.values.sorted { a, b in
                a.firstSeen != b.firstSeen ? a.firstSeen < b.firstSeen : a.id.uuidString < b.id.uuidString
            }
            if next != devices { devices = next }
        }

        guard let id = followedID, var f = follower else { return }
        let current = heard[id]
        let isNew = current.map { $0.lastSeen != followed?.lastSeen } ?? false
        f.update(level: isNew ? current?.level : nil, now: now)
        follower = f
        if isNew { followed = current }
    }
}

/// Talks to CoreBluetooth for `BluetoothModel`. Creating the manager is what makes iOS ask for access. Main thread only.
private final class BluetoothEar: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum LinkEvent {
        case connected, failed, dropped, offers([String]), canRing, line(BluetoothService.Line), done, name(String), signal(Int)
    }
    struct Sighting {
        let id: UUID
        let knownName: String?
        let advert: BluetoothAdvert
        let rssi: Int
    }

    var onState: (() -> Void)?
    var onHeard: ((Sighting) -> Void)?
    var onLink: ((UUID, LinkEvent) -> Void)?
    private var central: CBCentralManager?
    /// The one device connected to, or being connected to.
    private var peer: CBPeripheral?
    private var bell: CBCharacteristic?
    private var unanswered = 0
    private var readsLeft = 0

    var power: CBManagerState { central?.state ?? .unknown }

    func open() {
        guard central == nil else { return }
        // The screen says it when Bluetooth is off, so the system alert isn't needed.
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func listen() {
        guard let c = central, c.state == .poweredOn else { return }
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func rest() {
        guard let c = central, c.state == .poweredOn else { return }
        c.stopScan()
    }

    // MARK: One connection

    func connect(_ id: UUID) -> Bool {
        guard let c = central, c.state == .poweredOn, let p = c.retrievePeripherals(withIdentifiers: [id]).first else { return false }
        if let old = peer, old !== p { c.cancelPeripheralConnection(old) }
        peer = p
        bell = nil
        unanswered = 0
        readsLeft = 24
        p.delegate = self
        c.connect(p, options: nil)
        return true
    }

    func disconnect(quietFirst: Bool) {
        guard let p = peer else { return }
        if quietFirst { ring(false) }
        peer = nil
        bell = nil
        guard let c = central, c.state == .poweredOn else { return }
        guard quietFirst else { c.cancelPeripheralConnection(p); return }
        // Give the last message a moment to get there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if self?.peer !== p, c.state == .poweredOn { c.cancelPeripheralConnection(p) }
        }
    }

    func askSignal() {
        if let p = peer, p.state == .connected { p.readRSSI() }
    }

    func ring(_ on: Bool) {
        guard let p = peer, let bell, p.state == .connected else { return }
        p.writeValue(Data([on ? 2 : 0]), for: bell, type: bell.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse)
    }

    private func tell(_ p: CBPeripheral, _ event: LinkEvent) {
        if p === peer { onLink?(p.identifier, event) }
    }

    private func answered(_ p: CBPeripheral) {
        guard p === peer else { return }
        unanswered -= 1
        if unanswered == 0 { tell(p, .done) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === peer else { return }
        tell(p, .connected)
        if let name = p.name { tell(p, .name(name)) }
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        tell(p, .failed)
        if p === peer { peer = nil }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        tell(p, .dropped)
        if p === peer { peer = nil; bell = nil }
    }

    func peripheralDidUpdateName(_ p: CBPeripheral) {
        if let name = p.name { tell(p, .name(name)) }
    }

    func peripheral(_ p: CBPeripheral, didReadRSSI rssi: NSNumber, error: Error?) {
        if error == nil { tell(p, .signal(rssi.intValue)) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peer else { return }
        let services = Array((p.services ?? []).prefix(64))
        tell(p, .offers(services.map(\.uuid.uuidString)))
        var asks: [(CBService, [CBUUID])] = []
        for s in services {
            guard let id = BluetoothService.shortID(s.uuid.uuidString) else { continue }
            let wanted = id == BluetoothService.alert ? [BluetoothService.alertLevel] : BluetoothService.reads[id] ?? []
            if !wanted.isEmpty { asks.append((s, wanted.map { CBUUID(string: String(format: "%04X", Int($0))) })) }
        }
        guard !asks.isEmpty else { tell(p, .done); return }
        unanswered = asks.count
        for (service, wanted) in asks { p.discoverCharacteristics(wanted, for: service) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === peer else { return }
        for ch in service.characteristics ?? [] {
            let id = BluetoothService.shortID(ch.uuid.uuidString)
            if id == BluetoothService.alertLevel, BluetoothService.shortID(service.uuid.uuidString) == BluetoothService.alert {
                if bell == nil, ch.properties.contains(.writeWithoutResponse) || ch.properties.contains(.write) {
                    bell = ch
                    tell(p, .canRing)
                }
            } else if ch.properties.contains(.read), readsLeft > 0 {
                readsLeft -= 1
                unanswered += 1
                p.readValue(for: ch)
            }
        }
        answered(p)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard p === peer else { return }
        if error == nil, let data = ch.value, let id = BluetoothService.shortID(ch.uuid.uuidString), let line = BluetoothService.line(id, data) {
            tell(p, .line(line))
        }
        answered(p)
    }

    // MARK: Listening

    func centralManagerDidUpdateState(_ c: CBCentralManager) { onState?() }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let serviceData = ad[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]
        let advert = BluetoothAdvert(
            localName: ad[CBAdvertisementDataLocalNameKey] as? String,
            manufacturerData: ad[CBAdvertisementDataManufacturerDataKey] as? Data,
            serviceUUIDs: (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString),
            serviceData: Dictionary(serviceData.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { a, _ in a }),
            isConnectable: (ad[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue,
            txPower: (ad[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue)
        onHeard?(Sighting(id: p.identifier, knownName: p.name, advert: advert, rssi: rssi.intValue))
    }
}
