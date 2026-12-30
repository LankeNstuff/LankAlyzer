import SwiftUI
import UIKit
import LankCore

extension BluetoothDevice {
    /// Maker and likely kind, as far as the device says.
    var summary: String {
        let parts = [advert.maker, advert.kind?.label].compactMap { $0 }
        return parts.isEmpty ? "Unknown maker" : parts.joined(separator: ", ")
    }

    var symbol: String {
        switch advert.kind {
        case .smartTag, .tile: return "tag.fill"
        case .heartRate: return "heart.fill"
        case .cycling: return "bicycle"
        case .input: return "keyboard"
        case .environment: return "thermometer.medium"
        case .beacon: return "dot.radiowaves.left.and.right"
        case .fastPair: return "link"
        case .googleServices, nil: return "wave.3.right"
        }
    }
}

/// Bluetooth half of the air screen. Sits inside that screen's scrolling page.
struct BluetoothPane: View {
    private let model = BluetoothModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open: BluetoothDevice?
    @State private var showsCompanions = false
    // Kept here so they survive Stop and Start.
    @State private var filter = BluetoothFilter()
    @State private var sort = BluetoothSort.signal

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if model.state == .scanning {
                BluetoothSummary(devices: model.devices, active: !reduceMotion && !model.isPaused)
                if !model.favourites.isEmpty { BluetoothFavourites { open = $0 } }
                BluetoothCompanionsLink { showsCompanions = true }
                if model.devices.isEmpty {
                    if model.isPaused {
                        EmptyNote(title: "Paused", message: "Nothing was heard before you paused. Tap Resume to keep listening.")
                    } else {
                        EmptyNote(title: "Listening", message: "Devices appear here as they are heard.") { ProgressView().accessibilityLabel("Working") }
                    }
                } else {
                    BluetoothList(devices: model.devices, isPaused: model.isPaused, filter: $filter, sort: $sort) { open = $0 }
                }
            } else {
                SkyBanner(seed: 27, active: model.state == .starting && !reduceMotion, minHeight: 210) { EmptyView() }
                BluetoothStateNote(state: model.state)
                if !model.favourites.isEmpty { BluetoothFavourites { open = $0 } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .navigationDestination(isPresented: $showsCompanions) { BluetoothCompanions() }
        .navigationDestination(item: $open) { BluetoothDetail(device: $0) }
        .task { model.load() }
        .onAppear { model.show("list", sceneActive: scenePhase == .active) }
        .onDisappear { model.hide("list") }
        .onChange(of: scenePhase) { _, phase in model.setSceneActive(phase == .active) }
    }
}

/// Pause and Stop, fixed to the bottom of the air screen so a growing list never moves them.
struct BluetoothControls: View {
    private let model = BluetoothModel.shared

    var body: some View {
        if model.state == .scanning {
            HStack(spacing: 10) {
                Button { model.setPaused(!model.isPaused) } label: {
                    Label(model.isPaused ? "Resume" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill").lineLimit(1)
                }
                .buttonStyle(SlabButtonStyle())
                .accessibilityHint(model.isPaused ? "Lets the list update again" : "Keeps the list as it is")
                Button { model.stop() } label: {
                    Label("Stop", systemImage: "stop.fill").lineLimit(1).frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(LineButtonStyle())
                .accessibilityHint("Stops listening and clears the list")
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Ink.paper)
            .overlay(alignment: .top) { Rectangle().fill(Ink.hair).frame(height: 1).accessibilityHidden(true) }
        }
    }
}

/// Why nothing is being heard, and what to do about it.
struct BluetoothStateNote: View {
    let state: BluetoothState
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch state {
        case .off:
            EmptyNote(title: "Bluetooth devices nearby", message: "Lists Bluetooth devices nearby. Nothing is connected to unless you choose it. Many don't share a name, and iOS replaces their addresses with made-up ones.") {
                Button("Start") { BluetoothModel.shared.start() }.buttonStyle(SlabButtonStyle()).padding(.top, 6)
            }
        case .starting:
            EmptyNote(title: "Starting Bluetooth", message: "iOS may ask whether LankAlyzer can use Bluetooth.") { ProgressView().accessibilityLabel("Working") }
        case .unauthorised:
            EmptyNote(title: "Bluetooth isn't allowed", message: "Turn on Bluetooth for LankAlyzer in Settings, then come back here.") {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(SlabButtonStyle()).padding(.top, 6)
            }
        case .poweredOff:
            EmptyNote(title: "Bluetooth is off", message: "Turn it on in Settings or Control Center. Listening starts by itself.")
        case .unsupported:
            EmptyNote(title: "Bluetooth isn't available", message: "This device can't listen for Bluetooth devices.")
        case .scanning:
            EmptyView()
        }
    }
}

private struct BluetoothSummary: View {
    let devices: [BluetoothDevice]
    let active: Bool

