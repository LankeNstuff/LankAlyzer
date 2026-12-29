import Foundation

// "Is it my Wi-Fi or my provider?" What was measured, and what can fairly be said about it. Nothing here touches the network.

/// A series of small requests to one address, boiled down.
public struct DelayResult: Codable, Hashable, Sendable {
    public enum Method: String, Codable, Sendable {
        case ping
        /// Small HTTPS requests, for networks that drop pings. Includes the server's own time, and goes through a VPN if there is one.
        case web
    }
    public var method: Method
    public var sent: Int
    public var received: Int
    public var medianMs: Double?
    /// Average difference between one reply and the next.
    public var jitterMs: Double?

    /// One entry per request in the order sent, nil where nothing came back.
    public init(replies: [Double?], method: Method = .ping) {
        let times = replies.compactMap { $0 }
        self.method = method
        sent = replies.count
        received = times.count
        medianMs = Self.median(times)
        jitterMs = Self.jitter(times)
    }

    public var lost: Int { sent - received }
    /// 0…1
    public var loss: Double { sent > 0 ? Double(lost) / Double(sent) : 0 }

    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    public static func jitter(_ values: [Double]) -> Double? {
        guard values.count > 1 else { return nil }
        return zip(values.dropFirst(), values).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(values.count - 1)
    }
}

public struct SpeedPoint: Codable, Hashable, Sendable, Identifiable {
    /// Since the transfer began.
    public var seconds: Double
    public var mbps: Double
    public var id: Double { seconds }
    public init(seconds: Double, mbps: Double) { self.seconds = seconds; self.mbps = mbps }
}

public struct SpeedResult: Codable, Hashable, Sendable {
    public var mbps: Double
    public var points: [SpeedPoint]
    public init(mbps: Double, points: [SpeedPoint] = []) { self.mbps = mbps; self.points = points }
}

/// Turns a running byte count into a speed.
public struct SpeedLog: Sendable {
    /// Connections start slowly, so the first seconds are left out of the average.
    public static let rampUp = 2.0
    /// Each point on the graph covers this long, because bytes arrive in bursts.
    static let window = 0.75

    private var samples: [(seconds: Double, bytes: Int)] = [(0, 0)]
    public private(set) var points: [SpeedPoint] = []
    public init() {}

    public var seconds: Double { samples[samples.count - 1].seconds }

    /// `bytes` is the total so far. Samples that do not move forward in time are ignored.
    public mutating func add(bytes: Int, at seconds: Double) {
        guard seconds > self.seconds else { return }
        samples.append((seconds, bytes))
        let from = samples.last { $0.seconds <= seconds - Self.window } ?? samples[0]
        points.append(SpeedPoint(seconds: seconds, mbps: Self.mbps(bytes - from.bytes, seconds - from.seconds)))
    }

    /// nil when the transfer was too short to say, or nothing moved.
    public var result: SpeedResult? {
        let last = samples[samples.count - 1]
        guard last.seconds >= 1, last.bytes > 0 else { return nil }
        // A very fast connection can use up its allowance within a few seconds.
        let skip = min(Self.rampUp, last.seconds / 3)
        var from = samples.last { $0.seconds <= skip } ?? samples[0]
        // On a very slow connection everything may move in one early burst. Then the whole transfer counts.
        if last.bytes <= from.bytes { from = samples[0] }
        return SpeedResult(mbps: Self.mbps(last.bytes - from.bytes, last.seconds - from.seconds), points: points)
    }

    private static func mbps(_ bytes: Int, _ seconds: Double) -> Double {
        seconds > 0 ? max(0, Double(bytes) * 8 / seconds / 1_000_000) : 0
    }
}

/// Why a speed is missing.
public enum SpeedTrouble: String, Codable, Sendable {
    case busy, noAnswer
    public var text: String {
        switch self {
        case .busy: return "The speed server is busy. Try the speed part again in a few minutes."
        case .noAnswer: return "The speed server did not answer."
        }
    }
}

