import SwiftUI
import UIKit
import LankCore

/// The joined network: what it is, a scan button, and the devices found.
struct ScanScreen: View {
    @Environment(AppModel.self) private var model

    private var isDemo: Bool { model.isDemo || model.lastScan?.isDemo == true }
    private var canScan: Bool { model.link != nil || model.isDemo }

    var body: some View {
        Page(title: "scan.", seed: 3, accessory: { if isDemo { Tag("Demo") } }) {
            if canScan {
                ScanHero()
                ScanNetworkFacts()
                ScanControls()
            } else {
                offline
            }
            ScanProblem()
            ScanResults()
        }
        .scrollDismissesKeyboard(.immediately)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: NetDevice.self) { DeviceDetail(device: $0, isDemo: isDemo) }
        .onChange(of: model.isScanning) { was, now in
            if was && !now && model.scanError == nil {
                UIAccessibility.post(notification: .announcement,
                                     argument: "Scan ended. \(ScanWords.count(model.devices.count, "device", "devices")) found.")
            }
        }
    }

    private var offline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "wifi.slash").font(.title).foregroundStyle(Ink.ink).accessibilityHidden(true)
            Text("Not on Wi-Fi").font(.head).foregroundStyle(Ink.ink)
            Text("Join a Wi-Fi network in the Settings app, then come back here to scan it.")
                .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }
}

// MARK: - Network

private struct ScanHero: View {
    @Environment(AppModel.self) private var model
    @State private var renaming = false
    @State private var draft = ""

    /// A name reported by iOS or Shortcuts always wins, so renaming would have no effect then.
    private var canRename: Bool {
        model.link != nil && model.link?.systemSSID == nil && model.currentReading?.ssid == nil
    }

    var body: some View {
        ScanSkyPanel(seed: 3, active: model.isScanning) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.networkName).font(.display(36)).tracking(-1.5).lineLimit(2).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    subtitle
                }
                Spacer(minLength: 0)
                if canRename { renameButton }
            }
        }
        .alert("Name this network", isPresented: $renaming) {
            TextField("Name", text: $draft)
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("iOS did not share the name, so you can enter it yourself.")
        }
    }

    @ViewBuilder private var subtitle: some View {
        if let reading = model.currentReading, let rssi = reading.rssi {
            HStack(spacing: 10) {
                SignalBars(rssi: rssi, color: Ink.onInk).accessibilityHidden(true)
                Text(ScanWords.signal(rssi)).font(.bodyBold).monospacedDigit()
            }
            Text("Measured at \(ScanWords.time(reading.date))").font(.small).foregroundStyle(Ink.pale)
        } else if let link = model.link {
            VStack(alignment: .leading, spacing: 3) {
                addressLine("This iPhone", link.ip)
                if let gateway = link.gateway { addressLine("Router", gateway) }
            }
        }
    }

    private func addressLine(_ label: String, _ ip: IPv4) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.small).foregroundStyle(Ink.pale)
            Text(ip.description).font(.mono).foregroundStyle(Ink.onInk)
        }
        .accessibilityElement(children: .combine)
    }

    private var renameButton: some View {
        Button {
            draft = model.networkName == "This network" ? "" : model.networkName
            renaming = true
        } label: {
            Image(systemName: "pencil").font(.title3).foregroundStyle(Ink.onInk).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rename network")
    }

    private func save() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { model.renameNetwork(name) }
    }
}

/// Radio details when a signal reading exists, otherwise a short summary of the last scan.
private struct ScanNetworkFacts: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let reading = model.currentReading {
            radio(reading)
            // The hero shows the signal in this case, so the addresses move here.
            if reading.rssi != nil, let link = model.link { ScanFactTable(facts: addresses(link)) }
        } else if let scan = model.lastScan, !model.devices.isEmpty, !model.isScanning {
            summary(scan)
        }
    }

    @ViewBuilder private func radio(_ r: WiFiReading) -> some View {
        let speed = r.txMbps ?? r.rxMbps
        if r.channel != nil || r.band != nil || speed != nil {
            ScanStatRow {
                if let c = r.channel { Stat(label: "Channel", value: "\(c)") }
                if let b = r.band { Stat(label: "Band", value: String(b.rawValue.dropLast(4)), unit: "GHz") }
                if let s = speed { Stat(label: "Speed", value: "\(Int(s.rounded()))", unit: "Mbps") }
            }
        }
    }

    private func summary(_ scan: ScanRecord) -> some View {
        let new = model.devices.filter { $0.isNew && model.label(for: $0)?.isTrusted != true }.count
        return ScanStatRow {
            Stat(label: "Devices found", value: "\(model.devices.count)")
            if new > 0 { Stat(label: "New", value: "\(new)") }
            Stat(label: "Last scan", value: when(scan.date))
        }
    }

    private func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? ScanWords.time(date) : date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func addresses(_ link: LinkInfo) -> [ScanFact] {
        var f = [ScanFact(label: "This iPhone", value: link.ip.description, mono: true, copies: true)]
        if let g = link.gateway { f.append(ScanFact(label: "Router", value: g.description, mono: true, copies: true)) }
        return f
    }
}

