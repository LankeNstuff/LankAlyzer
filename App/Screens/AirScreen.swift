import SwiftUI
import LankCore

// MARK: - Shared pieces for the nearby-network screens

enum AirText {
    static func count(_ n: Int, _ noun: String) -> String { "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")" }

    static func security(_ ap: AccessPoint) -> String {
        switch ap.security {
        case .open: return "Open, no password"
        case .wep: return "WEP, unsafe"
        case .wpa: return "WPA, outdated"
        case .unknown: return "Security unknown"
        default: return ap.security.label
        }
    }

    static func sensor(_ state: SensorState) -> String {
        switch state {
        case .off: return "Not connected"
        case .bluetoothUnavailable(let why): return why
        case .searching: return "Looking for a sensor nearby"
        case .connecting: return "Connecting"
        case .connected(let name): return "Connected to \(name)"
        case .demo: return "Demo running, no sensor in use"
        }
    }

    static func maker(_ d: NetDevice) -> String {
        if let v = d.vendor, !v.isEmpty { return v }
        return d.mac?.isRandomized == true ? "Private address" : "Unknown maker"
    }
}

/// Remembers the signal each item was last sorted by, and only lets it move after a real change.
/// Radio levels wobble by a few dB all the time, which would otherwise keep lists reshuffling.
struct SignalMemory<ID: Hashable> {
    private(set) var levels: [ID: Int] = [:]
    mutating func update(_ now: [(id: ID, rssi: Int)], exact: Bool) {
        var next: [ID: Int] = [:]
        for item in now {
            if !exact, let old = levels[item.id], abs(old - item.rssi) < 7 { next[item.id] = old } else { next[item.id] = item.rssi }
        }
        levels = next
    }
}

/// The one sky-blue panel on a screen.
struct SkyBanner<Content: View>: View {
    let seed: Int
    let active: Bool
    var minHeight: CGFloat = 120
    @ViewBuilder var content: Content
    var body: some View {
        ZStack(alignment: .bottomLeading) { Color.clear; content.padding(14) }
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .bottomLeading)
            .background { WireArt(seed: seed, active: active).accessibilityHidden(true) }
            .background(Ink.skyGradient)
            .clipped()
    }
}

/// White words on a black slab, readable over the sky panel.
struct SlabLabel: View {
    let text: String
    var size: CGFloat = 26
    var body: some View {
        Text(text).font(.display(size)).tracking(-size * 0.04).foregroundStyle(Ink.onInk)
            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(SlabShape(notch: 10).fill(Ink.ink))
    }
}

/// Security in words; weak kinds get a warning icon and colour.
struct SecurityLabel: View {
    let ap: AccessPoint
    var body: some View {
        let weak = ap.security.isWeak
        Label(AirText.security(ap), systemImage: weak ? "exclamationmark.triangle.fill" : ap.security == .unknown ? "questionmark.circle" : "lock.fill")
            .font(weak ? .smallBold : .small)
            .foregroundStyle(weak ? Ink.alert : Ink.soft)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Ink.faint).frame(height: 1).accessibilityHidden(true) }
}

// MARK: - Filters

private enum AirSort: String, CaseIterable, Identifiable {
    case signal = "Signal", name = "Name", channel = "Channel", clients = "Clients"
    var id: String { rawValue }

    func precedes(_ a: AccessPoint, _ b: AccessPoint, levels: [MACAddress: Int]) -> Bool {
        let la = levels[a.bssid] ?? a.rssi, lb = levels[b.bssid] ?? b.rssi
        switch self {
        case .signal:
            if la != lb { return la > lb }
        case .name:
            // Networks without a name go last.
            if (a.ssid == nil) != (b.ssid == nil) { return a.ssid != nil }
            let order = a.displayName.localizedStandardCompare(b.displayName)
            if order != .orderedSame { return order == .orderedAscending }
        case .channel:
            let ca = a.band.centerMHz(channel: a.channel), cb = b.band.centerMHz(channel: b.channel)
            if ca != cb { return ca < cb }
        case .clients:
            if a.clients.count != b.clients.count { return a.clients.count > b.clients.count }
            if la != lb { return la > lb }
        }
        return a.bssid < b.bssid
    }
}

private struct AirFilter: Equatable {
    var band: Band?
    var hiddenOnly = false
    var search = ""