public struct CheckResult: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var date: Date
    public var networkName: String
    /// nil when the router's address is unknown.
    public var router: DelayResult?
    public var internet: DelayResult?
    /// The router again, while the download was running.
    public var routerBusy: DelayResult?
    public var download: SpeedResult?
    public var upload: SpeedResult?
    public var trouble: SpeedTrouble?
    public var vpn: Bool
    public var bytesUsed: Int

    public init(id: UUID = UUID(), date: Date = .now, networkName: String, router: DelayResult? = nil, internet: DelayResult? = nil,
                routerBusy: DelayResult? = nil, download: SpeedResult? = nil, upload: SpeedResult? = nil,
                trouble: SpeedTrouble? = nil, vpn: Bool = false, bytesUsed: Int = 0) {
        self.id = id; self.date = date; self.networkName = networkName; self.router = router; self.internet = internet
        self.routerBusy = routerBusy; self.download = download; self.upload = upload; self.trouble = trouble
        self.vpn = vpn; self.bytesUsed = bytesUsed
    }

    public var verdict: ConnectionVerdict { ConnectionCheck.judge(self) }
}

public struct ConnectionVerdict: Hashable, Sendable {
    public enum Cause: String, Sendable, CaseIterable { case wifi, provider, both, neither, unclear }
    public enum Side: String, Sendable { case good, bad, unknown }
    public var cause: Cause
    public var wifi: Side
    public var provider: Side
    /// Two or three short sentences with the measured numbers.
    public var reason: String
    /// One or two things to do.
    public var suggestions: [String]

    public var title: String {
        switch cause {
        case .wifi: return "It looks like your Wi-Fi"
        case .provider: return "It looks like your provider"
        case .both: return "It looks like both"
        case .neither: return "Both look fine"
        case .unclear: return "Can't tell this time"
        }
    }
}

public enum ConnectionCheck {
    /// The limits are deliberately loose. A healthy router answers over Wi-Fi in 2 to 10 ms, and a nearby server on the
    /// internet in 5 to 40 ms, so whatever crosses these lines is something a person would notice.
    public enum Limit {
        /// Lost pings count from three on, so that one or two unlucky ones never decide anything.
        public static let lostPings = 3
        public static let wifiLoss = 0.10
        public static let wifiDelayMs = 30.0
        public static let wifiJitterMs = 30.0
        /// A router that answers this much later during the download has data queueing on the Wi-Fi side. That is normal on a
        /// fast connection, so it only counts below `queueMbps`.
        public static let queueMs = 100.0
        public static let queueMbps = 25.0
        /// Under this much extra delay during the download, the Wi-Fi was not what held the speed back.
        public static let noQueueMs = 30.0

        /// Everything about the provider is measured on top of what the Wi-Fi already costs.
        public static let providerLoss = 0.15
        /// With bad Wi-Fi the comparison is shakier, so it takes more to blame the provider as well.
        public static let providerLossOverBadWiFi = 0.25
        public static let providerDelayMs = 100.0
        /// HTTPS requests include the server's own time.
        public static let providerWebDelayMs = 150.0
        public static let providerJitterMs = 40.0
        /// Slow for video calls and streaming, whatever the contract says.
        public static let slowDownMbps = 10.0
        public static let slowUpMbps = 1.0
        /// Fewer replies than this during the download say nothing.
        public static let busyReplies = 5
    }

