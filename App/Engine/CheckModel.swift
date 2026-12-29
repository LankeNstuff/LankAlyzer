import Foundation
import LankCore
import Network
import UIKit

/// "Is it my Wi-Fi or my provider?" Times the router and the internet, then measures speed. Runs only when asked to.
@MainActor @Observable
final class CheckModel {
    static let shared = CheckModel()

    enum Step: Int, CaseIterable { case router, internet, download, upload }

    /// What is known so far while a check runs.
    struct Live {
        var step = Step.router
        /// Of the current step.
        var fraction = 0.0
        var router: DelayResult?
        var internet: DelayResult?
        var download: SpeedResult?
        var upload: SpeedResult?
        /// Speed right now, and the line so far, during a speed step.
        var points: [SpeedPoint] = []
        var trouble: SpeedTrouble?

        var overall: Double {
            let shares = [0.15, 0.15, 0.35, 0.35]
            return min(shares.prefix(step.rawValue).reduce(0, +) + shares[step.rawValue] * min(max(fraction, 0), 1), 1)
        }
    }

    private(set) var live: Live?                        // nil when idle
    var isRunning: Bool { live != nil }
    /// The result of the last check since the app opened.
    private(set) var latest: CheckResult?
    /// Why the last check ended without a result.
    private(set) var stopNote: String?
    private(set) var history: [CheckResult] = []        // newest first, capped at 30, persisted
    private(set) var vpn = false
    /// iOS marks Wi-Fi shared from a phone or another mobile connection.
    private(set) var usesMobileData = false

    /// Why a check can't start now, or nil when it can.
    var obstacle: String? {
        let app = AppModel.shared
        if app.isDemo { return "The demo is on, and it never uses the network. Turn it off to run a real check." }
        if app.link == nil { return "This iPhone is not on Wi-Fi. Join a network, then come back." }
        if app.isScanning { return "A device scan is running. Wait for it to finish, or it would distort the result." }
        return nil
    }

    @ObservationIgnored private let files = JSONFileStore(directory: URL.applicationSupportDirectory.appendingPathComponent("LankAlyzer"))
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var path: NWPathMonitor?

    private static let fileName = "checks", kept = 30
    private static let pings = 20, cloudflare = IPv4(value: 0x0101_0101), seconds = 8.0
    /// Together with what the connections themselves add, this stays below the 400 MB the screen promises.
    private static let downLimit = 250_000_000, upLimit = 125_000_000