    var isActive: Bool { band != nil || hiddenOnly || !query.isEmpty }
    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    func includes(_ ap: AccessPoint) -> Bool {
        if let band, ap.band != band { return false }
        if hiddenOnly && !ap.isHidden { return false }
        let q = query
        if q.isEmpty { return true }
        return ap.displayName.localizedStandardContains(q)
            || ap.bssid.description.localizedStandardContains(q)
            || (ap.vendor?.localizedStandardContains(q) ?? false)
    }
}

private enum AirTab: Hashable { case networks, channels }
private enum AirKind: Hashable { case wifi, bluetooth }

// MARK: - Screen

struct AirScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kind = AirKind.wifi
    @State private var tab = AirTab.networks
    @State private var filter = AirFilter()
    @State private var sort = AirSort.signal
    @State private var pickedBand: Band?
    @State private var open: MACAddress?
    @State private var scrolling = false

    var body: some View {
        Page(title: "air.", seed: 21, accessory: { demoTag }, content: { content })
            .safeAreaInset(edge: .bottom, spacing: 0) { if kind == .bluetooth { BluetoothControls() } }
            .onScrollPhaseChange { _, phase in scrolling = phase != .idle }
            .scrollDismissesKeyboard(.immediately)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $open) { NetworkDetail(bssid: $0) }
            .onAppear {
                // Back at the list, so listen to everything again.
                if open == nil, model.focusedBSSID != nil { model.focus(on: nil) }
            }
    }

    @ViewBuilder private var demoTag: some View {
        if model.isDemo, kind == .wifi { Tag("Demo") }
    }

    @ViewBuilder private var content: some View {
        SlabPicker(options: [(AirKind.wifi, "Wi-Fi"), (AirKind.bluetooth, "Bluetooth")], selection: $kind)
        switch kind {
        case .wifi: if model.accessPoints.isEmpty { AirEmpty() } else { results }
        case .bluetooth: BluetoothPane()
        }
    }

    @ViewBuilder private var results: some View {
        AirSummary(active: isListening && !reduceMotion)
        if case .imported(let date) = model.airSource {
            ImportedNote(date: date)
        } else if !isListening {
            Label("The sensor isn't connected. These are the last results.", systemImage: "antenna.radiowaves.left.and.right.slash")
                .font(.small).foregroundStyle(Ink.soft)
        }
        SlabPicker(options: [(AirTab.networks, "Networks"), (AirTab.channels, "Channels")], selection: $tab)
        switch tab {
        case .networks:
            NetworkList(filter: $filter, sort: $sort, scrolling: scrolling) { open = $0 }
        case .channels:
            channels
        }
        AirActions()
    }

    @ViewBuilder private var channels: some View {
        let band = Binding<Band>(get: { chartBand }, set: { pickedBand = $0 })
        SlabPicker(options: Band.allCases.map { ($0, $0.rawValue) }, selection: band)
        ChannelChart(band: chartBand, accessPoints: model.accessPoints, joined: model.currentReading?.bssid ?? model.link?.systemBSSID)
    }

    /// The band the user picked, else the first one with anything on it.
    private var chartBand: Band {
        pickedBand ?? Band.allCases.first { b in model.accessPoints.contains { $0.band == b } } ?? .ghz24
    }

    private var isListening: Bool {
        switch model.sensor {
        case .connected, .demo: return true
        default: return false
        }
    }
}

// MARK: - Nothing heard yet

