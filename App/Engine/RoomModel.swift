import Foundation
import LankCore
import Observation
import UIKit

/// The rooms of each network and the measurement in progress. Screens show the joined network's map.
@MainActor @Observable
final class RoomModel {
    static let shared = RoomModel()
    static let pingCount = 20

    enum Ending: Equatable { case measured(readings: Int), tested, nothing(otherNetwork: String?), noSignal, noReply, interrupted }
    struct Outcome: Equatable { let id = UUID(), roomID: UUID, ending: Ending }
    struct ConnectionTest: Equatable { let roomID: UUID; var done = 0 }

    private(set) var isLoaded = false
    /// The room waiting for readings from Shortcuts.
    private(set) var pending: PendingRoom?
    /// True when nothing has arrived although it should have by now.
    private(set) var isOverdue = false
    private(set) var test: ConnectionTest?
    private(set) var outcome: Outcome?
    private var book = RoomBook()
    /// Invented rooms, shown while the demo is on and never saved.
    private var demoBook = RoomBook(maps: [RoomModel.demoMap()])

    private struct Saved: Codable, Sendable {
        var book: RoomBook, pending: PendingRoom?
        init(book: RoomBook, pending: PendingRoom?) { self.book = book; self.pending = pending }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            book = try c.decode(RoomBook.self, forKey: .book)
            pending = try? c.decode(PendingRoom.self, forKey: .pending)
        }
    }
    @ObservationIgnored private let files = JSONFileStore(directory: URL.applicationSupportDirectory.appendingPathComponent("LankAlyzer"))
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Readings that arrived before loading finished.
    @ObservationIgnored private var early: [WiFiReading] = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var pings: [Task<Double?, Never>] = []
    /// When the app last came back to the front.
    @ObservationIgnored private var returned: Date?
    @ObservationIgnored private var backgroundWork = 0
    @ObservationIgnored private var backgroundID = UIBackgroundTaskIdentifier.invalid

    private init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.returned = Date()
                self?.schedule()
            }
        }
        // iOS holds the app back in the background, which would look like lost pings.
        _ = center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopTest() }
        }
    }

    func load() {
        guard loading == nil else { return }
        loading = Task {
            let saved = await files.load(Saved.self, named: "rooms")
            book = saved?.book ?? RoomBook()
            pending = saved?.pending
            isLoaded = true
            recognise()
            for r in early { take(r) }
            early = []
            check()
        }
    }

    private func save() {
        if isLoaded { files.save(Saved(book: book, pending: pending), named: "rooms") }
    }

    // MARK: The map on screen

    private var isDemo: Bool { AppModel.shared.isDemo }

    /// nil when not on Wi-Fi, and while the demo is on.
    var hint: NetworkHint? {
        let app = AppModel.shared
        guard !app.isDemo, let l = app.link else { return nil }
        return Self.hint(l, ssid: app.readings.last { $0.ssid != nil }?.ssid ?? l.systemSSID)
    }

    private static func hint(_ l: LinkInfo, ssid: String?) -> NetworkHint {
        NetworkHint(ssid: ssid, address: NetworkAddress(subnet: l.subnet.description, gateway: l.gateway?.description))
    }

    /// The joined network's map. Away from Wi-Fi, the one used last.
    var map: RoomMap? {
        if isDemo { return demoBook.last }
        if let hint { return book.map(for: hint) }
        return book.last
    }
    var isAway: Bool { !isDemo && hint == nil }
    var networkName: String { isAway ? map?.name ?? AppModel.unnamedNetwork : AppModel.shared.networkName }

    func room(_ id: UUID) -> Room? { (isDemo ? demoBook : book).map(holding: id)?.room(id) }

    /// Links the joined network to its map once more is known about it.
    func recognise() {
        guard isLoaded, let hint else { return }
        var b = book
        if let id = b.claim(hint) { b.update(id) { if $0.ssid == nil { $0.name = AppModel.shared.networkName } } }
        if b != book { book = b; save() }
    }

    // MARK: Editing

    var canAddRoom: Bool { isDemo || hint != nil || map != nil }

    func addRoom(named name: String) {
        if isDemo {
            if let id = demoBook.last?.id { demoBook.update(id) { $0.addRoom(named: name) } }
        } else if isLoaded {
            guard let id = hint.flatMap({ book.claim($0, creatingWith: AppModel.shared.networkName) }) ?? map?.id else { return }
            book.update(id) { $0.addRoom(named: name) }
            save()
        }
    }

    func rename(_ id: UUID, to name: String) { edit(id) { $0.rename(id, to: name) } }
    func move(_ id: UUID, toCol col: Int, row: Int) { edit(id) { $0.move(id, toCol: col, row: row) } }
    func delete(measurement: UUID, from id: UUID) { edit(id) { $0.remove(measurement: measurement, from: id) } }
    func delete(_ id: UUID) {
        if pending?.roomID == id { cancelMeasuring() }
        if test?.roomID == id { cancelTest() }
        edit(id) { $0.remove(id) }
        if outcome?.roomID == id { outcome = nil }
    }

    private func edit(_ room: UUID, _ body: (inout RoomMap) -> Void) {
        if isDemo { demoBook.update(holding: room, body) } else { book.update(holding: room, body); save() }
    }

    // MARK: Signal, through Shortcuts

    /// Why the room cannot be measured right now, in words. nil when it can.
    func obstacle(for id: UUID, needsRouter: Bool = false) -> String? {
        if isDemo { return "The demo is on. Turn it off to measure your own rooms." }
        guard let home = book.map(holding: id) else { return "This room no longer exists." }
        let network = home.ssid ?? "this room's network"
        guard let hint else { return "This iPhone is not on Wi-Fi. Join \(network) first." }
        guard book.map(for: hint)?.id == home.id else { return "This room belongs to another network. Join \(network) first." }
        if needsRouter, hint.address.gateway == nil { return "No router address was found, so there is nothing to test." }
        return nil
    }

    func measure(_ id: UUID) {
        guard isLoaded, test == nil, obstacle(for: id) == nil else { return }
        if pending?.samples.isEmpty == false { settle() }
        outcome = nil
        isOverdue = false
        returned = nil
        pending = PendingRoom(roomID: id)
        save()
        schedule()
        // The app is about to leave the screen, so make sure this reaches the disk.
        keepAwake { await self.files.flush() }
        AppModel.shared.runShortcut()
    }

    func finishMeasuring() { settle() }

    func cancelMeasuring() {
        timer?.cancel()
        pending = nil
        isOverdue = false
        save()
    }

    /// Called for every real reading that arrives from Shortcuts. iOS may have started the app just for this,
    /// and can put it to sleep again right afterwards.
    func received(_ reading: WiFiReading) {
        guard isLoaded else {
            early.append(reading)
            load()
            keepAwake { await self.loading?.value; await self.files.flush() }
            return
        }
        guard pending != nil else { return }
        take(reading)
        keepAwake { await self.files.flush() }
    }

    private func take(_ r: WiFiReading) {
        guard let ends = pending?.ends else { return }
        if r.date > ends { settle(); return }
        guard var p = pending, p.accepts(r) else { return }
        // The reading may be the first to tell the name of the room's network.
        if let l = AppModel.shared.realLink, let ssid = r.ssid, r.localIP == l.ip.description { book.claim(Self.hint(l, ssid: ssid)) }
        if let ssid = r.ssid, let own = book.map(holding: p.roomID)?.ssid, own != ssid { p.otherNetwork = ssid } else { p.add(r) }
        pending = p
        isOverdue = false
        save()
        schedule()
    }

    /// Stops when readings have stopped arriving or time is up. In the background only the time limit counts,
    /// because iOS pauses the app between two readings of the same run.
    private func check() {
        guard let p = pending else { return }
        let now = Date()
        if now >= p.ends || (isActive && now >= p.finishes) { settle(); return }
        if p.samples.isEmpty, isActive, now >= overdueDate(p) { isOverdue = true }
        schedule()
    }

    private func schedule() {
        timer?.cancel()
        guard isLoaded, let p = pending else { return }
        var next = p.ends
        if isActive { next = p.samples.isEmpty && !isOverdue ? min(overdueDate(p), p.ends) : p.finishes }
        let wait = max(next.timeIntervalSinceNow, 0.05)
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            if !Task.isCancelled { self?.check() }
        }
    }

    private var isActive: Bool { UIApplication.shared.applicationState == .active }
    private func overdueDate(_ p: PendingRoom) -> Date { max(p.began.addingTimeInterval(12), (returned ?? p.began).addingTimeInterval(6)) }

    private func settle() {
        timer?.cancel()
        guard let p = pending else { return }
        pending = nil
        isOverdue = false
        if let m = RoomMeasurement(averaging: p.samples) {
            book.update(holding: p.roomID) { $0.add(m, to: p.roomID) }
            end(p.roomID, .measured(readings: m.samples))
        } else {
            end(p.roomID, p.samples.isEmpty ? .nothing(otherNetwork: p.otherNetwork) : .noSignal)
        }
        save()
    }

    // MARK: Connection, by pinging the router

    func testConnection(_ id: UUID) {
        guard isLoaded, test == nil, pending == nil, obstacle(for: id, needsRouter: true) == nil,
              let router = AppModel.shared.realLink?.gateway else { return }
        outcome = nil
        test = ConnectionTest(roomID: id)
        let prober = Prober(interface: AppModel.shared.monitor.interface)
        let sent = (0 ..< Self.pingCount).map { i in
            Task { () -> Double? in
                try? await Task.sleep(nanoseconds: UInt64(i) * 250_000_000)
                return Task.isCancelled ? nil : await prober.ping(router, timeout: 1)
            }
        }
        pings = sent
        Task {
            var replies: [Double?] = []
            for ping in sent {
                replies.append(await ping.value)
                if ping.isCancelled { return }
                test?.done += 1
            }
            guard test?.roomID == id else { return }
            // Results from another network must not end up in this room.
            guard AppModel.shared.realLink?.gateway == router, obstacle(for: id, needsRouter: true) == nil else { stopTest(); return }
            pings = []
            test = nil
            if let m = RoomMeasurement(pings: replies) {
                book.update(holding: id) { $0.add(m, to: id) }
                save()
                end(id, .tested)
            } else {
                end(id, .noReply)
            }
        }
    }

    func cancelTest() {
        pings.forEach { $0.cancel() }
        pings = []
        test = nil
    }

    private func stopTest() {
        guard let t = test else { return }
        cancelTest()
        end(t.roomID, .interrupted)
    }

    // MARK: Results

    private func end(_ id: UUID, _ ending: Ending) {
        let o = Outcome(roomID: id, ending: ending)
        outcome = o
        UIAccessibility.post(notification: .announcement, argument: o.title)
    }

    func dismissOutcome() { outcome = nil }

    // MARK: Background time

    private func keepAwake(_ work: @escaping @MainActor () async -> Void) {
        backgroundWork += 1
        if backgroundID == .invalid {
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Room measurement") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTime() }
            }
        }
        Task {
            await work()
            backgroundWork -= 1
            if backgroundWork == 0 { endBackgroundTime() }
        }
    }

    private func endBackgroundTime() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    // MARK: Demo

    private static func demoMap() -> RoomMap {
        let now = Date()
        func signal(_ rssi: Int, _ band: Band, _ channel: Int, _ minutesAgo: Double) -> RoomMeasurement {
            RoomMeasurement(date: now.addingTimeInterval(-minutesAgo * 60), samples: 12, rssi: rssi, noise: -94, channel: channel, band: band)
        }
        let test = RoomMeasurement(date: now.addingTimeInterval(-2400), samples: 20, delayMs: 14.2, jitterMs: 6.1, lossPercent: 10)
        return RoomMap(name: DemoHome.ssid, ssid: DemoHome.ssid, rooms: [
            Room(name: "Living room", col: 0, row: 0, measurements: [signal(-47, .ghz5, 44, 60)]),
            Room(name: "Kitchen", col: 1, row: 0, measurements: [signal(-61, .ghz5, 44, 55)]),
            Room(name: "Office", col: 0, row: 1, measurements: [signal(-70, .ghz5, 44, 50)]),
            Room(name: "Hallway", col: 1, row: 1),
            Room(name: "Bedroom", col: 2, row: 1, measurements: [signal(-76, .ghz24, 6, 1500), signal(-79, .ghz24, 6, 45), test]),
        ])
    }
}

