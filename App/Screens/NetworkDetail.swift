import SwiftUI
import UIKit
import LankCore

/// One nearby network and the devices heard talking to it. Stays on the last known data if the network goes quiet.
struct NetworkDetail: View {
    let bssid: MACAddress

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lastKnown: AccessPoint?
    @State private var openClient: NetDevice?

    var body: some View {
        let current = live ?? lastKnown
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let ap = current { details(ap) } else { missing }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 23))
        .navigationTitle("Network")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $openClient) { DeviceDetail(device: $0, canInspect: false) }
        .onChange(of: live, initial: true) { old, now in
            guard let now else { return }
            lastKnown = now
            if old == nil { listen(to: now) }
        }
        .onAppear { if let ap = live { listen(to: ap) } }
        .onDisappear {
            // Opening a client also hides this view. Keep collecting in that case.
            if openClient == nil { model.focus(on: nil) }
        }
    }

    private var live: AccessPoint? { model.accessPoints.first { $0.bssid == bssid } }

    /// Pasted from AirPort Utility, which reports neither security, width nor clients.
    private var isImported: Bool { if case .imported = model.airSource { return true } else { return false } }

    private func listen(to ap: AccessPoint) {
        if model.focusedBSSID != ap.bssid { model.focus(on: ap) }
    }

    @ViewBuilder private func details(_ ap: AccessPoint) -> some View {
        SkyBanner(seed: seed, active: live != nil && !reduceMotion, minHeight: 190) { banner(ap) }
        status
        TwinNote(twins: NameTwins.find(for: ap, in: model.accessPoints))
        NetworkFacts(ap: ap, isImported: isImported)
        if ap.isHidden && !isImported { hiddenNote(ap) }
        if !isImported { ClientList(clients: ap.clients) { openClient = $0 } }
        if ap.bssid != (model.currentReading?.bssid ?? model.link?.systemBSSID) { AccessCard(ap: ap, hasSensor: !isImported) }
    }

    private func banner(_ ap: AccessPoint) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if ap.isHidden { Tag("Hidden") }
                if model.isDemo { Tag("Demo") }
            }
            SlabLabel(text: ap.displayName, size: 30).accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var status: some View {
        if live == nil {
            Label("Not heard right now. This is what was last known.", systemImage: "clock").font(.small).foregroundStyle(Ink.soft)
        } else if model.focusedBSSID == bssid {
            Label("Listening to this network only, to find its clients faster.", systemImage: "ear").font(.small).foregroundStyle(Ink.soft)
        }
    }

    private func hiddenNote(_ ap: AccessPoint) -> some View {
        EmptyNote(title: ap.ssid == nil ? "This network hides its name" : "This network hides its name, but it was overheard",
                  message: ap.ssid == nil
                    ? "The name shows up here when a device joins the network while the sensor is listening."
                    : "A device joined while the sensor was listening, and said the name out loud.")
    }

    private var missing: some View {
        EmptyNote(title: "Not heard yet", message: "Nothing has been heard from \(bssid.description) since the app opened.")
    }

    /// Every network gets its own shape, and keeps it.
    private var seed: Int { bssid.bytes.reduce(17) { $0 &* 31 &+ Int($1) } }
}

private struct NetworkFacts: View {
    let ap: AccessPoint
    var isImported = false
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            address
            Hairline()
            FactRow("Maker", ap.vendor ?? (ap.bssid.isRandomized ? "Not listed for this address" : "Unknown"))
            FactRow("Band", ap.band.rawValue)
            FactRow("Channel", "\(ap.channel)")
            if !isImported {
                FactRow("Channel width", "\(ap.widthMHz) MHz")
                securityRow
            }
            signalRow
            FactRow("First seen", time(ap.firstSeen))
            FactRow("Last seen", time(ap.lastSeen), last: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Ink.sheet).overlay(CornerFrame())
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private var address: some View {
        Button {
            UIPasteboard.general.string = ap.bssid.description
            copied = true
            copies += 1
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hardware address").font(.small).foregroundStyle(Ink.soft)
                    Text(ap.bssid.description).font(.system(.body, design: .monospaced)).foregroundStyle(Ink.ink)
                }
                Spacer(minLength: 8)
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.smallBold).foregroundStyle(Ink.cobalt)
            }
            .frame(minHeight: 58).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hardware address, \(ap.bssid.description)")
        .accessibilityHint(copied ? "Copied" : "Copies the address")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { UIPasteboard.general.string = ap.bssid.description; copied = true; copies += 1 }
    }

    private var securityRow: some View {
        FactLine("Security") { SecurityLabel(ap: ap) }
    }

    private var signalRow: some View {
        FactLine("Signal") {
            HStack(spacing: 10) {
                Text("\(SignalQuality(rssi: ap.rssi).rawValue), \(ap.rssi) dBm").font(.bodyText).foregroundStyle(Ink.ink).monospacedDigit().accessibilityHidden(true)
                SignalBars(rssi: ap.rssi)
            }
        }
    }

    private func time(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .standard) : d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Label on the left, value on the right, hairline below. Stacks when text is large.
