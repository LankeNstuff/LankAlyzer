import Foundation

public enum Classifier {
    /// Friendly names for Bonjour service types.
    public static let serviceNames: [String: String] = [
        "_airplay._tcp": "AirPlay", "_raop._tcp": "AirPlay audio", "_companion-link._tcp": "Apple device link",
        "_apple-mobdev2._tcp": "iPhone/iPad sync", "_homekit._tcp": "HomeKit", "_hap._tcp": "HomeKit accessory",
        "_hap._udp": "HomeKit accessory", "_matter._tcp": "Matter", "_matterc._udp": "Matter setup",
        "_meshcop._udp": "Thread border router", "_googlecast._tcp": "Google Cast", "_androidtvremote2._tcp": "Android TV",
        "_spotify-connect._tcp": "Spotify Connect", "_sonos._tcp": "Sonos", "_amzn-wplay._tcp": "Fire TV",
        "_hue._tcp": "Philips Hue", "_ipp._tcp": "Printing", "_ipps._tcp": "Secure printing", "_printer._tcp": "Printing",
        "_pdl-datastream._tcp": "Printing", "_scanner._tcp": "Scanning", "_uscan._tcp": "Scanning", "_smb._tcp": "File sharing",
        "_afpovertcp._tcp": "Apple file sharing", "_nfs._tcp": "NFS", "_adisk._tcp": "Time Machine", "_ssh._tcp": "SSH",
        "_sftp-ssh._tcp": "SFTP", "_rfb._tcp": "Screen sharing", "_http._tcp": "Web page", "_https._tcp": "Secure web page",
        "_workstation._tcp": "Workstation", "_home-assistant._tcp": "Home Assistant", "_esphomelib._tcp": "ESPHome",
        "_shelly._tcp": "Shelly", "_mqtt._tcp": "MQTT", "_plexmediasvr._tcp": "Plex", "_roku-rcp._tcp": "Roku",
        "_nvstream._tcp": "Game streaming", "_axis-video._tcp": "Axis camera", "_rtsp._tcp": "Video stream",
        "_device-info._tcp": "Device info",
    ]

    public static func portName(_ p: Int) -> String {
        [22: "SSH", 53: "DNS", 80: "Web", 139: "NetBIOS", 443: "Secure web", 445: "File sharing", 548: "Apple files",
         554: "Video stream", 631: "Printing", 1883: "MQTT", 3389: "Remote desktop", 5000: "AirPlay/web", 5900: "Screen sharing",
         7000: "AirPlay", 8008: "Google Cast", 8009: "Google Cast", 8060: "Roku", 8080: "Web (alt)", 8123: "Home Assistant",
         8443: "Secure web (alt)", 9100: "Printer", 32400: "Plex", 62078: "Apple mobile"][p] ?? "Port \(p)"
    }

