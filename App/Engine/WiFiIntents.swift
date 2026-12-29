import AppIntents
import Foundation
import LankCore

/// Receives the details Apple's Shortcuts app can read about the joined network. There is no ready-made App Shortcut,
/// because this action is useless without the values another action hands to it.
struct LogWiFiReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Wi-Fi Reading"
    static let description = IntentDescription("Saves details of the Wi-Fi network you have joined in LankAlyzer. Use it after the Get Network Details action.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Network Name") var networkName: String?
    @Parameter(title: "BSSID") var bssid: String?
    @Parameter(title: "RSSI") var rssi: String?
    @Parameter(title: "Noise") var noise: String?
    @Parameter(title: "Channel") var channel: String?
    @Parameter(title: "TX Rate") var txRate: String?
    @Parameter(title: "RX Rate") var rxRate: String?
    @Parameter(title: "Wi-Fi Standard") var standard: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        let reading = ReadingParser.make(ssid: networkName, bssid: bssid, rssi: rssi, noise: noise, channel: channel,
                                         tx: txRate, rx: rxRate, standard: standard)
        guard !reading.isEmpty else { throw ReadingProblem.empty }
        guard await AppModel.shared.record(reading) else { throw ReadingProblem.noWiFi }
        return .result()
    }
}

enum ReadingProblem: Error, CustomLocalizedStringResourceConvertible {
    case empty, noWiFi
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .empty: return "No Wi-Fi details were passed to LankAlyzer. Fill in at least one field."
        case .noWiFi: return "This iPhone is not on Wi-Fi."
        }
    }
}
