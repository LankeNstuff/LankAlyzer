import Foundation
import LankCore

/// Everything the app keeps between launches. Stays on this iPhone.
final class Store {
    struct Networks: Codable, Sendable, Equatable {
        /// Names the person chose, by address-based network key.
        var names: [String: String] = [:]
        /// The Wi-Fi name last known for an address-based key, so a network keeps its known devices when no reading is at hand.
        var ssids: [String: String] = [:]
        /// Networks that have had an active scan.
        var activelyScanned: Set<String> = []
    }
    /// Networks read from text shared by Apple's AirPort Utility.
    struct AirImport: Codable, Sendable { var date: Date, accessPoints: [AccessPoint] }
    struct Contents: Sendable {
        var history: [ScanRecord], known: KnownDevices, labels: DeviceBook, networks: Networks, readings: [WiFiReading], airImport: AirImport?
    }

    private let files = JSONFileStore(directory: URL.applicationSupportDirectory.appendingPathComponent("LankAlyzer"))

    func load() async -> Contents {
        Contents(history: await files.load([ScanRecord].self, named: "history") ?? [],
                 known: await files.load(KnownDevices.self, named: "known-devices") ?? KnownDevices(),
                 labels: await files.load(DeviceBook.self, named: "device-labels") ?? DeviceBook(),
                 networks: await files.load(Networks.self, named: "networks") ?? Networks(),
                 readings: await files.load([WiFiReading].self, named: "readings") ?? [],
                 airImport: await files.load([AirImport].self, named: "air-import")?.first)
    }

    func save(_ history: [ScanRecord]) { files.save(history, named: "history") }
    func save(_ known: KnownDevices) { files.save(known, named: "known-devices") }
    func save(_ labels: DeviceBook) { files.save(labels, named: "device-labels") }
    func save(_ networks: Networks) { files.save(networks, named: "networks") }
    func save(_ readings: [WiFiReading]) { files.save(readings, named: "readings") }
    func save(_ airImport: AirImport?) { files.save(airImport.map { [$0] } ?? [], named: "air-import") }
    func flush() async { await files.flush() }
}

enum Preferences {
    private static var defaults: UserDefaults { .standard }
    static var mode: ScanMode {
        get { defaults.string(forKey: "mode").flatMap { ScanMode(rawValue: $0) } ?? .passive }
        set { defaults.set(newValue.rawValue, forKey: "mode") }
    }
    static var latency: Bool {
        get { defaults.bool(forKey: "latency") }
        set { defaults.set(newValue, forKey: "latency") }
    }
    static var alerts: Bool {
        get { defaults.bool(forKey: "alerts") }
        set { defaults.set(newValue, forKey: "alerts") }
    }
}
