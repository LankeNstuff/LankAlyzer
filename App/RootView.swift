import SwiftUI

enum AppTab: String, CaseIterable {
    case scan, air, live, log, setup
    var symbol: String {
        switch self {
        case .scan: return "dot.radiowaves.left.and.right"
        case .air: return "wifi"
        case .live: return "waveform.path.ecg"
        case .log: return "list.bullet.rectangle"
        case .setup: return "slider.horizontal.3"
        }
    }
}

struct RootView: View {
    @State private var tab: AppTab

    @AppStorage(Appearance.key) private var appearance = Appearance.system

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // "-tab air" opens a given screen; used for automated screenshots.
        let t = UserDefaults.standard.string(forKey: "tab").flatMap(AppTab.init(rawValue:)) ?? .scan
        _tab = State(initialValue: t)
    }

    var body: some View {
        // The strip sits below the TabView rather than in a safe area inset, which NavigationStacks inside a TabView do not all honour.
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                ForEach(AppTab.allCases, id: \.self) { t in
                    NavigationStack { screen(t) }.toolbar(.hidden, for: .tabBar).tag(t)
                }
            }
            TabStrip(tab: $tab)
        }
        .overlay(alignment: .top) { BluetoothNotices() }
        // Favourites can be watched for from every screen, not only the Bluetooth one.
        .onChange(of: scenePhase, initial: true) { _, phase in BluetoothModel.shared.setSceneActive(phase == .active) }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .tint(Ink.cobalt).preferredColorScheme(appearance.scheme)
    }

    @ViewBuilder private func screen(_ t: AppTab) -> some View {
        switch t {
        case .scan: ScanScreen()
        case .air: AirScreen()
        case .live: LiveScreen()
        case .log: LogScreen()
        case .setup: SettingsScreen()
        }
    }
}

private struct TabStrip: View {
    @Binding var tab: AppTab
    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.symbol).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                        Text(t.rawValue).font(.smallBold)
                    }
                    .foregroundStyle(tab == t ? Ink.onInk : Ink.ink)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background { if tab == t { SlabShape(notch: 10).fill(Ink.ink) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.rawValue.capitalized)
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 12).padding(.top, 6)
        .background(alignment: .top) { Ink.sheet.ignoresSafeArea().overlay(alignment: .top) { Rectangle().fill(Ink.ink).frame(height: 1) } }
    }
}