private struct AirEmpty: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SkyBanner(seed: 21, active: isBusy && !reduceMotion, minHeight: 210) { EmptyView() }
        note
        if let line = joinedLine {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your network").font(.head).foregroundStyle(Ink.ink)
                Text(line).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
    }

    @ViewBuilder private var note: some View {
        switch model.sensor {
        case .off:
            EmptyNote(title: "Scan with just this iPhone", message: "Lists networks you haven't joined, including hidden ones, using Apple's own scanner. No password needed.") {
                NavigationLink { NearbyScanGuide() } label: { Text("Show me how") }.buttonStyle(SlabButtonStyle()).padding(.top, 6)
                PasteScan()
            }
            EmptyNote(title: "Go further with a sensor", message: explanation) { startButtons(connect: "Connect a sensor") }
        case .bluetoothUnavailable(let why):
            EmptyNote(title: "Bluetooth isn't available", message: why) { startButtons(connect: "Try again") }
        case .searching:
            EmptyNote(title: "Looking for a sensor", message: "Keep the sensor powered on and close to this iPhone.") { waiting(cancel: "Stop looking") }
        case .connecting:
            EmptyNote(title: "Connecting", message: "A sensor was found. Results will appear here shortly.") { waiting(cancel: "Cancel") }
        case .connected(let name):
            EmptyNote(title: "Listening", message: "\(name) is connected. Networks appear here as they are heard.") { waiting(cancel: "Disconnect") }
        case .demo:
            EmptyNote(title: "Starting the demo", message: "Made-up networks will appear here in a moment.") { ProgressView() }
        }
    }

    private var explanation: String {
        "A small Wi-Fi sensor can also show who is connected to each network, and update by itself. The software for that sensor hasn't been made yet, so for now the demo shows how it will work."
    }

    private func startButtons(connect: String) -> some View {
        VStack(spacing: 10) {
            Button { model.connectSensor() } label: { Text(connect).frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
            Button { model.setDemo(true) } label: { Text("Try the demo").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
        }
        .padding(.top, 6)
    }

    private func waiting(cancel: String) -> some View {
        HStack(spacing: 14) {
            Button(cancel) { model.disconnectSensor() }.buttonStyle(LineButtonStyle())
            ProgressView().accessibilityLabel("Working")
        }
        .padding(.top, 6)
    }

    private var isBusy: Bool {
        switch model.sensor {
        case .off, .bluetoothUnavailable: return false
        default: return true
        }
    }

    private var joinedLine: String? {
        guard let r = model.currentReading, let ch = r.channel else { return nil }
        let band = (r.band ?? Band(channel: ch)).rawValue
        return "\(model.networkName) is on channel \(ch) in the \(band) band, from the reading at \(r.date.formatted(date: .omitted, time: .shortened))."
    }
}

// MARK: - Summary and actions

/// Where pasted results came from, with ways to refresh or drop them.
private struct ImportedNote: View {
    @Environment(AppModel.self) private var model
    let date: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("From AirPort Utility, added \(date.formatted(date: .abbreviated, time: .shortened)). It doesn't update by itself.", systemImage: "doc.on.clipboard")
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            PasteScan()
            HStack(spacing: 10) {
                NavigationLink { NearbyScanGuide() } label: { Text("How to scan") }.buttonStyle(LineButtonStyle())
                Button("Clear") { model.clearImportedAirScan() }.buttonStyle(LineButtonStyle())
            }
        }
        .card()
    }
}

private struct AirSummary: View {
    @Environment(AppModel.self) private var model
    let active: Bool

    var body: some View {
        let aps = model.accessPoints
        VStack(spacing: 0) {
            SkyBanner(seed: 21, active: active, minHeight: 110) { EmptyView() }
            HStack(alignment: .top, spacing: 12) {
                Stat(label: "Networks", value: aps.count.formatted())
                Stat(label: "Hidden", value: aps.filter(\.isHidden).count.formatted())
                if case .imported = model.airSource {} else {
                    Stat(label: "Clients", value: aps.reduce(0) { $0 + $1.clients.count }.formatted())
                }
            }
            .padding(16)
        }
        .background(Ink.sheet)
        .overlay(CornerFrame())
    }
}

private struct AirActions: View {
    @Environment(AppModel.self) private var model
    @State private var savedCount = 0
    @State private var justSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.saveAirScan()
                savedCount += 1
                justSaved = true
            } label: {
                Label(justSaved ? "Saved to the log" : "Save to log", systemImage: justSaved ? "checkmark" : "square.and.arrow.down")
            }
            .buttonStyle(SlabButtonStyle())
            if model.isDemo {
                Button { model.setDemo(false) } label: { Text("Leave the demo").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
                Text("These networks and clients are made up.").font(.small).foregroundStyle(Ink.soft)
            }
        }
        .sensoryFeedback(.success, trigger: savedCount)
        .task(id: savedCount) {
            guard savedCount > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { justSaved = false }
        }
    }
}

// MARK: - List

