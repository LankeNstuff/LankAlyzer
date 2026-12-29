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

/// Lists Bluetooth devices nearby by listening to what they broadcast. Never connects to any of them, and stores nothing.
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

    private static let limit = 500
    private static let forgetAfter: TimeInterval = 60

    @ObservationIgnored private var ear: BluetoothEar?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var sceneActive = false
    @ObservationIgnored private var viewers: Set<String> = []
    @ObservationIgnored private var heard: [UUID: BluetoothDevice] = [:]
    @ObservationIgnored private var followedID: UUID?
    @ObservationIgnored private var ticker: Task<Void, Never>?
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
        followedID = nil
        followed = nil
        follower = nil
    }

    // MARK: Listening

    private func refresh() {
        let next = currentState
        if state != next { state = next }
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
private final class BluetoothEar: NSObject, CBCentralManagerDelegate {
    struct Sighting {
        let id: UUID
        let knownName: String?
        let advert: BluetoothAdvert
        let rssi: Int
    }

    var onState: (() -> Void)?
    var onHeard: ((Sighting) -> Void)?
    private var central: CBCentralManager?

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