    var body: some View {
        VStack(spacing: 0) {
            SkyBanner(seed: 27, active: active, minHeight: 110) { EmptyView() }
            HStack(alignment: .top, spacing: 12) {
                Stat(label: "Devices", value: devices.count.formatted())
                Stat(label: "Named", value: devices.filter { $0.name != nil }.count.formatted())
                Stat(label: "Strong signal", value: devices.filter { SignalQuality(rssi: $0.rssi) == .excellent }.count.formatted())
            }
            .padding(16)
        }
        .background(Ink.sheet)
        .overlay(CornerFrame())
    }
}

// MARK: - List

/// Knows when a finger is likely on the list. Not observed, so noting a touch never redraws anything.
@MainActor private final class TouchWatch {
    var pressed = false
    var lastMove = Date.distantPast
    var isBusy: Bool { pressed || abs(lastMove.timeIntervalSinceNow) < 2 }
}

private struct BluetoothList: View {
    let devices: [BluetoothDevice]
    let isPaused: Bool
    @Binding var filter: BluetoothFilter
    @Binding var sort: BluetoothSort
    let onOpen: (BluetoothDevice) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choosing = false
    @State private var memory = SignalMemory<UUID>()
    /// Rows as last settled. A device that has since left keeps its place until the next re-sort.
    @State private var settled: [BluetoothDevice] = []
    // The re-sort task keeps the values it started with, so it reads the devices from here.
    @State private var latest: [BluetoothDevice] = []
    @State private var touch = TouchWatch()
    // Read by the re-sort task for the same reason.
    @State private var isHeld = false