    public static func judge(_ r: CheckResult) -> ConnectionVerdict {
        let net = r.internet.flatMap { $0.received > 0 ? $0 : nil }
        guard let router = r.router, router.received > 0, let routerMs = router.medianMs else { return withoutRouter(r, net) }

        // Pings to the internet cross the same Wi-Fi. If they do better than those to the router, the router is merely slow
        // or picky about answering, so the better of the two is the most the Wi-Fi can be blamed for.
        let netPing = net?.method == .ping ? net : nil
        let wifiLoss = min(router.loss, netPing?.loss ?? 1)
        let wifiMs = min(routerMs, net?.medianMs ?? .infinity)
        let wifiJitter = min(router.jitterMs ?? 0, netPing?.jitterMs ?? .infinity)
        let rise = r.routerBusy.flatMap { b in b.received >= Limit.busyReplies ? b.medianMs.map { $0 - routerMs } : nil }

        var wifiFaults: [String] = []
        if router.lost >= Limit.lostPings, wifiLoss >= Limit.wifiLoss {
            wifiFaults.append("\(router.lost) of \(router.sent) pings to your router got no reply.")
        }
        if wifiMs >= Limit.wifiDelayMs { wifiFaults.append("Your router took \(ms(routerMs)) to answer, and under 10 ms is normal.") }
        if wifiJitter >= Limit.wifiJitterMs {
            wifiFaults.append("The delay to your router kept jumping, by \(ms(router.jitterMs ?? wifiJitter)) on average.")
        }
        if let rise, rise >= Limit.queueMs, let down = r.download?.mbps, down < Limit.queueMbps {
            wifiFaults.append("During the download, at \(mbps(down)), the delay to your router rose from \(ms(routerMs)) to \(ms(routerMs + rise)).")
        }
        let wifiBad = !wifiFaults.isEmpty

        var providerFaults: [String] = [], isSlow = false, isSilent = false
        if let net, let netMs = net.medianMs {
            let needed = wifiBad ? Limit.providerLossOverBadWiFi : Limit.providerLoss
            if let p = netPing, p.lost >= Limit.lostPings, p.loss - wifiLoss >= needed - 1e-9 {
                providerFaults.append("\(p.lost) of \(p.sent) pings to the internet got no reply, against \(router.lost) of \(router.sent) to your router.")
            }
            // A VPN sends web requests on a detour of its own, which is not the provider's doing.
            if netMs - wifiMs >= (net.method == .ping ? Limit.providerDelayMs : Limit.providerWebDelayMs), net.method == .ping || !r.vpn {
                providerFaults.append("The internet took \(ms(netMs)) to answer, and your router only \(ms(routerMs)).")
            }
            if !wifiBad, let j = netPing?.jitterMs, j - wifiJitter >= Limit.providerJitterMs {
                providerFaults.append("The delay to the internet kept jumping, by \(ms(j)) on average.")
            }
        } else if !wifiBad, r.internet != nil {
            isSilent = true
            providerFaults.append("Nothing on the internet answered.")
        }
        let slow = slowness(r)
        if let slow, !wifiBad, !isSilent, !r.vpn, let rise, rise < Limit.noQueueMs {
            isSlow = true
            providerFaults.append("\(slow), and your router stayed quick during the download, so the slow part seems to lie beyond your Wi-Fi.")
        }
        let providerBad = !providerFaults.isEmpty

        let fineWiFi = "\(routerMs < Limit.wifiDelayMs ? "Your router answered in \(ms(routerMs))" : "The internet answered in \(ms(wifiMs))"), so your Wi-Fi looks fine."
        switch (wifiBad, providerBad) {
        case (true, true):
            return finish(r, .both, .bad, .bad, [wifiFaults[0], providerFaults[0]], [
                "Start with the Wi-Fi: move close to the router and check again.",
                "If it's still bad there, restart the router, then contact your provider with these numbers.",
            ])
        case (true, false):
            var reason = Array(wifiFaults.prefix(2))
            if net == nil {
                reason.append("The internet didn't answer either, which bad Wi-Fi can cause by itself.")
            } else if let p = netPing?.medianMs, p >= routerMs {
                reason.append("The way from the router to the internet added only \(ms(p - routerMs)).")
            }
            return finish(r, .wifi, .bad, net == nil ? .unknown : .good, reason, [
                "Move closer to the router and check again. If that helps, the signal is too weak where you were.",
                "If it doesn't help, restart the router and pause big downloads on other devices.",
            ])
        case (false, true):
            return finish(r, .provider, .good, .bad, [fineWiFi] + providerFaults.prefix(2), [
                isSilent ? "Restart your modem or router, and see if your provider reports an outage."
                    : isSlow && providerFaults.count == 1 ? "Compare these speeds with the ones in your contract."
                    : "Restart your modem or router, then check again.",
                "If it stays like this, contact your provider and give them these numbers.",
            ])
        case (false, false):
            if let slow {
                let why = r.vpn ? "A VPN seems to be on, so the speed says little about your provider."
                    : "The measurements don't show where the speed is lost."
                return finish(r, .unclear, .good, .unknown, ["\(slow), but the delays look normal.", why], [
                    "Check again close to the router. If the speed goes up, it's the Wi-Fi.",
                ])
            }
            guard let net, let netMs = net.medianMs else {
                return finish(r, .unclear, .good, .unknown, [fineWiFi, "The internet part wasn't measured."], ["Check again in a moment."])
            }
            let lost = router.lost + (netPing?.lost ?? 0), sent = router.sent + (netPing?.sent ?? 0)
            return finish(r, .neither, .good, .good, [
                "Your router answered in \(ms(routerMs)) and the internet in \(ms(netMs)).",
                lost == 0 ? "No pings were lost." : "\(lost) of \(sent) pings were lost, which is not unusual.",
                speeds(r),
            ], fineTips)
        }
    }

