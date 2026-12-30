import Foundation

/// What can be opened on a device in another app or in the browser.
public struct DeviceLink: Identifiable, Hashable, Sendable {
    public let title: String, text: String, symbol: String, address: String
    /// Shown inside LankAlyzer. The others open the app that handles them.
    public let isWebPage: Bool
    public var id: String { address }

    /// Best guess first. Always has at least one page to try, since many devices only answer when asked.
    public static func list(for d: NetDevice) -> [DeviceLink] {
        guard let ip = d.ip else { return [] }
        let ports = Set(d.openPorts), names = Set(d.services)
        var out: [DeviceLink] = []
        func page(_ title: String, _ text: String, _ address: String) {
            out.append(DeviceLink(title: title, text: text, symbol: "safari", address: address, isWebPage: true))
        }
        func app(_ title: String, _ text: String, _ symbol: String, _ address: String) {
            out.append(DeviceLink(title: title, text: text, symbol: symbol, address: address, isWebPage: false))
        }
        let what = d.isGateway ? "Router settings" : "Settings page"
        if ports.contains(8123) || names.contains("_home-assistant._tcp") { page("Home Assistant", "Its dashboard.", "http://\(ip):8123") }
        if ports.contains(32400) || names.contains("_plexmediasvr._tcp") { page("Plex", "Its library and settings.", "http://\(ip):32400/web") }
        if ports.contains(80) || names.contains("_http._tcp") { page(what, "The page built into this device.", "http://\(ip)") }
        if ports.contains(443) || names.contains("_https._tcp") {
            page(what + ", secure", "Safari may warn about its certificate. That's normal for home devices.", "https://\(ip)")
        }
        for p in [8080, 5000] where ports.contains(p) { page("Page on port \(p)", "Another page this device offers.", "http://\(ip):\(p)") }
        if ports.contains(8443) { page("Page on port 8443", "Another page this device offers.", "https://\(ip):8443") }
        if ports.contains(631), !ports.contains(80) { page("Printer page", "The page built into this printer.", "http://\(ip):631") }
        if out.isEmpty { page("Try its settings page", "None was found yet, but many devices have one.", "http://\(ip)") }

        if ports.contains(5900) || names.contains("_rfb._tcp") { app("Screen sharing", "Needs a VNC app.", "display", "vnc://\(ip)") }
        if ports.contains(3389) { app("Remote desktop", "Needs Microsoft's Windows app.", "desktopcomputer", "rdp://full%20address=s:\(ip):3389") }
        if ports.contains(22) || names.contains("_ssh._tcp") { app("Command line", "Needs an SSH app.", "terminal", "ssh://\(ip)") }
        if ports.contains(554) || names.contains("_rtsp._tcp") { app("Camera video", "Needs a player such as VLC, and usually the camera's password.", "video", "rtsp://\(ip)") }
        if ports.contains(445) || names.contains("_smb._tcp") { app("Shared files", "Copies the address. In the Files app, choose Connect to Server and paste it.", "folder", "smb://\(ip)") }
        return out
    }
}

/// What an open port can mean for the owner. Only ports worth a second look.
public enum PortNotes {
    public static func note(_ port: Int) -> String? {
        switch port {
        case 22: return "Command line access. Fine if you turned it on. Use a strong password."
        case 80, 8080: return "A page without encryption. Don't reuse an important password there."
        case 139, 445: return "Shared files. Check which folders are shared and with whom."
        case 554: return "Camera video. Make sure it has its own password."
        case 1883: return "Smart home messages without encryption. It should ask for a login."
        case 3389: return "Remote desktop. Turn it off if nobody uses it."
        case 5900: return "Screen sharing. Turn it off if nobody uses it."
        case 9100: return "Printing without a login, so anyone on this Wi-Fi can print."
        default: return nil
        }
    }
}

/// How often a device was there in past scans of one network.
public struct DevicePast: Sendable {
    public let seen: Int, scans: Int
    public let first: Date?, last: Date?

    /// Devices that show nothing but an address can't be told apart over time, so they get none.
    public init?(_ d: NetDevice, history: [ScanRecord], networkKey: String) {
        let keys = Set(KnownDevices.identity(d).matching)
        guard !keys.isEmpty else { return nil }
        let past = history.filter { $0.networkKey == networkKey && !$0.isDemo && !$0.devices.isEmpty }
        let dates = past.filter { r in r.devices.contains { !keys.isDisjoint(with: KnownDevices.identity($0).stored) } }.map(\.date)
        scans = past.count
        seen = dates.count
        first = dates.min()
        last = dates.max()
    }
}