extension RoomModel.Outcome {
    var isSuccess: Bool {
        switch ending {
        case .measured, .tested: return true
        default: return false
        }
    }
    /// Whether the shortcut needs a look.
    var isAboutShortcut: Bool {
        switch ending {
        case .nothing(otherNetwork: nil), .noSignal: return true
        default: return false
        }
    }
    var title: String {
        switch ending {
        case .measured(let n): return n == 1 ? "Signal saved, from 1 reading" : "Signal saved, the average of \(n) readings"
        case .tested: return "Connection test saved"
        case .nothing(otherNetwork: nil): return "No reading arrived"
        case .nothing: return "The reading came from another network"
        case .noSignal: return "The signal strength was missing"
        case .noReply: return "The router didn't reply"
        case .interrupted: return "The test was interrupted"
        }
    }
    var message: String? {
        switch ending {
        case .measured, .tested: return nil
        case .nothing(let other?): return "Shortcuts reported \(other), which is not this room's network, so nothing was saved."
        case .nothing: return "Shortcuts sent nothing to LankAlyzer within two minutes. Check that you have a shortcut named exactly LankAlyzer, and that it ends with Log Wi-Fi Reading."
        case .noSignal: return "A reading arrived without the signal. Add RSSI to your shortcut and pass it to Log Wi-Fi Reading."
        case .noReply: return "None of the pings were answered, so nothing was saved. Some routers ignore pings. Also check that LankAlyzer is turned on in Settings > Privacy & Security > Local Network."
        case .interrupted: return "Nothing was saved. Keep LankAlyzer open and stay on the same network until the test is done."
        }
    }
}