    public static func kind(name: String?, hostname: String?, model: String?, vendor: String?, services: [String], ports: [Int], isGateway: Bool) -> DeviceKind {
        if isGateway { return .router }
        let text = [name, hostname, model].compactMap { $0?.lowercased() }.joined(separator: " ")
        let v = vendor?.lowercased() ?? ""
        let s = Set(services), p = Set(ports)
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        func svc(_ names: String...) -> Bool { names.contains { s.contains($0) } }
        func ven(_ names: String...) -> Bool { names.contains { v.contains($0) } }

        if has("iphone", "pixel", "galaxy-s", "android-", "oneplus") { return .phone }
        if has("ipad", "galaxy-tab") { return .tablet }
        if has("apple-watch", "applewatch", "watch") { return .watch }
        if has("macbook", "imac", "macmini", "mac-mini", "macstudio", "macpro", "desktop-", "laptop", "thinkpad") { return .computer }
        // Recent Macs are just "Mac15,3", and would otherwise count as a TV because they receive AirPlay.
        if model?.range(of: "^Mac[0-9]", options: .regularExpression) != nil { return .computer }
        if has("homepod", "sonos", "audioaccessory", "echo", "soundbar") || svc("_sonos._tcp") || ven("sonos", "bose") { return .speaker }
        if has("appletv", "apple-tv", "apple tv", "bravia", "roku", "chromecast", "firetv", "shield") || svc("_androidtvremote2._tcp", "_roku-rcp._tcp", "_amzn-wplay._tcp") { return .tv }
        if has("playstation", "ps4", "ps5", "xbox", "nintendo", "steamdeck") || ven("nintendo", "sony interactive") { return .console }
        if svc("_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp") || p.contains(9100) || has("printer", "laserjet", "officejet") { return .printer }
        if svc("_axis-video._tcp", "_rtsp._tcp") || p.contains(554) || has("camera", "doorbell") || ven("hikvision", "dahua", "reolink", "wyze") { return .camera }
        if svc("_adisk._tcp", "_nfs._tcp") || has("synology", "diskstation", "qnap", "truenas", "nas") && (svc("_smb._tcp") || p.contains(445)) || ven("synology", "qnap") { return .storage }
        if svc("_hap._tcp", "_hap._udp", "_matter._tcp", "_matterc._udp", "_hue._tcp", "_esphomelib._tcp", "_shelly._tcp", "_home-assistant._tcp", "_meshcop._udp") || ven("espressif", "tuya", "philips lighting", "signify", "shelly", "nest") { return .smartHome }
        if svc("_googlecast._tcp") || p.contains(8009) { return has("tv") ? .tv : .speaker }
        if p.contains(62078) || svc("_apple-mobdev2._tcp") { return .phone }
        if has("router", "gateway", "unifi", "eero", "deco", "orbi", "openwrt") || ven("ubiquiti", "eero") { return .router }
        if svc("_smb._tcp", "_afpovertcp._tcp", "_rfb._tcp", "_workstation._tcp") || !p.isDisjoint(with: [445, 139, 3389, 5900, 548]) { return .computer }
        if svc("_airplay._tcp") { return .tv }
        return .unknown
    }
}

/// Merges sightings from Bonjour, ping, TCP and DNS into one device per address.
public struct DeviceMerger: Sendable {
    public private(set) var devices: [IPv4: NetDevice] = [:]
    public let gateway: IPv4?
    public let selfIP: IPv4?

    public init(gateway: IPv4?, selfIP: IPv4?) { self.gateway = gateway; self.selfIP = selfIP }

    public mutating func update(ip: IPv4, source: DiscoverySource, name: String? = nil, hostname: String? = nil, model: String? = nil,
                                mac: MACAddress? = nil, services: [String] = [], openPorts: [Int] = [], latencyMs: Double? = nil, at date: Date = .now) {
        var d = devices[ip] ?? NetDevice(id: ip.description, ip: ip, isGateway: ip == gateway, isSelf: ip == selfIP, firstSeen: date, lastSeen: date)
        d.sources.insert(source)
        d.lastSeen = date
        if let n = name, !n.isEmpty, d.name == nil { d.name = n }
        if let h = hostname, !h.isEmpty, h != ip.description {
            // A .local name comes from the device itself, so it beats the router's DNS name.
            let own = h.hasSuffix(".local")
            if d.hostname == nil || (own && d.hostname?.hasSuffix(".local") == false) { d.hostname = h }
        }
        if let m = model, d.model == nil { d.model = m }
        if let m = mac { d.mac = m; d.vendor = VendorDB.shared.vendor(for: m) ?? d.vendor }
        d.services = Array(Set(d.services).union(services)).sorted()
        d.openPorts = Array(Set(d.openPorts).union(openPorts)).sorted()
        if let l = latencyMs { d.latencyMs = min(l, d.latencyMs ?? l) }
        d.kind = Classifier.kind(name: d.name, hostname: d.hostname, model: d.model, vendor: d.vendor,
                                 services: d.services, ports: d.openPorts, isGateway: d.isGateway)
        if d.isSelf && d.kind == .unknown { d.kind = .phone }
        devices[ip] = d
    }

    /// Router first, this phone second, then by address.
    public var sorted: [NetDevice] {
        devices.values.sorted {
            let a = ($0.isGateway ? 0 : $0.isSelf ? 1 : 2, $0.ip!), b = ($1.isGateway ? 0 : $1.isSelf ? 1 : 2, $1.ip!)
            return a < b
        }
    }
}