// MARK: - Controls

private struct ScanControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            modePicker
            if let progress = model.progress {
                ScanProgressPanel(progress: progress) { model.cancelScan() }
            } else {
                scanButton
            }
        }
    }

    private var modePicker: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            SlabPicker(options: [(ScanMode.passive, "Passive"), (ScanMode.active, "Active")], selection: $model.mode)
                .disabled(model.isScanning)
                .opacity(model.isScanning ? 0.5 : 1)
            note(explanation)
            if model.mode == .active, model.link?.subnet.isTruncatedForScan == true {
                note("This network is very large, so only the addresses closest to this iPhone are checked.")
            }
        }
    }

    private var explanation: String {
        switch model.mode {
        case .passive: return "Listens for devices that announce themselves. Sends only the standard Bonjour query and never contacts a device directly."
        case .active: return "Contacts every address on this network to find quiet devices. Use it on networks you own or have permission to test."
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }

    private var scanButton: some View {
        Button { model.startScan() } label: {
            HStack {
                Text(model.devices.isEmpty ? "Scan" : "Scan again")
                Spacer()
                Image(systemName: "arrow.right").accessibilityHidden(true)
            }
        }
        .buttonStyle(SlabButtonStyle())
        .disabled(model.inspectingID != nil)
    }
}

private struct ScanProgressPanel: View {
    let progress: ScanProgress
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double { min(max(progress.fraction, 0), 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(progress.stage).font(.head).foregroundStyle(Ink.onInk).fixedSize(horizontal: false, vertical: true)
                    Text("\(ScanWords.count(progress.found, "device", "devices")) found")
                        .font(.small).monospacedDigit().foregroundStyle(Ink.pale)
                }
                Spacer(minLength: 0)
                cancelButton
            }
            bar
        }
        .padding(16)
        .background(SlabShape().fill(Ink.ink))
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Text("Cancel").font(.bodyBold).foregroundStyle(Ink.onInk).padding(.horizontal, 14).frame(minHeight: 44)
                .overlay(Rectangle().stroke(Ink.onInk, lineWidth: 1)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel scan")
    }

    private var bar: some View {
        Rectangle().fill(Ink.onInk.opacity(0.28)).frame(height: 6)
            .overlay {
                Rectangle().fill(Ink.sky).scaleEffect(x: CGFloat(fraction), y: 1, anchor: .leading)
                    .animation(reduceMotion ? nil : .linear(duration: 0.3), value: fraction)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scan progress")
            .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

private struct ScanProblem: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    private var isDenied: Bool { model.localNetworkAccess == .probablyDenied }

    private var message: String? {
        if let e = model.scanError { return e }
        return isDenied ? "iOS seems to be blocking this app from the local network. Turn on Local Network for LankAlyzer in Settings." : nil
    }

    var body: some View {
        if let message, !model.isScanning {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Ink.alert).accessibilityHidden(true)
                    Text(isDenied ? "Local network access is off" : "Scan problem").font(.head).foregroundStyle(Ink.alert)
                }
                Text(message).font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
                if isDenied || model.localNetworkAccess == .unknown && model.link != nil {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(LineButtonStyle())
                }
            }
            .card()
        }
    }
}

// MARK: - Results

/// A device as found, and as shown: with its nickname, note and chosen kind.
private struct ScanEntry: Identifiable {
    let device: NetDevice
    let shown: NetDevice
    var id: String { device.id }
    var isLabelled: Bool { shown.isTrusted != nil }
    /// This iPhone needs no name.
    var isUnnamed: Bool { shown.nickname == nil && !device.isSelf }

    func matches(_ words: String) -> Bool {
        let fields: [String?] = [shown.nickname, shown.note, device.displayName, device.hostname, device.ip?.description,
                                 device.mac?.description, device.vendor, device.model, shown.kind.rawValue]
        return fields.contains { $0?.localizedCaseInsensitiveContains(words) == true }
    }
}

