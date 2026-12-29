import SwiftUI
import LankCore

// INTERFACE. Screens rely on exactly these names; the engine supplies the behaviour.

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

enum LocalNetworkAccess: Equatable, Sendable { case unknown, allowed, probablyDenied }

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()
    // Link
    private(set) var link: LinkInfo?                    // nil when not on Wi-Fi
    private(set) var localNetworkAccess: LocalNetworkAccess = .unknown
    /// Latest Shortcuts reading that belongs to the joined network and is under 12 h old.
    var currentReading: WiFiReading? { nil }
    /// Best available name: Shortcuts, system, a name the user gave it, else "This network".
    var networkName: String { "This network" }
    func renameNetwork(_ name: String) {}

    // Scan of the joined network
    var mode: ScanMode = .passive                       // persisted
    private(set) var progress: ScanProgress?            // nil when idle
    var isScanning: Bool { progress != nil }
    private(set) var devices: [NetDevice] = []          // live during a scan
    private(set) var lastScan: ScanRecord?
    private(set) var scanError: String?
    func startScan() {}
    func cancelScan() {}
    /// Active: contacts one device again to check ports and latency.
    func inspect(_ device: NetDevice) async {}
    private(set) var inspectingID: String?

    // Nearby networks (sensor or demo)
    private(set) var accessPoints: [AccessPoint] = []
    private(set) var sensor: SensorState = .off
    private(set) var sensorBattery: Int?
    private(set) var sensorFirmware: String?
    var isDemo: Bool { sensor == .demo }
    func connectSensor() {}
    func disconnectSensor() {}
    /// Listens to one network only, to collect its clients faster. nil returns to scanning everything.
    func focus(on ap: AccessPoint?) {}
    private(set) var focusedBSSID: MACAddress?
    func setDemo(_ on: Bool) {}
    func saveAirScan() {}                               // stores accessPoints as a ScanRecord

    // Live graphs. Run only while the Live screen is visible.
    private(set) var readings: [WiFiReading] = []       // oldest first, capped at 600
    private(set) var traffic: [TrafficSample] = []      // 1 Hz, capped at 120; reads iOS counters, sends nothing
    private(set) var latency: [LatencySample] = []      // 1 Hz, capped at 120; active, pings the router
    var latencyEnabled = false                          // persisted
    func startLive() {}
    func stopLive() {}
    func ingest(_ reading: WiFiReading) {}
    func ingest(url: URL) {}
    func runShortcut() {}                               // opens shortcuts://run-shortcut?name=LankAlyzer

    // History
    private(set) var history: [ScanRecord] = []         // newest first, capped at 200, persisted
    func delete(_ record: ScanRecord) {}
    func deleteAllHistory() {}
    /// Writes a temp file for the share sheet.
    func exportCSV(_ record: ScanRecord) -> URL? { nil }
    func exportJSON(_ records: [ScanRecord]) -> URL? { nil }

    // Alerts
    var alertsEnabled = false                           // persisted; asks for permission when switched on
    func forgetKnownDevices() {}

    /// Called once from the app entry point.
    func start() {}
}
