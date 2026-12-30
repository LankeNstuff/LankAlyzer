import Foundation
import LankCore

enum RemoteKey: String, CaseIterable {
    case back, home, power, up, left, select, right, down, volumeDown, mute, volumeUp, rewind, play, forward
}

struct GadgetState: Equatable {
    struct Media: Equatable { var title: String?, artist: String?, isPlaying: Bool, canSkip: Bool }
    struct Switch: Equatable, Identifiable { let id: String, name: String; var isOn: Bool; var level: Int?; var isReachable = true }
    struct App: Equatable, Identifiable { let id: String, name: String }
    struct Fact: Equatable { let label: String, value: String }
    struct Pairing: Equatable { let text: String, button: String }

    var media: Media?
    /// 0 to 100.
    var volume: Int?
    var isMuted: Bool?
    var switches: [Switch] = []
    var keys: Set<RemoteKey> = []
    var apps: [App] = []
    var printer: IPP.Status?
    var facts: [Fact] = []
    /// Set while the device still has to give permission.
    var pairing: Pairing?
    var note: String?

    static func == (a: GadgetState, b: GadgetState) -> Bool {
        a.media == b.media && a.volume == b.volume && a.isMuted == b.isMuted && a.switches == b.switches && a.keys == b.keys && a.apps == b.apps
            && a.facts == b.facts && a.pairing == b.pairing && a.note == b.note && a.printer?.state == b.printer?.state
            && a.printer?.problems == b.printer?.problems && a.printer?.supplies == b.printer?.supplies
    }
}

enum GadgetCommand {
    case key(RemoteKey), play, pause, next, previous, stop, volume(Int), mute(Bool), launch(String), turn(String, Bool), level(String, Int), pair
}

/// One way to control a device. A device can have several.
@MainActor protocol Gadget: AnyObject {
    var id: String { get }
    var title: String { get }
    func refresh() async throws -> GadgetState
    func perform(_ command: GadgetCommand) async throws
    func close()
}
extension Gadget { func close() {} }

private func whole(_ any: Any?) -> Int? { (any as? NSNumber)?.intValue }
private func truth(_ any: Any?) -> Bool? { (any as? NSNumber)?.boolValue }
private func percent(_ v: Int, of top: Int) -> Int { min(max(Int((Double(v) / Double(top) * 100).rounded()), 0), 100) }

// MARK: - Finding them

/// Asks one device which ways of control it understands. Only questions, nothing is changed.
@MainActor enum GadgetFinder {
    static let ports = [80, 631, 1400, 3000, 3001, 8001, 8002, 8009, 8060, 9123, 9999]

    static func find(_ ip: IPv4, interface: String?) async -> [any Gadget] {
        let prober = Prober(interface: interface), client = LocalClient(host: ip.description)
        async let answers = prober.tcpProbe(ports.map { (ip: ip, port: $0) }, timeout: 0.9)
        async let pages = prober.descriptionPages(of: ip)
        let open = Set((await answers[ip] ?? [:]).filter { $0.value == .open }.map(\.key))

        async let roku = open.contains(8060) ? RokuGadget.make(client) : nil
        async let samsung = open.contains(8001) || open.contains(8002) ? SamsungGadget.make(client, secure: open.contains(8002)) : nil
        async let lg = open.contains(3000) || open.contains(3001) ? LGGadget.make(client, secure: open.contains(3001)) : nil
        async let cast = open.contains(8009) ? CastGadget.make(client) : nil
        async let printer = open.contains(631) ? PrinterGadget.make(client) : nil
        async let web = open.contains(80) ? smartHome(client) : nil
        async let elgato = open.contains(9123) ? ElgatoGadget.make(client) : nil
        async let kasa = open.contains(9999) ? KasaGadget.make(client) : nil
        var found: [(any Gadget)?] = [await roku, await samsung, await lg, await cast, await printer, await web, await elgato, await kasa]

        var urls = await pages
        if open.contains(1400), let sonos = URL(string: "http://\(ip):1400/xml/device_description.xml"), !urls.contains(sonos) { urls.append(sonos) }
        var known: Set<String> = []
        for url in urls {
            guard let reply = try? await client.request("GET", url.path + (url.query.map { "?" + $0 } ?? ""), port: url.port ?? 80), reply.isOK,
                  let d = UPnPDevice(description: reply.body, page: url) else { continue }
            for g in [MediaGadget(client, d) as (any Gadget)?, WemoGadget(client, d), RouterGadget(client, d)] {
                if let g, known.insert(g.id).inserted { found.append(g) }
            }
        }
        return found.compactMap { $0 }
    }