private struct NetworkList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var filter: AirFilter
    @Binding var sort: AirSort
    let scrolling: Bool
    let onOpen: (MACAddress) -> Void

    @State private var order: [MACAddress] = []
    @State private var memory = SignalMemory<MACAddress>()

    var body: some View {
        let shown = visible
        VStack(alignment: .leading, spacing: 12) {
            SlabPicker(options: bandOptions, selection: $filter.band)
            SearchBox(text: $filter.search)
            controls
            SectionTitle("Networks", trailing: filter.isActive ? "\(shown.count) of \(model.accessPoints.count)" : nil)
            if shown.isEmpty { nothing } else { rows(shown) }
        }
        .onAppear { resort(exact: true) }
        .onChange(of: sort) { resort(exact: true) }
        .task {
            // Settle the order every few seconds, never mid-scroll.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled && !isScrollingNow { resort(exact: false) }
            }
        }
        .onChange(of: scrolling, initial: true) { _, now in isScrollingNow = now }
    }

    // A task keeps the values it started with, so it reads this state rather than the `scrolling` parameter.
    @State private var isScrollingNow = false

    private var bandOptions: [(Band?, String)] { [(nil, "All"), (.ghz24, "2.4"), (.ghz5, "5"), (.ghz6, "6 GHz")] }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { sortMenu; hiddenToggle; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 10) { sortMenu; hiddenToggle }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $sort) {
                ForEach(AirSort.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Label("Sort by \(sort.rawValue.lowercased())", systemImage: "arrow.up.arrow.down").lineLimit(1)
                .font(.bodyBold).foregroundStyle(Ink.ink).padding(.horizontal, 14).frame(minHeight: 46)
                .background(Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
        }
    }

    private var hiddenToggle: some View {
        Toggle(isOn: $filter.hiddenOnly) { Label("Hidden only", systemImage: "eye.slash").lineLimit(1) }
            .toggleStyle(SlabToggleStyle())
    }

    private var nothing: some View {
        EmptyNote(title: "No matches", message: "None of the networks heard so far fit these filters.") {
            Button("Clear filters") { filter = AirFilter() }.buttonStyle(LineButtonStyle())
        }
    }

    private var isImported: Bool { if case .imported = model.airSource { return true } else { return false } }

    private func rows(_ aps: [AccessPoint]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(aps) { ap in
                Button { onOpen(ap.bssid) } label: { NetworkRow(ap: ap, isImported: isImported) }
                    .buttonStyle(.plain).accessibilityHint("Shows details")
                if ap.id != aps.last?.id { Hairline().padding(.horizontal, 16) }
            }
        }
        .background(Ink.sheet)
        .overlay(CornerFrame())
    }

    /// Settled order first, newcomers at the end until the next re-sort.
    private var visible: [AccessPoint] {
        let byID = Dictionary(model.accessPoints.map { ($0.bssid, $0) }, uniquingKeysWith: { a, _ in a })
        let placed = Set(order)
        let all = order.compactMap { byID[$0] } + model.accessPoints.filter { !placed.contains($0.bssid) }
        return all.filter(filter.includes)
    }

    private func resort(exact: Bool) {
        let aps = model.accessPoints
        memory.update(aps.map { (id: $0.bssid, rssi: $0.rssi) }, exact: exact)
        let levels = memory.levels, key = sort
        let next = aps.sorted { key.precedes($0, $1, levels: levels) }.map(\.bssid)
        guard next != order else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { order = next }
    }
}

private struct SlabToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label.font(.bodyBold).foregroundStyle(configuration.isOn ? Ink.onInk : Ink.ink)
                .padding(.horizontal, 14).frame(minHeight: 46)
                .background(configuration.isOn ? Ink.ink : Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct SearchBox: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.soft).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text("Name, address or maker").foregroundStyle(Ink.soft))
                .font(.bodyText).foregroundStyle(Ink.ink).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                .accessibilityLabel("Search networks")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark").foregroundStyle(Ink.ink).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14).padding(.trailing, text.isEmpty ? 14 : 0)
        .frame(minHeight: 46).background(Ink.sheet).overlay(CornerFrame())
    }
}

private struct NetworkRow: View {
    let ap: AccessPoint
    /// AirPort Utility reports neither security nor clients, so those rows show the maker and signal instead.
    var isImported = false
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(ap.displayName).font(.head).foregroundStyle(Ink.ink).lineLimit(2).multilineTextAlignment(.leading)
                    if ap.isHidden { Tag("Hidden", filled: false) }
                }
                Text("\(ap.band.rawValue), channel \(ap.channel)").font(.small).foregroundStyle(Ink.soft)
                if isImported { Text(ap.vendor ?? "Unknown maker").font(.small).foregroundStyle(Ink.soft) } else { SecurityLabel(ap: ap) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 7) {
                SignalBars(rssi: ap.rssi)
                Text(isImported ? "\(ap.rssi) dBm" : AirText.count(ap.clients.count, "client")).font(.small).foregroundStyle(Ink.ink).monospacedDigit()
            }
            Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