private struct ScanResults: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var kind: DeviceKind?
    @State private var unnamedOnly = false
    @State private var editing: DeviceEditing?

    var body: some View {
        // The stack stays when the list goes, so losing Wi-Fi does not close an open editor.
        VStack(spacing: 0) {
            if !model.devices.isEmpty {
                list(model.devices.map { ScanEntry(device: $0, shown: $0.labelled(model.label(for: $0))) })
            } else if !model.isScanning, model.scanError == nil, model.link != nil || model.isDemo {
                empty
            }
        }
        .sheet(item: $editing) { DeviceEditor(subject: $0) }
    }

    private func list(_ all: [ScanEntry]) -> some View {
        // Filters only apply while their controls are on screen.
        let hasFilters = all.count > 8, hasNameFilter = hasFilters || all.contains(where: \.isLabelled)
        let words = hasFilters ? query.trimmingCharacters(in: .whitespaces) : ""
        let wanted = hasFilters ? kind : nil, onlyUnnamed = hasNameFilter && unnamedOnly
        let entries = all.filter { e in
            (wanted == nil || e.shown.kind == wanted) && (!onlyUnnamed || e.isUnnamed) && (words.isEmpty || e.matches(words))
        }
        let unnamed = all.filter(\.isUnnamed).count
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Devices", trailing: entries.count == all.count ? "\(all.count) found" : "\(entries.count) of \(all.count)")
            if hasFilters { ScanFilterBar(query: $query, kind: $kind, present: Set(all.map(\.shown.kind))) }
            if hasNameFilter { ScanNameFilter(unnamed: unnamed, total: all.count, isOn: $unnamedOnly) }
            if entries.isEmpty {
                if onlyUnnamed && unnamed == 0 { allNamed } else { noMatches }
            } else {
                rows(entries)
            }
            if !model.isScanning, model.lastScan?.mode == .passive {
                Text("Quiet devices do not announce themselves. An active scan can find them.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func rows(_ entries: [ScanEntry]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(entries) { e in
                VStack(spacing: 0) {
                    if e.id != entries.first?.id { Divider().overlay(Ink.hair).padding(.leading, 60) }
                    link(e)
                }
            }
        }
        .card(padding: 0)
    }

    private func link(_ e: ScanEntry) -> some View {
        NavigationLink(value: e.device) { ScanDeviceRow(device: e.shown) }
            .buttonStyle(.plain)
            .contextMenu {
                if model.canLabel(e.device) {
                    let isMine = e.shown.isTrusted == true
                    Button { editing = model.editing(e.device) } label: { Label("Rename", systemImage: "pencil") }
                    Button { model.setTrusted(!isMine, for: e.device) } label: {
                        Label(isMine ? "Not mine" : "This is mine", systemImage: isMine ? "xmark.circle" : "checkmark.circle")
                    }
                }
            }
    }

    private var allNamed: some View {
        EmptyNote(title: "All named", message: "Every device in this list has a name.") {
            Button("Show all devices") { clear() }.buttonStyle(LineButtonStyle())
        }
    }

    private func clear() {
        query = ""
        kind = nil
        unnamedOnly = false
    }

    private var noMatches: some View {
        EmptyNote(title: "No matches", message: "No device fits this filter.") {
            Button("Clear filter") { clear() }.buttonStyle(LineButtonStyle())
        }
    }

    @ViewBuilder private var empty: some View {
        if let scan = model.lastScan {
            EmptyNote(title: "No devices found", message: scan.mode == .passive
                ? "Nothing announced itself. An active scan can find quiet devices."
                : "Nothing replied. Some networks, often guest networks, keep devices from seeing each other.")
        } else {
            EmptyNote(title: "No scan yet", message: "Choose passive or active, then tap Scan to see the devices on this network.")
        }
    }
}

/// Says how many devices still lack a nickname, and can show only those.
private struct ScanNameFilter: View {
    let unnamed: Int, total: Int
    @Binding var isOn: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { button; line.lineLimit(1) }
            VStack(alignment: .leading, spacing: 6) { button; line.fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var line: some View { Text(words).font(.small).monospacedDigit().foregroundStyle(Ink.soft) }

    private var words: String {
        if unnamed == 0 { return "All devices are named" }
        return "\(unnamed) of \(total) \(unnamed == 1 ? "isn't" : "aren't") named yet"
    }

    private var button: some View {
        Button { isOn.toggle() } label: {
            Text("Not named yet").font(.bodyBold).lineLimit(1).foregroundStyle(isOn ? Ink.onInk : Ink.ink)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background { if isOn { SlabShape(notch: 8).fill(Ink.ink) } else { Ink.sheet.overlay(CornerFrame()) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows only devices without a nickname")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct ScanFilterBar: View {
    @Binding var query: String
    @Binding var kind: DeviceKind?
    let present: Set<DeviceKind>

    private var kinds: [DeviceKind] { DeviceKind.allCases.filter { present.contains($0) || $0 == kind } }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { field.frame(minWidth: 200); menu }
            VStack(alignment: .leading, spacing: 10) { field; menu }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.soft).accessibilityHidden(true)
            TextField("Filter devices", text: $query, prompt: Text("Name, address or maker").foregroundStyle(Ink.soft))
                .font(.bodyText).foregroundStyle(Ink.ink)
                .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done)
            if !query.isEmpty { clearButton }
        }
        .padding(.leading, 12).padding(.trailing, query.isEmpty ? 12 : 0).frame(minHeight: 46)
        .background(Ink.sheet).overlay(CornerFrame())
    }

    private var clearButton: some View {
        Button { query = "" } label: {
            Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Ink.ink)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear text")
    }

    private var menu: some View {
        Menu {
            Picker("Kind", selection: $kind) {
                Text("All kinds").tag(DeviceKind?.none)
                ForEach(kinds, id: \.self) { k in
                    Label(k.rawValue, systemImage: k.symbol).tag(DeviceKind?.some(k))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(kind?.rawValue ?? "All kinds").font(.bodyBold).lineLimit(1)
                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).accessibilityHidden(true)
            }
            .foregroundStyle(Ink.ink).padding(.horizontal, 12).frame(minHeight: 46)
            .background(Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
        }
        .accessibilityLabel("Kind of device")
        .accessibilityValue(kind?.rawValue ?? "All kinds")
    }
}