    /// Without the router's answer nothing can be pinned on either side, unless the whole way is fine.
    private static func withoutRouter(_ r: CheckResult, _ net: DelayResult?) -> ConnectionVerdict {
        let silent = r.router == nil ? "No router address was found." : "Your router didn't answer pings, and some routers never do."
        let tips = [
            "Check again right next to the router. If things improve, it's the Wi-Fi.",
            r.router == nil ? "Turn Wi-Fi off and on, then check again."
                : "Make sure LankAlyzer is turned on in Settings > Privacy & Security > Local Network.",
        ]
        guard let net, let netMs = net.medianMs else {
            return finish(r, .unclear, .unknown, .unknown, [silent, "The internet didn't answer either."], tips)
        }
        var faults: [String] = []
        if net.method == .ping, net.lost >= Limit.lostPings, net.loss >= Limit.wifiLoss {
            faults.append("\(net.lost) of \(net.sent) pings to the internet got no reply.")
        }
        if netMs >= (net.method == .ping ? Limit.providerDelayMs : Limit.providerWebDelayMs) {
            faults.append("The internet took \(ms(netMs)) to answer.")
        }
        if net.method == .ping, let j = net.jitterMs, j >= Limit.providerJitterMs {
            faults.append("The delay to the internet kept jumping, by \(ms(j)) on average.")
        }
        if let slow = slowness(r) { faults.append(slow + ".") }
        guard let first = faults.first else {
            return finish(r, .neither, .unknown, .good, [
                silent, "The internet answered in \(ms(netMs)), so the whole way seems to work well.", speeds(r),
            ], fineTips)
        }
        return finish(r, .unclear, .unknown, .unknown, [first, silent, "So there's no telling which side is at fault."], tips)
    }

    private static let fineTips = [
        "If one app or website is slow, the trouble is probably on its side.",
        "If the trouble comes and goes, check again while it's happening.",
    ]

    private static func finish(_ r: CheckResult, _ cause: ConnectionVerdict.Cause, _ wifi: ConnectionVerdict.Side,
                               _ provider: ConnectionVerdict.Side, _ reason: [String], _ suggestions: [String]) -> ConnectionVerdict {
        // A VPN is the easiest thing to rule out, so it comes first.
        let tips = r.vpn && cause != .neither && cause != .wifi ? ["Turn off your VPN and check again."] + suggestions : suggestions
        return ConnectionVerdict(cause: cause, wifi: wifi, provider: provider,
                                 reason: reason.filter { !$0.isEmpty }.joined(separator: " "), suggestions: Array(tips.prefix(2)))
    }

    private static func slowness(_ r: CheckResult) -> String? {
        if let d = r.download?.mbps, d < Limit.slowDownMbps { return "Download reached only \(mbps(d))" }
        if let u = r.upload?.mbps, u < Limit.slowUpMbps { return "Upload reached only \(mbps(u))" }
        return nil
    }

    private static func speeds(_ r: CheckResult) -> String {
        switch (r.download?.mbps, r.upload?.mbps) {
        case let (d?, u?): return "Download reached \(mbps(d)) and upload \(mbps(u))."
        case let (d?, nil): return "Download reached \(mbps(d))."
        case let (nil, u?): return "Upload reached \(mbps(u))."
        case (nil, nil): return "The speed wasn't measured, so this covers the delay only."
        }
    }

    // MARK: Numbers in words

    /// "4.2" or "38"
    public static func number(ms v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 9.95 ? 1 : 0))) }
    /// "0.42", "8.3" or "212"
    public static func number(mbps v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 0.995 ? 2 : v < 99.5 ? 1 : 0))) }
    private static func ms(_ v: Double) -> String { number(ms: v) + " ms" }
    private static func mbps(_ v: Double) -> String { number(mbps: v) + " Mbps" }
}