    var body: some View {
        let shown = visible
        VStack(alignment: .leading, spacing: 12) {
            BluetoothSearch(text: $filter.search)
            controls
            if !filter.parts.isEmpty { chips }
            SectionTitle(isPaused ? "Devices, paused" : "Devices", trailing: filter.isActive ? "\(shown.count.formatted()) of \(devices.count.formatted())" : nil)
            if shown.isEmpty { nothing } else { rows(shown) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { _ in touch.lastMove = Date() }
        .onChange(of: devices, initial: true) { _, now in
            latest = now
            if settled.isEmpty { settle(now, exact: true) }
        }
        .onChange(of: isPaused, initial: true) { _, now in isHeld = now }
        .onChange(of: sort) { settle(devices, exact: true) }
        .onChange(of: filter) { settle(devices, exact: true) }
        .sheet(isPresented: $choosing) {
            BluetoothFilterSheet(devices: devices, count: shown.count, filter: $filter, sort: $sort)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled && !isHeld && !touch.isBusy { settle(latest, exact: false) }
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { filterButton; namedToggle; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 10) { filterButton; namedToggle }
        }
    }

    /// A sheet, because an open menu would be redrawn each time the list changes.
    private var filterButton: some View {
        Button { choosing = true } label: {
            Label("Filter and sort", systemImage: "line.3.horizontal.decrease").lineLimit(1)
                .font(.bodyBold).foregroundStyle(Ink.ink).padding(.horizontal, 14).frame(minHeight: 46)
                .background(Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue("Sorted by \(sort.rawValue.lowercased())")
    }

    /// What is narrowing the list right now. Tapping one removes it.
    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(filter.parts) { part in
                    Button { filter = part.without } label: {
                        HStack(spacing: 6) { Text(part.label).lineLimit(1); Image(systemName: "xmark").font(.smallBold) }
                            .font(.smallBold).foregroundStyle(Ink.onInk).padding(.horizontal, 12).frame(minHeight: 44)
                            .background(Ink.ink).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Remove filter: \(part.label)")
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var namedToggle: some View {
        Button { filter.namedOnly.toggle() } label: {
            Label("Named only", systemImage: "textformat").lineLimit(1)
                .font(.bodyBold).foregroundStyle(filter.namedOnly ? Ink.onInk : Ink.ink).padding(.horizontal, 14).frame(minHeight: 46)
                .background(filter.namedOnly ? Ink.ink : Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(filter.namedOnly ? .isSelected : [])
    }

    private var nothing: some View {
        EmptyNote(title: "No matches", message: "None of the devices heard so far fit these filters.") {
            Button("Clear filters") { filter = BluetoothFilter() }.buttonStyle(LineButtonStyle())
        }
    }

    private func rows(_ shown: [BluetoothDevice]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(shown) { d in
                Button { onOpen(d) } label: { BluetoothRow(device: d) }
                    .buttonStyle(WatchedButtonStyle(touch: touch)).accessibilityHint("Shows how close it is")
                if d.id != shown.last?.id { Hairline().padding(.horizontal, 16) }
            }
        }
        .background(Ink.sheet)
        .overlay(CornerFrame())
    }

    /// Settled order with fresh values, newcomers at the end until the next re-sort.
    private var visible: [BluetoothDevice] {
        let byID = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let placed = Set(settled.map(\.id))
        return settled.map { byID[$0.id] ?? $0 } + devices.filter { !placed.contains($0.id) && filter.includes($0, rssi: memory.levels[$0.id] ?? $0.rssi) }
    }

    private func settle(_ now: [BluetoothDevice], exact: Bool) {
        memory.update(now.map { (id: $0.id, rssi: $0.rssi) }, exact: exact)
        let levels = memory.levels, key = sort, wanted = filter
        let next = now.filter { wanted.includes($0, rssi: levels[$0.id] ?? $0.rssi) }.sorted { key.precedes($0, $1, levels: levels) }
        let moved = next.map(\.id) != settled.map(\.id)
        withAnimation(moved && !reduceMotion ? .easeInOut(duration: 0.25) : nil) { settled = next }
    }
}

/// Plain look, but remembers that a finger is down.
private struct WatchedButtonStyle: ButtonStyle {
    let touch: TouchWatch
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
            .onChange(of: configuration.isPressed) { _, down in touch.pressed = down }
    }
}

private struct BluetoothSearch: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.soft).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text("Name, maker or kind").foregroundStyle(Ink.soft))
                .font(.bodyText).foregroundStyle(Ink.ink).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                .accessibilityLabel("Search devices")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark").foregroundStyle(Ink.ink).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14).padding(.trailing, text.isEmpty ? 14 : 0)
        .frame(minHeight: 46).background(Ink.sheet).overlay(CornerFrame())
    }
}

struct BluetoothRow: View {
    let device: BluetoothDevice
    var note: String?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.symbol).font(.system(size: 18)).foregroundStyle(Ink.ink).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if device.isFavourite { Image(systemName: "star.fill").font(.small).foregroundStyle(Ink.cobalt).accessibilityLabel("Favourite") }
                    Text(device.displayName).font(.bodyBold).foregroundStyle(device.name == nil ? Ink.soft : Ink.ink).lineLimit(2).multilineTextAlignment(.leading)
                }
                if note == nil, !device.advert.readings.isEmpty {
                    Text(device.advert.readings.prefix(2).map(\.value).joined(separator: ", ")).font(.bodyText).foregroundStyle(Ink.ink).monospacedDigit().lineLimit(1)
                }
                Text(note ?? device.summary).font(.small).foregroundStyle(Ink.soft).lineLimit(2).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                SignalBars(rssi: device.rssi)
                Text("\(device.rssi) dBm").font(.small).foregroundStyle(Ink.ink).monospacedDigit().fixedSize().accessibilityHidden(true)
            }
            Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