    /// Several brands answer on the plain web port, each at its own address.
    private static func smartHome(_ c: LocalClient) async -> (any Gadget)? {
        async let shelly = try? c.request("GET", "/shelly"), wled = try? c.request("GET", "/json/info")
        async let hue = try? c.request("GET", "/api/0/config"), tasmota = try? c.request("GET", "/cm?cmnd=State")
        let s = await shelly?.object, w = await wled?.object, h = await hue?.object, t = await tasmota?.object
        if let s, s["mac"] != nil, s["type"] != nil || s["gen"] != nil {
            return ShellyGadget(c, isNew: s["gen"] != nil, isLocked: truth(s["auth"]) == true || truth(s["auth_en"]) == true)
        }
        if let w, w["brand"] as? String == "WLED" { return WLEDGadget(c, name: w["name"] as? String) }
        if let h, let bridge = h["bridgeid"] as? String { return HueGadget(c, bridge: bridge, name: h["name"] as? String) }
        if let t, t["POWER"] != nil || t["POWER1"] != nil { return TasmotaGadget(c) }
        return nil
    }
}

// MARK: - TVs

@MainActor final class RokuGadget: Gadget {
    let id = "roku", title: String
    private let c: LocalClient
    private var apps: [GadgetState.App]?
    private init(_ c: LocalClient, _ title: String) { self.c = c; self.title = title }

    static func make(_ c: LocalClient) async -> (any Gadget)? {
        guard let r = try? await c.request("GET", "/query/device-info", port: 8060), let x = XMLNode.parse(r.body), x.name == "device-info" else { return nil }
        return RokuGadget(c, "Roku remote")
    }