    private init() {
        Task {
            let saved = await files.load([CheckResult].self, named: Self.fileName) ?? []
            let arrived = !history.isEmpty
            history = Array((history + saved).prefix(Self.kept))
            isLoaded = true
            if arrived { save() }
        }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop("The check stopped because LankAlyzer was closed or left.") }
        }
    }

    /// Called when the screen appears. Only asks iOS what kind of connection this is, and sends nothing.
    func prepare() {
        guard path == nil else { return }
        let p = NWPathMonitor()
        p.pathUpdateHandler = { [weak self] now in
            let vpn = now.availableInterfaces.contains { $0.type == .other }
            let mobile = now.usesInterfaceType(.wifi) && now.isExpensive
            MainActor.assumeIsolated {
                self?.vpn = vpn
                self?.usesMobileData = mobile
            }
        }
        p.start(queue: .main)
        path = p
    }

    func start() {
        guard live == nil else { return }
        stopNote = nil
        AppModel.shared.monitor.refresh()
        guard obstacle == nil, let link = AppModel.shared.realLink else { return }
        prepare()
        latest = nil
        live = Live()
        // The phone would otherwise lock itself halfway through.
        UIApplication.shared.isIdleTimerDisabled = true
        work = Task { await run(link) }
        watch = Task {
            while !Task.isCancelled {
                if let why = interruption(link) { stop(why); return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    func cancel() { stop(nil) }

    func clearHistory() {
        history = []
        latest = nil
        save()
    }

    // MARK: Running

    private func interruption(_ link: LinkInfo) -> String? {
        let app = AppModel.shared
        if app.isDemo { return "The check stopped because the demo was turned on." }
        guard let now = app.realLink else { return "The check stopped because Wi-Fi disconnected." }
        if now.ip != link.ip || (link.gateway != nil && now.gateway != link.gateway) { return "The check stopped because this iPhone changed networks." }
        if app.isScanning { return "The check stopped because a device scan started." }
        return nil
    }

    private func stop(_ why: String?) {
        guard live != nil else { return }
        work?.cancel()
        end()
        stopNote = why
    }

    private func end() {
        watch?.cancel()
        watch = nil
        work = nil
        live = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func save() { if isLoaded { files.save(history, named: Self.fileName) } }

    /// Stopping cancels this task on the main thread, so after every wait the check must see whether it still counts.
    private func run(_ link: LinkInfo) async {
        let prober = Prober(interface: AppModel.shared.monitor.interface)
        var result = CheckResult(networkName: AppModel.shared.networkName)

        if let gateway = link.gateway { result.router = await routerDelay(gateway, prober) }
        guard !Task.isCancelled else { return }
        live?.router = result.router

        enter(.internet)
        result.internet = await internetDelay(prober)
        guard !Task.isCancelled else { return }
        live?.internet = result.internet

        if let net = result.internet, net.received > 0 {
            enter(.download)
            let down = await download(link.gateway, prober)
            guard !Task.isCancelled else { return }
            result.download = down.speed.result
            result.routerBusy = down.router
            result.trouble = down.speed.trouble
            result.bytesUsed = down.speed.bytes
            live?.download = result.download
            live?.trouble = result.trouble

            // Someone who was just told to slow down should not ask again right away.
            if result.trouble != .busy {
                enter(.upload)
                let up = await transfer(.up, limit: Self.upLimit)
                guard !Task.isCancelled else { return }
                result.upload = up.result
                if up.trouble != nil { result.trouble = up.trouble }
                result.bytesUsed += up.bytes
            }
        } else {
            result.trouble = .noAnswer
        }

        result.vpn = vpn
        result.date = Date()
        end()
        latest = result
        history = Array(([result] + history).prefix(Self.kept))
        save()
    }

    private func enter(_ step: Step) {
        live?.step = step
        live?.fraction = 0
        live?.points = []
    }

    // MARK: Delay

    private func routerDelay(_ gateway: IPv4, _ prober: Prober) async -> DelayResult {
        // The first ping wakes the radio, and may bring up iOS's Local Network question. Time spent on that question is free.
        var spent = 0.0, tries: [Double?] = []
        while spent < 3 {
            let began = Self.now
            if await prober.ping(gateway, timeout: 0.5) != nil {
                return DelayResult(replies: await series(gateway, prober) { [weak self] in self?.live?.fraction = $0 })
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { break }
            if UIApplication.shared.applicationState == .active {
                spent += Self.now - began
                tries.append(nil)
            }
        }
        return DelayResult(replies: tries)
    }

    private func internetDelay(_ prober: Prober) async -> DelayResult {
        _ = await prober.ping(Self.cloudflare, timeout: 0.8)
        guard !Task.isCancelled else { return DelayResult(replies: []) }
        let pinged = DelayResult(replies: await series(Self.cloudflare, prober) { [weak self] in self?.live?.fraction = $0 })
        if pinged.received > 0 || Task.isCancelled { return pinged }
        let web = await webDelay()
        return web.received > 0 ? web : pinged
    }

    /// Gives up early on an address that never answers.
    private func series(_ ip: IPv4, _ prober: Prober, progress: (Double) -> Void) async -> [Double?] {
        var out: [Double?] = []
        for i in 1 ... Self.pings {
            let ms = await prober.ping(ip, timeout: 0.8)
            guard !Task.isCancelled else { break }
            out.append(ms)
            progress(Double(i) / Double(Self.pings))
            if i >= 5, out.allSatisfy({ $0 == nil }) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return out
    }

    /// Times empty downloads, for networks that drop pings.
    private func webDelay() async -> DelayResult {
        let session = URLSession(configuration: SpeedTransfer.configuration(timeout: 3))
        defer { session.invalidateAndCancel() }
        var out: [Double?] = []
        // The first one also has to set up the connection, so it isn't counted.
        for i in 0 ... 10 {
            let began = Self.now
            let answer = try? await session.data(for: SpeedTransfer.downloadRequest(bytes: 0))
            let ms = (Self.now - began) * 1000
            guard !Task.isCancelled else { break }
            if i > 0 { out.append(answer == nil ? nil : ms) }
            if i >= 2, out.allSatisfy({ $0 == nil }) { break }
            // Any answer shows how long the way takes, but a refusal means it should stop asking.
            if let status = (answer?.1 as? HTTPURLResponse)?.statusCode, status != 200 {
                if out.isEmpty { out.append(ms) }
                break
            }
            live?.fraction = Double(i) / 10
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return DelayResult(replies: out, method: .web)
    }

    // MARK: Speed

    private typealias Outcome = (result: SpeedResult?, trouble: SpeedTrouble?, bytes: Int)

    /// Pings the router all through the download. If its answers get much slower, data is queueing on the Wi-Fi side.
    private func download(_ gateway: IPv4?, _ prober: Prober) async -> (speed: Outcome, router: DelayResult?) {
        let pinging = Task { () -> [Double?] in
            var out: [Double?] = []
            guard let gateway else { return out }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            while !Task.isCancelled {
                let ms = await prober.ping(gateway, timeout: 0.8)
                guard !Task.isCancelled else { break }
                out.append(ms)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            return out
        }
        let speed = await transfer(.down, limit: Self.downLimit)
        pinging.cancel()
        let replies = await pinging.value
        return (speed, replies.isEmpty ? nil : DelayResult(replies: replies))
    }

    private func transfer(_ direction: SpeedTransfer.Direction, limit: Int) async -> Outcome {
        let t = SpeedTransfer(direction, limit: limit)
        t.start()
        defer { t.finish() }
        var log = SpeedLog(), now = t.snapshot()
        while !now.isOver, now.seconds < Self.seconds {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return (nil, nil, 0) }
            now = t.snapshot()
            log.add(bytes: now.bytes, at: now.seconds)
            live?.points = log.points
            live?.fraction = max(now.seconds / Self.seconds, Double(now.bytes) / Double(limit))
        }
        // An interruption late in the test doesn't spoil what was measured before it.
        if now.trouble != nil, now.seconds < 3 { return (nil, now.trouble, now.bytes) }
        let result = log.result
        return (result, result == nil ? now.trouble ?? .noAnswer : nil, now.bytes)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

// MARK: - Moving data

/// Keeps several connections to Cloudflare's public speed test busy in one direction, and counts the bytes as they move.
/// Sends no cookies and nothing about this phone, and uploads only zeros. `finish` must be called.
private final class SpeedTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Direction { case down, up }

    private struct Lane { let session: URLSession; var size: Int; var began: TimeInterval = 0 }

    private static let connections = 4
    private static let smallest = 100_000, largestDown = 25_000_000, largestUp = 8_000_000

    private let direction: Direction
    private let limit: Int
    private let queue = OperationQueue()
    private let zeros: Data

    // Queue only
    private var lanes: [Lane] = []
    private var asked = 0
    private var errors = 0

    private let lock = NSLock()
    private var began = 0.0
    private var bytes = 0
    private var isOver = false
    private var trouble: SpeedTrouble?

    /// Never moves more than `limit` bytes of content.
    init(_ direction: Direction, limit: Int) {
        self.direction = direction
        self.limit = limit
        zeros = direction == .up ? Data(count: Self.largestUp) : Data()
        super.init()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        // Requests within one session share a single connection, so each connection gets its own.
        lanes = (0 ..< Self.connections).map { _ in
            Lane(session: URLSession(configuration: Self.configuration(timeout: 6), delegate: self, delegateQueue: queue), size: Self.smallest * 2)
        }
    }

    static func configuration(timeout: TimeInterval) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = false
        c.timeoutIntervalForRequest = timeout
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        // Compressed zeros would weigh next to nothing.
        c.httpAdditionalHeaders = ["Accept-Encoding": "identity"]
        return c
    }

    static func downloadRequest(bytes: Int) -> URLRequest { URLRequest(url: URL(string: "https://speed.cloudflare.com/__down?bytes=\(bytes)")!) }

    func start() {
        lock.lock(); began = Self.now; lock.unlock()
        queue.addOperation { for i in self.lanes.indices { self.next(i) } }
    }

    func snapshot() -> (bytes: Int, seconds: Double, isOver: Bool, trouble: SpeedTrouble?) {
        lock.lock(); defer { lock.unlock() }
        return (bytes, Self.now - began, isOver, trouble)
    }

    func finish() {
        end(nil)
        // On the queue, because starting a request on a closed session would crash.
        queue.addOperation { for l in self.lanes { l.session.invalidateAndCancel() } }
    }

    private var hasEnded: Bool { lock.lock(); defer { lock.unlock() }; return isOver }

    private func end(_ why: SpeedTrouble?) {
        lock.lock(); defer { lock.unlock() }
        guard !isOver else { return }
        isOver = true
        trouble = why
    }

    private func count(_ n: Int) {
        lock.lock(); defer { lock.unlock() }
        if !isOver { bytes += n }
    }

    private func next(_ i: Int) {
        guard !hasEnded else { return }
        let want = lanes[i].size, size = min(want, (limit - asked) / Self.connections)
        // Ends while all connections are still busy, so the last moments don't look slower than they were.
        guard size >= min(want, 1_000_000) else { end(nil); return }
        asked += size
        lanes[i].size = size
        lanes[i].began = Self.now
        switch direction {
        case .down:
            lanes[i].session.dataTask(with: Self.downloadRequest(bytes: size)).resume()
        case .up:
            var r = URLRequest(url: URL(string: "https://speed.cloudflare.com/__up")!)
            r.httpMethod = "POST"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            lanes[i].session.uploadTask(with: r, from: zeros.prefix(size)).resume()
        }
    }

    // MARK: Delegate, always on the queue

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 { completionHandler(.allow); return }
        end(status == 429 || status == 403 || status >= 500 ? .busy : .noAnswer)
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if direction == .down { count(data.count) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        if direction == .up { count(Int(bytesSent)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !hasEnded, let i = lanes.firstIndex(where: { $0.session === session }) else { return }
        if error != nil {
            errors += 1
            if errors >= Self.connections { end(.noAnswer) } else { next(i) }
            return
        }
        // Aim for chunks of about a second and a half: few enough pauses in between, and quick to adapt.
        let size = lanes[i].size, rate = Double(size) / max(Self.now - lanes[i].began, 0.02)
        let largest = min(direction == .down ? Self.largestDown : Self.largestUp, size * 8)
        lanes[i].size = max(Self.smallest, min(Int(rate * 1.5), largest))
        next(i)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