struct FactLine<Value: View>: View {
    let label: String
    var last = false
    @ViewBuilder var value: Value
    init(_ label: String, last: Bool = false, @ViewBuilder value: () -> Value) { self.label = label; self.last = last; self.value = value() }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 16) { name.fixedSize(); Spacer(minLength: 8); value.fixedSize() }
                VStack(alignment: .leading, spacing: 2) { name; value }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 11).frame(minHeight: 44)
            if !last { Hairline() }
        }
        .accessibilityElement(children: .combine)
    }
    private var name: some View { Text(label).font(.bodyText).foregroundStyle(Ink.soft) }
}

struct FactRow: View {
    let label: String, value: String
    var last = false
    init(_ label: String, _ value: String, last: Bool = false) { self.label = label; self.value = value; self.last = last }
    var body: some View {
        FactLine(label, last: last) { Text(value).font(.bodyText).foregroundStyle(Ink.ink).monospacedDigit() }
    }
}

// MARK: - Clients

private struct ClientList: View {
    let clients: [NetDevice]
    let onOpen: (NetDevice) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var order: [String] = []
    @State private var memory = SignalMemory<String>()
    @State private var latest: [NetDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Clients", trailing: clients.isEmpty ? nil : "Strongest first")
            if clients.isEmpty {
                EmptyNote(title: "No clients heard yet", message: "A device appears here once it sends something while the sensor is listening. Idle devices can stay quiet for minutes.")
            } else {
                rows
                Text("\(AirText.count(clients.count, "client")) heard. Only devices that send something while the sensor listens can appear, so there may be more. Many phones use a private address, which hides their maker.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: clients, initial: true) { old, now in
            latest = now
            if order.isEmpty { resort(exact: true) }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { resort(exact: false) }
            }
        }
    }

    private var rows: some View {
        let shown = ordered
        return LazyVStack(spacing: 0) {
            ForEach(shown) { d in
                Button { onOpen(d) } label: { ClientRow(device: d) }
                    .buttonStyle(.plain).accessibilityHint("Shows details")
                if d.id != shown.last?.id { Hairline().padding(.horizontal, 16) }
            }
        }
        .background(Ink.sheet).overlay(CornerFrame())
    }

    private var ordered: [NetDevice] {
        let byID = Dictionary(clients.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let placed = Set(order)
        return order.compactMap { byID[$0] } + clients.filter { !placed.contains($0.id) }
    }

    private func resort(exact: Bool) {
        memory.update(latest.map { (id: $0.id, rssi: $0.rssi ?? -127) }, exact: exact)
        let levels = memory.levels
        let next = latest.map(\.id).sorted { a, b in
            let la = levels[a] ?? -127, lb = levels[b] ?? -127
            return la != lb ? la > lb : a < b
        }
        guard next != order else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { order = next }
    }
}

private struct ClientRow: View {
    @Environment(AppModel.self) private var model
    let device: NetDevice
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.kind.symbol).font(.system(size: 18)).foregroundStyle(Ink.ink).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.label(for: device)?.nickname ?? AirText.maker(device)).font(.bodyBold).foregroundStyle(Ink.ink).lineLimit(2).multilineTextAlignment(.leading)
                if let mac = device.mac { Text(mac.description).font(.mono).foregroundStyle(Ink.soft) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if let rssi = device.rssi { SignalBars(rssi: rssi) }
                if let f = device.frames { Text(AirText.count(f, "frame")).font(.small).foregroundStyle(Ink.ink).monospacedDigit() }
            }
            Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