    func refresh() async throws -> GadgetState {
        if apps == nil, let r = try? await c.request("GET", "/query/apps", port: 8060), r.isOK, let x = XMLNode.parse(r.body) {
            apps = x.all("app").prefix(60).compactMap { a in a.attributes["id"].map { GadgetState.App(id: $0, name: a.text.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        }
        let r = try await c.request("GET", "/query/active-app", port: 8060)
        var s = GadgetState(keys: Set(RemoteKey.allCases), apps: apps ?? [])
        if let now = XMLNode.parse(r.body)?.value("app") { s.facts = [.init(label: "On screen", value: now)] }
        return s
    }

    func perform(_ command: GadgetCommand) async throws {
        let path: String
        switch command {
        case .launch(let id):
            guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return }
            path = "/launch/\(id)"
        case .key(let k):
            let names: [RemoteKey: String] = [.back: "Back", .home: "Home", .power: "Power", .up: "Up", .down: "Down", .left: "Left", .right: "Right",
                                              .select: "Select", .volumeUp: "VolumeUp", .volumeDown: "VolumeDown", .mute: "VolumeMute", .rewind: "Rev", .play: "Play", .forward: "Fwd"]
            path = "/keypress/\(names[k] ?? "Home")"
        default: return
        }
        let r = try await c.request("POST", path, port: 8060)
        // Roku has a setting that turns control by apps off.
        if r.status == 401 || r.status == 403 { throw LocalTrouble.notAllowed }
        if !r.isOK { throw LocalTrouble.refused }
    }
}

@MainActor final class SamsungGadget: Gadget {
    let id = "samsung", title = "Samsung TV remote"
    private let c: LocalClient, secure: Bool, key: String
    private var socket: LocalSocket?
    private var isPaired = false, isRefused = false
    private init(_ c: LocalClient, secure: Bool, key: String) { self.c = c; self.secure = secure; self.key = "samsung:" + key }

    static func make(_ c: LocalClient, secure: Bool) async -> (any Gadget)? {
        guard let r = try? await c.request("GET", "/api/v2/", port: 8001), let d = r.object?["device"] as? [String: Any] else { return nil }
        return SamsungGadget(c, secure: secure, key: d["id"] as? String ?? c.host)
    }

    func refresh() async throws -> GadgetState {
        if isPaired, socket?.isOpen == true { return GadgetState(keys: Set(RemoteKey.allCases)) }
        return GadgetState(pairing: .init(text: isRefused ? "The TV said no. Allow LankAlyzer in the TV's device settings, then try again."
                                                          : "Turn the TV on. It may ask you to allow LankAlyzer.", button: "Connect to TV"))
    }

    func perform(_ command: GadgetCommand) async throws {
        switch command {
        case .pair: try await pair()
        case .key(let k):
            let names: [RemoteKey: String] = [.back: "KEY_RETURN", .home: "KEY_HOME", .power: "KEY_POWER", .up: "KEY_UP", .down: "KEY_DOWN", .left: "KEY_LEFT", .right: "KEY_RIGHT",
                                              .select: "KEY_ENTER", .volumeUp: "KEY_VOLUP", .volumeDown: "KEY_VOLDOWN", .mute: "KEY_MUTE", .rewind: "KEY_REWIND", .play: "KEY_PLAY", .forward: "KEY_FF"]
            guard let socket else { throw LocalTrouble.gone }
            try socket.send(["method": "ms.remote.control", "params": ["Cmd": "Click", "DataOfCmd": names[k] ?? "KEY_HOME", "Option": "false", "TypeOfRemote": "SendRemoteKey"]])
        default: break
        }
    }

    private func pair() async throws {
        close()
        isRefused = false
        var link = "\(secure ? "wss" : "ws")://\(c.host):\(secure ? 8002 : 8001)/api/v2/channels/samsung.remote.control?name=\(Data("LankAlyzer".utf8).base64EncodedString())"
        if let token = PairingKeys.get(key)?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { link += "&token=\(token)" }
        guard let url = URL(string: link) else { return }
        let s = LocalSocket(web: url)
        socket = s
        s.onData = { [weak self] data in
            guard let self, let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            switch m["event"] as? String {
            case "ms.channel.connect":
                self.isPaired = true
                let token = (m["data"] as? [String: Any])?["token"]
                if let t = token as? String ?? (token as? NSNumber)?.stringValue { PairingKeys.set(self.key, t) }
            case "ms.channel.unauthorized": self.isRefused = true
            default: break
            }
        }
        try await s.open()
        // Time to walk through the question on the TV.
        for _ in 0 ..< 300 where !isPaired && !isRefused && s.isOpen { try await Task.sleep(for: .milliseconds(100)) }
        if !isPaired { close(); throw LocalTrouble.notAllowed }
    }

    func close() { socket?.close(); socket = nil; isPaired = false }
}

@MainActor final class LGGadget: Gadget {
    let id = "lg", title = "LG TV remote"
    private let c: LocalClient, secure: Bool
    private var main: LocalSocket?, pointer: LocalSocket?
    private var isRegistered = false, isRefused = false, pointerURL: URL?
    private init(_ c: LocalClient, secure: Bool) { self.c = c; self.secure = secure }

    static func make(_ c: LocalClient, secure: Bool) async -> (any Gadget)? {
        // The TV's control port answers a plain question with this greeting.
        guard let r = try? await c.request("GET", "/", port: secure ? 3001 : 3000, tls: secure), r.text.contains("Hello world") else { return nil }
        return LGGadget(c, secure: secure)
    }

    func refresh() async throws -> GadgetState {
        if pointer?.isOpen == true { return GadgetState(keys: Set(RemoteKey.allCases)) }
        return GadgetState(pairing: .init(text: isRefused ? "The TV said no. Try again and choose Yes on the TV." : "Turn the TV on. It asks you to allow LankAlyzer the first time.", button: "Connect to TV"))
    }

    func perform(_ command: GadgetCommand) async throws {
        switch command {
        case .pair: try await pair()
        case .key(.power): try main?.send(["type": "request", "id": "off", "uri": "ssap://system/turnOff"])
        case .key(let k):
            let names: [RemoteKey: String] = [.back: "BACK", .home: "HOME", .up: "UP", .down: "DOWN", .left: "LEFT", .right: "RIGHT", .select: "ENTER", .volumeUp: "VOLUMEUP",
                                              .volumeDown: "VOLUMEDOWN", .mute: "MUTE", .rewind: "REWIND", .play: "PLAY", .forward: "FASTFORWARD"]
            guard let pointer else { throw LocalTrouble.gone }
            try pointer.send(Data("type:button\nname:\(names[k] ?? "HOME")\n\n".utf8))
        default: break
        }
    }

    private func pair() async throws {
        close()
        isRefused = false
        guard let url = URL(string: secure ? "wss://\(c.host):3001/" : "ws://\(c.host):3000/") else { return }
        let s = LocalSocket(web: url), store = "lg:" + c.host
        main = s
        s.onData = { [weak self] data in
            guard let self, let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            let p = m["payload"] as? [String: Any]
            switch m["type"] as? String {
            case "registered":
                self.isRegistered = true
                if let k = p?["client-key"] as? String { PairingKeys.set(store, k) }
            case "error": if !self.isRegistered { self.isRefused = true }
            case "response": if let path = p?["socketPath"] as? String, let u = URL(string: path), u.host == self.c.host { self.pointerURL = u }
            default: break
            }
        }
        try await s.open()
        var payload: [String: Any] = ["forcePairing": false, "pairingType": "PROMPT",
                                      "manifest": ["manifestVersion": 1, "appVersion": "1.1",
                                                   "permissions": ["LAUNCH", "CONTROL_AUDIO", "CONTROL_POWER", "CONTROL_INPUT_MEDIA_PLAYBACK", "CONTROL_INPUT_TV", "CONTROL_MOUSE_AND_KEYBOARD", "READ_INSTALLED_APPS"]] as [String: Any]]
        if let k = PairingKeys.get(store) { payload["client-key"] = k }
        try s.send(["type": "register", "id": "register", "payload": payload])
        for _ in 0 ..< 300 where !isRegistered && !isRefused && s.isOpen { try await Task.sleep(for: .milliseconds(100)) }
        guard isRegistered else { close(); throw LocalTrouble.notAllowed }
        try s.send(["type": "request", "id": "pointer", "uri": "ssap://com.webos.service.networkinput/getPointerInputSocket"])
        for _ in 0 ..< 50 where pointerURL == nil && s.isOpen { try await Task.sleep(for: .milliseconds(100)) }
        guard let pointerURL else { close(); throw LocalTrouble.refused }
        let p = LocalSocket(web: pointerURL)
        try await p.open()
        pointer = p
    }

    func close() {
        main?.close(); pointer?.close()
        main = nil; pointer = nil; pointerURL = nil; isRegistered = false
    }
}

// MARK: - Playing

/// Any TV, speaker or receiver that follows the UPnP standard, Sonos included.
@MainActor final class MediaGadget: Gadget {
    let id = "media", title: String
    private let c: LocalClient, transport: UPnPDevice.Service?, sound: UPnPDevice.Service?

    init?(_ c: LocalClient, _ d: UPnPDevice) {
        transport = d.service("AVTransport")
        sound = d.service("RenderingControl")
        guard transport != nil || sound != nil else { return nil }
        self.c = c
        title = "Playing" + (d.name.map { " on \($0)" } ?? "")
    }

    private func call(_ action: String, _ service: UPnPDevice.Service?, _ arguments: [(String, String)] = []) async throws -> XMLNode? {
        guard let service else { return nil }
        let m = UPnPDevice.call(action, on: service.type, [("InstanceID", "0")] + arguments)
        let r = try await c.request("POST", service.path, port: service.port, headers: m.headers, body: m.body)
        guard r.isOK else { throw LocalTrouble.refused }
        return XMLNode.parse(r.body)
    }

    func refresh() async throws -> GadgetState {
        var s = GadgetState()
        if transport != nil {
            let state = try await call("GetTransportInfo", transport)?.value("CurrentTransportState") ?? ""
            let about = (try? await call("GetPositionInfo", transport))?.value("TrackMetaData").flatMap { XMLNode.parse(Data($0.utf8)) }
            s.media = .init(title: about?.value("title"), artist: about?.value("creator") ?? about?.value("artist"), isPlaying: state == "PLAYING" || state == "TRANSITIONING", canSkip: true)
        }
        if sound != nil {
            s.volume = (try? await call("GetVolume", sound, [("Channel", "Master")]))?.value("CurrentVolume").flatMap { Int($0) }
            s.isMuted = (try? await call("GetMute", sound, [("Channel", "Master")]))?.value("CurrentMute").map { $0 == "1" || $0.lowercased() == "true" }
        }
        return s
    }

    func perform(_ command: GadgetCommand) async throws {
        switch command {
        case .play: _ = try await call("Play", transport, [("Speed", "1")])
        case .pause: _ = try await call("Pause", transport)
        case .stop: _ = try await call("Stop", transport)
        case .next: _ = try await call("Next", transport)
        case .previous: _ = try await call("Previous", transport)
        case .volume(let v): _ = try await call("SetVolume", sound, [("Channel", "Master"), ("DesiredVolume", "\(v)")])
        case .mute(let on): _ = try await call("SetMute", sound, [("Channel", "Master"), ("DesiredMute", on ? "1" : "0")])
        default: break
        }
    }
}

/// Chromecast, Google TV, Nest speakers and everything else with Google Cast built in.
@MainActor final class CastGadget: Gadget {
    let id = "cast", title = "Google Cast"
    private static let link = "urn:x-cast:com.google.cast.tp.connection", beat = "urn:x-cast:com.google.cast.tp.heartbeat"
    private static let receiver = "urn:x-cast:com.google.cast.receiver", player = "urn:x-cast:com.google.cast.media"
    private let c: LocalClient
    private var socket: LocalSocket?, buffer = Data(), number = 1
    private var volume: Int?, isMuted: Bool?, app: (name: String, session: String, channel: String)?, joined: Set<String> = []
    private var session: Int?, media: GadgetState.Media?, hasStatus = false

    private init(_ c: LocalClient) { self.c = c }

    static func make(_ c: LocalClient) async -> (any Gadget)? {
        let g = CastGadget(c)
        guard (try? await g.connect()) != nil else { g.close(); return nil }
        return g
    }

    private func connect() async throws {
        if socket?.isOpen == true { return }
        close()
        let s = LocalSocket(host: c.host, port: 8009, tls: true)
        socket = s
        s.onData = { [weak self] data in
            guard let self else { return }
            self.buffer.append(data)
            guard let messages = CastWire.decode(&self.buffer) else { self.close(); return }
            for m in messages { self.take(m.from, m.space, m.json) }
        }
        try await s.open()
        try say("receiver-0", Self.link, ["type": "CONNECT"])
        try say("receiver-0", Self.receiver, ["type": "GET_STATUS"])
        for _ in 0 ..< 40 where !hasStatus && s.isOpen { try await Task.sleep(for: .milliseconds(50)) }
        if !hasStatus { throw LocalTrouble.noAnswer }
    }

    private func say(_ to: String, _ space: String, _ json: [String: Any]) throws {
        guard let socket else { throw LocalTrouble.gone }
        var j = json
        if space == Self.receiver || space == Self.player { j["requestId"] = number; number += 1 }
        try socket.send(CastWire.encode(to: to, space: space, j))
    }

    private func take(_ from: String, _ space: String, _ json: [String: Any]) {
        switch (space, json["type"] as? String) {
        case (Self.beat, "PING"): try? say(from, Self.beat, ["type": "PONG"])
        case (Self.link, "CLOSE"): joined.remove(from)
        case (Self.receiver, "RECEIVER_STATUS"):
            guard let s = json["status"] as? [String: Any] else { return }
            hasStatus = true
            if let v = s["volume"] as? [String: Any] {
                if let l = (v["level"] as? NSNumber)?.doubleValue { volume = Int((l * 100).rounded()) }
                isMuted = truth(v["muted"])
            }
            let a = (s["applications"] as? [[String: Any]])?.first { truth($0["isIdleScreen"]) != true }
            if let a, let name = a["displayName"] as? String, let session = a["sessionId"] as? String, let channel = a["transportId"] as? String {
                app = (name, session, channel)
                if joined.insert(channel).inserted { try? say(channel, Self.link, ["type": "CONNECT"]) }
                try? say(channel, Self.player, ["type": "GET_STATUS"])
            } else {
                app = nil; session = nil; media = nil
            }
        case (Self.player, "MEDIA_STATUS"):
            guard from == app?.channel else { return }
            guard let s = (json["status"] as? [[String: Any]])?.first else { session = nil; media = nil; return }
            session = whole(s["mediaSessionId"])
            let state = s["playerState"] as? String
            let about = (s["media"] as? [String: Any])?["metadata"] as? [String: Any]
            if state == "IDLE" { media = nil; return }
            // Later messages leave out what hasn't changed.
            media = .init(title: about?["title"] as? String ?? media?.title, artist: about?["artist"] as? String ?? about?["subtitle"] as? String ?? media?.artist,
                          isPlaying: state == "PLAYING" || state == "BUFFERING", canSkip: false)
        default: break
        }
    }

    func refresh() async throws -> GadgetState {
        try await connect()
        try say("receiver-0", Self.receiver, ["type": "GET_STATUS"])
        try await Task.sleep(for: .milliseconds(350))
        var s = GadgetState(media: media, volume: volume, isMuted: isMuted)
        if let app { s.facts = [.init(label: "App", value: app.name)] } else { s.note = "Nothing is playing." }
        return s
    }

    func perform(_ command: GadgetCommand) async throws {
        try await connect()
        switch command {
        case .volume(let v): try say("receiver-0", Self.receiver, ["type": "SET_VOLUME", "volume": ["level": Double(v) / 100]])
        case .mute(let on): try say("receiver-0", Self.receiver, ["type": "SET_VOLUME", "volume": ["muted": on]])
        case .stop: if let app { try say("receiver-0", Self.receiver, ["type": "STOP", "sessionId": app.session]) }
        case .play, .pause:
            guard let app, let session else { throw LocalTrouble.refused }
            var type = "PLAY"
            if case .pause = command { type = "PAUSE" }
            try say(app.channel, Self.player, ["type": type, "mediaSessionId": session])
        default: break
        }
    }

    func close() {
        socket?.close(); socket = nil
        buffer = Data(); joined = []; hasStatus = false; app = nil; session = nil; media = nil
    }
}

// MARK: - Printers

/// Any printer that works with AirPrint.
@MainActor final class PrinterGadget: Gadget {
    let id = "printer", title = "Printer"
    private let c: LocalClient, path: String, tls: Bool
    private init(_ c: LocalClient, path: String, tls: Bool) { self.c = c; self.path = path; self.tls = tls }

    static func make(_ c: LocalClient) async -> (any Gadget)? {
        for (path, tls) in [("/ipp/print", false), ("/ipp/print", true), ("/ipp/printer", false), ("/", false)] {
            let g = PrinterGadget(c, path: path, tls: tls)
            if (try? await g.status()) != nil { return g }
        }
        return nil
    }

    private func status() async throws -> IPP.Status {
        let r = try await c.request("POST", path, port: 631, tls: tls, headers: ["Content-Type": "application/ipp"], body: IPP.stateRequest(uri: "ipp://\(c.host):631\(path)"))
        guard r.isOK, let s = IPP.status(r.body) else { throw LocalTrouble.refused }
        return s
    }

    func refresh() async throws -> GadgetState { GadgetState(printer: try await status()) }
    func perform(_ command: GadgetCommand) async throws {}
}

// MARK: - Lights and plugs

@MainActor final class HueGadget: Gadget {
    let id = "hue", title: String
    private let c: LocalClient, bridge: String
    init(_ c: LocalClient, bridge: String, name: String?) { self.c = c; self.bridge = "hue:" + bridge; title = name ?? "Philips Hue" }

    func refresh() async throws -> GadgetState {
        let ask = GadgetState(pairing: .init(text: "Press the round button on the Hue hub, then tap Connect within 30 seconds.", button: "Connect"))
        guard let key = PairingKeys.get(bridge) else { return ask }
        guard let all = try await c.json("GET", "/api/\(key)/lights") as? [String: [String: Any]] else { return ask }
        let lights = all.compactMap { id, l -> GadgetState.Switch? in
            guard let name = l["name"] as? String, let s = l["state"] as? [String: Any], let on = truth(s["on"]) else { return nil }
            return .init(id: id, name: name, isOn: on, level: whole(s["bri"]).map { percent($0, of: 254) }, isReachable: truth(s["reachable"]) ?? true)
        }
        return GadgetState(switches: lights.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func perform(_ command: GadgetCommand) async throws {
        if case .pair = command {
            let r = try await c.json("POST", "/api", send: ["devicetype": "lankalyzer#iphone"]) as? [[String: Any]]
            guard let key = (r?.first?["success"] as? [String: Any])?["username"] as? String,
                  key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw LocalTrouble.notAllowed }
            PairingKeys.set(bridge, key)
            return
        }
        guard let key = PairingKeys.get(bridge) else { throw LocalTrouble.notAllowed }
        switch command {
        case .turn(let id, let on): _ = try await c.json("PUT", "/api/\(key)/lights/\(id)/state", send: ["on": on])
        case .level(let id, let v): _ = try await c.json("PUT", "/api/\(key)/lights/\(id)/state", send: ["on": true, "bri": max(1, v * 254 / 100)])
        default: break
        }
    }
}

@MainActor final class ShellyGadget: Gadget {
    let id = "shelly", title = "Shelly"
    private let c: LocalClient, isNew: Bool, isLocked: Bool
    init(_ c: LocalClient, isNew: Bool, isLocked: Bool) { self.c = c; self.isNew = isNew; self.isLocked = isLocked }

    func refresh() async throws -> GadgetState {
        if isLocked { return GadgetState(note: "This one has a password, so use its settings page.") }
        guard let s = try await c.json("GET", isNew ? "/rpc/Shelly.GetStatus" : "/status") as? [String: Any] else { throw LocalTrouble.refused }
        var out: [GadgetState.Switch] = []
        if isNew {
            for (key, value) in s.sorted(by: { $0.key < $1.key }) {
                let part = key.split(separator: ":")
                guard part.count == 2, let v = value as? [String: Any], let on = truth(v["output"]) else { continue }
                if part[0] == "switch" { out.append(.init(id: "Switch.\(part[1])", name: "Switch \((Int(part[1]) ?? 0) + 1)", isOn: on)) }
                if part[0] == "light" { out.append(.init(id: "Light.\(part[1])", name: "Light \((Int(part[1]) ?? 0) + 1)", isOn: on, level: whole(v["brightness"]))) }
            }
        } else {
            for (i, r) in (s["relays"] as? [[String: Any]] ?? []).enumerated() { out.append(.init(id: "relay.\(i)", name: "Switch \(i + 1)", isOn: truth(r["ison"]) ?? false)) }
            for (i, l) in (s["lights"] as? [[String: Any]] ?? []).enumerated() {
                out.append(.init(id: "light.\(i)", name: "Light \(i + 1)", isOn: truth(l["ison"]) ?? false, level: whole(l["brightness"])))
            }
        }
        return GadgetState(switches: out, note: out.isEmpty ? "It has nothing to switch." : nil)
    }

    func perform(_ command: GadgetCommand) async throws {
        let id: String, on: Bool, level: Int?
        switch command {
        case .turn(let i, let o): id = i; on = o; level = nil
        case .level(let i, let v): id = i; on = true; level = v
        default: return
        }
        let part = id.split(separator: ".")
        guard part.count == 2 else { return }
        let bright = level.map { "&brightness=\($0)" } ?? ""
        _ = try await c.json("GET", isNew ? "/rpc/\(part[0]).Set?id=\(part[1])&on=\(on)\(bright)" : "/\(part[0])/\(part[1])?turn=\(on ? "on" : "off")\(bright)")
    }
}

@MainActor final class WLEDGadget: Gadget {
    let id = "wled", title: String
    private let c: LocalClient
    init(_ c: LocalClient, name: String?) { self.c = c; title = name ?? "WLED lights" }

    func refresh() async throws -> GadgetState {
        guard let s = try await c.json("GET", "/json/state") as? [String: Any] else { throw LocalTrouble.refused }
        return GadgetState(switches: [.init(id: "all", name: "Lights", isOn: truth(s["on"]) ?? false, level: whole(s["bri"]).map { percent($0, of: 255) })])
    }
    func perform(_ command: GadgetCommand) async throws {
        switch command {
        case .turn(_, let on): _ = try await c.json("POST", "/json/state", send: ["on": on])
        case .level(_, let v): _ = try await c.json("POST", "/json/state", send: ["on": true, "bri": max(1, v * 255 / 100)])
        default: break
        }
    }
}

/// Plugs and lights of many brands that run the open Tasmota software.
@MainActor final class TasmotaGadget: Gadget {
    let id = "tasmota", title = "Tasmota"
    private let c: LocalClient
    init(_ c: LocalClient) { self.c = c }

    func refresh() async throws -> GadgetState {
        guard let s = try await c.json("GET", "/cm?cmnd=State") as? [String: Any] else { throw LocalTrouble.refused }
        let names = s.keys.filter { $0 == "POWER" || ($0.hasPrefix("POWER") && Int($0.dropFirst(5)) != nil) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return GadgetState(switches: names.enumerated().map { i, n in
            .init(id: n, name: names.count == 1 ? "Power" : "Switch \(i + 1)", isOn: s[n] as? String == "ON", level: i == 0 ? whole(s["Dimmer"]) : nil)
        })
    }
    func perform(_ command: GadgetCommand) async throws {
        switch command {
        case .turn(let id, let on): _ = try await c.json("GET", "/cm?cmnd=\(id)%20\(on ? "On" : "Off")")
        case .level(_, let v): _ = try await c.json("GET", "/cm?cmnd=Dimmer%20\(v)")
        default: break
        }
    }
}

@MainActor final class ElgatoGadget: Gadget {
    let id = "elgato", title = "Elgato light"
    private let c: LocalClient
    private init(_ c: LocalClient) { self.c = c }
    static func make(_ c: LocalClient) async -> (any Gadget)? {
        let g = ElgatoGadget(c)
        return (try? await g.refresh()) == nil ? nil : g
    }
    func refresh() async throws -> GadgetState {
        guard let s = try await c.json("GET", "/elgato/lights", port: 9123) as? [String: Any], let l = (s["lights"] as? [[String: Any]])?.first else { throw LocalTrouble.refused }
        return GadgetState(switches: [.init(id: "0", name: "Light", isOn: whole(l["on"]) == 1, level: whole(l["brightness"]))])
    }
    func perform(_ command: GadgetCommand) async throws {
        var light: [String: Any] = [:]
        switch command {
        case .turn(_, let on): light["on"] = on ? 1 : 0
        case .level(_, let v): light["on"] = 1; light["brightness"] = v
        default: return
        }
        _ = try await c.json("PUT", "/elgato/lights", port: 9123, send: ["numberOfLights": 1, "lights": [light]])
    }
}

/// TP-Link Kasa plugs, switches and bulbs. Newer ones may only take commands from TP-Link's own app.
@MainActor final class KasaGadget: Gadget {
    let id = "kasa", title = "Kasa"
    private let c: LocalClient
    private var isBulb = false, main = ""
    private init(_ c: LocalClient) { self.c = c }
    static func make(_ c: LocalClient) async -> (any Gadget)? {
        let g = KasaGadget(c)
        return (try? await g.refresh()) == nil ? nil : g
    }

    private func ask(_ json: [String: Any]) async throws -> [String: Any] {
        let raw = try await c.exchange(KasaWire.encode(json), port: 9999) { data, _ in KasaWire.decode(data) == nil ? nil : data }
        guard let answer = KasaWire.decode(raw) else { throw LocalTrouble.refused }
        return answer
    }

    func refresh() async throws -> GadgetState {
        guard let i = (try await ask(["system": ["get_sysinfo": [String: Any]()]])["system"] as? [String: Any])?["get_sysinfo"] as? [String: Any] else { throw LocalTrouble.refused }
        let name = i["alias"] as? String ?? "Power"
        main = i["deviceId"] as? String ?? ""
        if let l = i["light_state"] as? [String: Any] {
            isBulb = true
            let level = whole(l["brightness"]) ?? whole((l["dft_on_state"] as? [String: Any])?["brightness"])
            return GadgetState(switches: [.init(id: "", name: name, isOn: whole(l["on_off"]) == 1, level: truth(i["is_dimmable"]) == true ? level : nil)])
        }
        if let kids = i["children"] as? [[String: Any]], !kids.isEmpty {
            return GadgetState(switches: kids.compactMap { k in
                (k["id"] as? String).map { .init(id: $0, name: k["alias"] as? String ?? "Socket", isOn: whole(k["state"]) == 1) }
            })
        }
        return GadgetState(switches: [.init(id: "", name: name, isOn: whole(i["relay_state"]) == 1, level: whole(i["brightness"]))])
    }

    func perform(_ command: GadgetCommand) async throws {
        let bulb = "smartlife.iot.smartbulb.lightingservice"
        switch command {
        case .turn(let id, let on):
            if isBulb { _ = try await ask([bulb: ["transition_light_state": ["on_off": on ? 1 : 0]]]); return }
            var m: [String: Any] = ["system": ["set_relay_state": ["state": on ? 1 : 0]]]
            // Power strips name their sockets either in full or by number.
            if !id.isEmpty { m["context"] = ["child_ids": [id.count > 4 ? id : main + id]] }
            _ = try await ask(m)
        case .level(_, let v):
            _ = try await ask(isBulb ? [bulb: ["transition_light_state": ["on_off": 1, "brightness": max(1, v), "ignore_default": 1]]]
                                     : ["smartlife.iot.dimmer": ["set_brightness": ["brightness": max(1, v)]]])
        default: break
        }
    }
}

@MainActor final class WemoGadget: Gadget {
    let id = "wemo", title: String
    private let c: LocalClient, service: UPnPDevice.Service
    init?(_ c: LocalClient, _ d: UPnPDevice) {
        guard let s = d.service("basicevent") else { return nil }
        self.c = c; service = s; title = d.name ?? "Wemo"
    }
    private func call(_ action: String, _ arguments: [(String, String)] = []) async throws -> XMLNode? {
        let m = UPnPDevice.call(action, on: service.type, arguments)
        let r = try await c.request("POST", service.path, port: service.port, headers: m.headers, body: m.body)
        guard r.isOK else { throw LocalTrouble.refused }
        return XMLNode.parse(r.body)
    }
    func refresh() async throws -> GadgetState {
        guard let v = try await call("GetBinaryState")?.value("BinaryState") else { throw LocalTrouble.refused }
        return GadgetState(switches: [.init(id: "0", name: title, isOn: v != "0")])
    }
    func perform(_ command: GadgetCommand) async throws {
        if case .turn(_, let on) = command { _ = try await call("SetBinaryState", [("BinaryState", on ? "1" : "0")]) }
    }
}

// MARK: - Routers

/// What a router tells any device on its network. Only reads.
@MainActor final class RouterGadget: Gadget {
    let id = "router", title = "Router"
    private let c: LocalClient, service: UPnPDevice.Service
    init?(_ c: LocalClient, _ d: UPnPDevice) {
        guard let s = d.service("WANIPConnection") ?? d.service("WANPPPConnection") else { return nil }
        self.c = c; service = s
    }
    private func call(_ action: String, _ arguments: [(String, String)] = []) async throws -> XMLNode? {
        let m = UPnPDevice.call(action, on: service.type, arguments)
        let r = try await c.request("POST", service.path, port: service.port, headers: m.headers, body: m.body)
        guard r.isOK else { throw LocalTrouble.refused }
        return XMLNode.parse(r.body)
    }
    func refresh() async throws -> GadgetState {
        var s = GadgetState()
        let status = try await call("GetStatusInfo")
        if let v = status?.value("NewConnectionStatus") { s.facts.append(.init(label: "Internet", value: v)) }
        if let up = status?.value("NewUptime").flatMap({ Double($0) }), up > 0 {
            s.facts.append(.init(label: "Online for", value: Duration.seconds(up).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2))))
        }
        if let ip = try? await call("GetExternalIPAddress")?.value("NewExternalIPAddress") { s.facts.append(.init(label: "Internet address", value: ip)) }
        for i in 0 ..< 20 {
            guard let m = try? await call("GetGenericPortMappingEntry", [("NewPortMappingIndex", "\(i)")]), let port = m.value("NewExternalPort"), let to = m.value("NewInternalClient") else { break }
            let what = m.value("NewPortMappingDescription").flatMap(BluetoothAdvert.cleanName).map { ", \($0)" } ?? ""
            s.facts.append(.init(label: "Open to the internet", value: "Port \(port) to \(to)\(what)"))
        }
        if !s.facts.contains(where: { $0.label == "Open to the internet" }) { s.note = "It lists no ports that devices opened to the internet. Ports you opened yourself may not show here." }
        return s
    }
    func perform(_ command: GadgetCommand) async throws {}
}

// MARK: - For one device page

@MainActor @Observable
final class GadgetBoard {
    enum Phase { case idle, looking, done }
    private(set) var phase = Phase.idle
    private(set) var gadgets: [any Gadget] = []
    private(set) var states: [String: GadgetState] = [:]
    private(set) var troubles: [String: String] = [:]
    private(set) var busy: Set<String> = []
    /// Devices the person said they may control. Asked again after the app was closed.
    @ObservationIgnored static var allowed: Set<String> = []

    func look(at ip: IPv4) async {
        guard phase != .looking else { return }
        close()
        phase = .looking
        let found = await GadgetFinder.find(ip, interface: AppModel.shared.monitor.interface)
        guard !Task.isCancelled else { found.forEach { $0.close() }; phase = .idle; return }
        gadgets = found
        await refresh()
        phase = .done
    }

    func refresh() async {
        for g in gadgets where !busy.contains(g.id) && !Task.isCancelled { await update(g) }
    }

    private func update(_ g: any Gadget) async {
        do {
            let s = try await g.refresh()
            if states[g.id] != s { states[g.id] = s }
            troubles[g.id] = nil
        } catch is CancellationError {
        } catch {
            troubles[g.id] = error.localizedDescription
        }
    }

    func perform(_ command: GadgetCommand, on g: any Gadget) async {
        guard busy.insert(g.id).inserted else { return }
        defer { busy.remove(g.id) }
        do {
            try await g.perform(command)
            // Buttons on a remote are pressed quickly one after another, and nothing shown depends on them.
            if case .key = command { troubles[g.id] = nil; return }
            try await Task.sleep(for: .milliseconds(400))
            await update(g)
        } catch is CancellationError {
        } catch {
            let text = error.localizedDescription
            await update(g)
            troubles[g.id] = text
        }
    }

    func close() {
        gadgets.forEach { $0.close() }
        gadgets = []; states = [:]; troubles = [:]
        phase = .idle
    }
}
