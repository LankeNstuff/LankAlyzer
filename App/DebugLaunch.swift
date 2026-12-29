#if DEBUG
import SwiftUI
import LankCore

/// Launch arguments for automated screenshots. Not part of release builds.
///   -import <text>    stands in for pasting a scan
///   -show <page>      opens one page directly
enum DebugLaunch {
    static func value(_ flag: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        return a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }
}

struct DebugPage: View {
    let name: String
    @Environment(AppModel.self) private var model
    var body: some View {
        NavigationStack {
            switch name {
            case "device": if let d = model.devices.first(where: { !$0.services.isEmpty && !$0.isGateway && !$0.isSelf }) { DeviceDetail(device: d) }
            case "network": if let a = model.accessPoints.first(where: \.isHidden) { NetworkDetail(bssid: a.bssid) }
            case "nearby": NearbyScanGuide()
            case "shortcut": ShortcutGuide()
            default:
                Page(title: "channels.") {
                    ForEach(Band.allCases, id: \.self) { ChannelChart(band: $0, accessPoints: model.accessPoints, joined: model.currentReading?.bssid) }
                }
            }
        }
    }
}
#endif
