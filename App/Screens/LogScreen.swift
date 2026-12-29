import SwiftUI
import UIKit
import LankCore

/// Saved scans, newest first.
struct LogScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingDelete = false
    @State private var exported: LogFile?
    @State private var exportFailed = false

    var body: some View {
        Page(title: "log.", seed: 9, accessory: { if !model.history.isEmpty { menu } }) {
            if model.history.isEmpty {
                EmptyNote(title: "No saved scans", message: "Every scan you finish is kept here, on this iPhone only.")
            } else {
                ForEach(days) { LogDaySection(day: $0) }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: ScanRecord.self) { LogDetail(record: $0) }
        .navigationDestination(for: LogDevice.self) {
            DeviceDetail(device: $0.device, canInspect: false, isStored: true, isDemo: $0.isDemo, recordKey: $0.networkKey)
        }
        .sheet(item: $exported) { LogShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .alert("Export failed", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The file could not be written. Check that this iPhone has free storage.")
        }
    }

    private var days: [LogDay] {
        let groups = Dictionary(grouping: model.history) { Calendar.current.startOfDay(for: $0.date) }
        return groups.map { LogDay(date: $0.key, records: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.date > $1.date }
    }

    private var menu: some View {
        Menu {
            Button { exportAll() } label: { Label("Export everything as JSON", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete all", systemImage: "trash") }
        } label: { LogMenuIcon() }
            .accessibilityLabel("Log options")
            .confirmationDialog("Delete all saved scans?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { model.deleteAllHistory() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone.")
            }
    }

    /// Runs on tap because the whole log can be large.
    private func exportAll() {
        if let url = model.exportJSON(model.history) { exported = LogFile(url: url) } else { exportFailed = true }
    }
}

private struct LogMenuIcon: View {
    var body: some View {
        Image(systemName: "ellipsis").font(.title3.weight(.bold)).foregroundStyle(Ink.ink)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

private struct LogFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Navigation value for a stored device, so it is never mixed up with a live one.
private struct LogDevice: Hashable {
    let device: NetDevice
    let networkKey: String
    let isDemo: Bool
}

private struct LogShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct LogDay: Identifiable {
    let date: Date
    let records: [ScanRecord]
    var id: Date { date }

    var title: String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        if Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

private extension ScanRecord {
    /// Saved from the sensor: networks nearby instead of devices on the joined one.
    var isNearby: Bool { devices.isEmpty && !accessPoints.isEmpty }
    var clientCount: Int { accessPoints.reduce(0) { $0 + $1.clients.count } }

    var kindWords: String {
        if isNearby { return "Nearby" }
        return mode == .passive ? "Passive scan" : "Active scan"
    }

    var countWords: String {
        var parts: [String] = []
        if !accessPoints.isEmpty { parts.append(ScanWords.count(accessPoints.count, "network", "networks")) }
        let n = devices.count + clientCount
        parts.append(ScanWords.count(n, "device", "devices"))
        if newDeviceCount > 0 { parts.append("\(newDeviceCount) new") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - List

private struct LogDaySection: View {
    let day: LogDay
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(day.title, trailing: ScanWords.count(day.records.count, "scan", "scans"))
            VStack(spacing: 0) {
                ForEach(day.records) { record in
                    if record.id != day.records.first?.id { Divider().overlay(Ink.hair).padding(.leading, 16) }
                    link(record)
                }
            }
            .card(padding: 0)
        }
    }

    private func link(_ record: ScanRecord) -> some View {
        // Trusted devices no longer count as new. Most scans have nothing new, so there is nothing to look up.
        NavigationLink(value: record) { LogRow(record: record.newDeviceCount > 0 ? model.labelled(record) : record) }
            .buttonStyle(.plain)
            .contextMenu {
                Button(role: .destructive) { model.delete(record) } label: { Label("Delete", systemImage: "trash") }
            }
    }
}

private struct LogRow: View {
    let record: ScanRecord

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(record.networkName).font(.head).foregroundStyle(Ink.ink).lineLimit(1)
                    if record.isDemo { Tag("Demo") }
                }
                Text(record.countWords).font(.bodyText).foregroundStyle(Ink.ink)
                Text("\(ScanWords.time(record.date)), \(record.kindWords.lowercased())").font(.small).foregroundStyle(Ink.soft)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Ink.hair).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Detail

private struct LogDetail: View {
    let record: ScanRecord
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var csv: URL?
    @State private var json: URL?
    @State private var confirmingDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                LogReading(reading: record.reading)
                if let earlier = previous { LogChanges(record: record, earlier: earlier) }
                devices
                networks
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 13))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { deleteButton }
            ToolbarItem(placement: .topBarTrailing) { shareMenu }
        }
        .task(id: record.id) {
            csv = model.exportCSV(record)
            json = model.exportJSON([record])
        }
    }

    /// The scan before this one on the same network, of the same type.
    private var previous: ScanRecord? {
        model.history
            .filter { $0.networkKey == record.networkKey && $0.id != record.id && $0.date < record.date }
            .filter { $0.isDemo == record.isDemo && $0.isNearby == record.isNearby }
            .max { $0.date < $1.date }
    }

    private var header: some View {
        let new = model.labelled(record).newDeviceCount
        return VStack(alignment: .leading, spacing: 10) {
            Text(record.networkName).font(.display(38)).tracking(-1.6).lineLimit(3).minimumScaleFactor(0.6)
                .foregroundStyle(Ink.ink).accessibilityAddTraits(.isHeader)
            Text("\(ScanWords.moment(record.date)), \(record.kindWords.lowercased())")
                .font(.bodyText).foregroundStyle(Ink.soft)
            if record.isDemo { Tag("Demo") }
            ScanStatRow {
                if !record.accessPoints.isEmpty { Stat(label: "Networks", value: "\(record.accessPoints.count)") }
                Stat(label: "Devices", value: "\(record.devices.count + record.clientCount)")
                if new > 0 { Stat(label: "New", value: "\(new)") }
            }
        }
    }

    private var deleteButton: some View {
        Button { confirmingDelete = true } label: { Image(systemName: "trash") }
            .accessibilityLabel("Delete scan")
            .confirmationDialog("Delete this scan?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.delete(record); dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone.")
            }
    }

    private var shareMenu: some View {
        Menu {
            if let csv { ShareLink(item: csv) { Label("Share as CSV", systemImage: "tablecells") } }
            if let json { ShareLink(item: json) { Label("Share as JSON", systemImage: "curlybraces") } }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .disabled(csv == nil && json == nil)
        .accessibilityLabel("Share scan")
    }

    @ViewBuilder private var devices: some View {
        if !record.devices.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Devices", trailing: "\(record.devices.count)")
                LazyVStack(spacing: 0) {
                    ForEach(record.devices) { d in
                        VStack(spacing: 0) {
                            if d.id != record.devices.first?.id { Divider().overlay(Ink.hair).padding(.leading, 60) }
                            LogDeviceLink(device: d, networkKey: record.networkKey, isDemo: record.isDemo)
                        }
                    }
                }
                .card(padding: 0)
            }
        } else if record.accessPoints.isEmpty {
            EmptyNote(title: "No devices found", message: "This scan ended without finding any devices.")
        }
    }

    @ViewBuilder private var networks: some View {
        if !record.accessPoints.isEmpty {
            LogNetworks(networks: record.accessPoints.sorted { $0.rssi > $1.rssi }, networkKey: record.networkKey, isDemo: record.isDemo)
        }
    }
}

private struct LogDeviceLink: View {
    let device: NetDevice
    let networkKey: String
    let isDemo: Bool
    @Environment(AppModel.self) private var model
    var body: some View {
        NavigationLink(value: LogDevice(device: device, networkKey: networkKey, isDemo: isDemo)) {
            ScanDeviceRow(device: device.labelled(model.label(for: device, in: networkKey, isDemo: isDemo)))
        }
        .buttonStyle(.plain)
    }
}

/// Radio details saved with the scan, if there were any.
private struct LogReading: View {
    let reading: WiFiReading?

    private var facts: [ScanFact] {
        guard let r = reading else { return [] }
        var f: [ScanFact] = []
        if let s = r.rssi { f.append(ScanFact(label: "Signal", value: ScanWords.signal(s))) }
        if let c = r.channel { f.append(ScanFact(label: "Channel", value: "\(c)")) }
        if let b = r.band { f.append(ScanFact(label: "Band", value: b.rawValue)) }
        if let s = r.txMbps ?? r.rxMbps { f.append(ScanFact(label: "Speed", value: "\(Int(s.rounded())) Mbps")) }
        return f
    }

    var body: some View {
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Connection")
                ScanFactTable(facts: facts)
            }
        }
    }
}

// MARK: - Changes

private struct LogChange: Identifiable {
    enum Subject { case device(NetDevice), network(AccessPoint) }
    let subject: Subject
    let joined: Bool

    var id: String {
        switch subject {
        case .device(let d): return "\(joined)-device-\(d.id)"
        case .network(let ap): return "\(joined)-network-\(ap.bssid)"
        }
    }

    static func between(_ earlier: ScanRecord, _ later: ScanRecord) -> [LogChange] {
        if later.isNearby {
            let old = Set(earlier.accessPoints.map(\.bssid)), new = Set(later.accessPoints.map(\.bssid))
            return later.accessPoints.filter { !old.contains($0.bssid) }.map { LogChange(subject: .network($0), joined: true) }
                + earlier.accessPoints.filter { !new.contains($0.bssid) }.map { LogChange(subject: .network($0), joined: false) }
        }
        return absent(later.devices, from: earlier.devices).map { LogChange(subject: .device($0), joined: true) }
            + absent(earlier.devices, from: later.devices).map { LogChange(subject: .device($0), joined: false) }
    }

    /// Devices in `list` that `other` does not have. A device known only by its address in one scan
    /// counts as the same device when the other scan has a name for that address.
    private static func absent(_ list: [NetDevice], from other: [NetDevice]) -> [NetDevice] {
        let keys = Set(other.map(\.identityKey))
        let allAddresses = Set(other.compactMap(\.ip))
        let nameless = Set(other.filter { $0.identityKey.hasPrefix("ip:") }.compactMap(\.ip))
        return list.filter { d in
            if keys.contains(d.identityKey) { return false }
            guard let ip = d.ip else { return true }
            if nameless.contains(ip) { return false }
            return !(d.identityKey.hasPrefix("ip:") && allAddresses.contains(ip))
        }
    }
}

private struct LogChanges: View {
    let record: ScanRecord
    let earlier: ScanRecord
    @Environment(AppModel.self) private var model

    var body: some View {
        let changes = LogChange.between(earlier, record)
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Changes")
            Text(intro).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            if changes.isEmpty {
                Text("Nothing changed.").font(.bodyText).foregroundStyle(Ink.ink).card()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(changes) { change in
                        VStack(spacing: 0) {
                            if change.id != changes.first?.id { Divider().overlay(Ink.hair).padding(.leading, 16) }
                            row(change)
                        }
                    }
                }
                .card(padding: 0)
            }
        }
    }

    private var intro: String {
        let base = "Compared with the scan before this one: \(ScanWords.moment(earlier.date))."
        guard !record.isNearby, earlier.mode != record.mode else { return base }
        return base + " One was passive and the other active, so some differences may come from that."
    }

    @ViewBuilder private func row(_ change: LogChange) -> some View {
        switch change.subject {
        case .device(let d):
            NavigationLink(value: LogDevice(device: d, networkKey: record.networkKey, isDemo: record.isDemo)) {
                line(model.label(for: d, in: record.networkKey, isDemo: record.isDemo)?.nickname ?? d.displayName, detail: d.ip?.description ?? d.mac?.description, joined: change.joined, opens: true)
            }
            .buttonStyle(.plain)
        case .network(let ap):
            line(ap.displayName, detail: ap.bssid.description, joined: change.joined, opens: false)
        }
    }

    private func line(_ name: String, detail: String?, joined: Bool, opens: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.bodyBold).foregroundStyle(Ink.ink).lineLimit(2).multilineTextAlignment(.leading)
                if let detail { Text(detail).font(.mono).foregroundStyle(Ink.soft) }
            }
            Spacer(minLength: 8)
            Tag(joined ? "Joined" : "Left", filled: joined)
            if opens {
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Ink.hair).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 56).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Nearby networks

private struct LogNetworks: View {
    let networks: [AccessPoint]
    let networkKey: String
    let isDemo: Bool
    @State private var open: Set<MACAddress> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Networks", trailing: "\(networks.count)")
            LazyVStack(spacing: 0) {
                ForEach(networks) { ap in
                    VStack(spacing: 0) {
                        if ap.id != networks.first?.id { Divider().overlay(Ink.hair).padding(.leading, 16) }
                        block(ap)
                    }
                }
            }
            .card(padding: 0)
        }
    }

    @ViewBuilder private func block(_ ap: AccessPoint) -> some View {
        let isOpen = open.contains(ap.bssid)
        if ap.clients.isEmpty {
            LogNetworkRow(network: ap, isOpen: nil)
        } else {
            Button { toggle(ap.bssid) } label: { LogNetworkRow(network: ap, isOpen: isOpen) }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint("Shows or hides the devices on this network")
            if isOpen { clients(ap) }
        }
    }

    private func clients(_ ap: AccessPoint) -> some View {
        VStack(spacing: 0) {
            ForEach(ap.clients) { c in
                Divider().overlay(Ink.faint)
                LogDeviceLink(device: c, networkKey: networkKey, isDemo: isDemo)
            }
        }
        .padding(.leading, 16)
        .background(Ink.paper)
    }

    private func toggle(_ id: MACAddress) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            if open.contains(id) { open.remove(id) } else { open.insert(id) }
        }
    }
}

private struct LogNetworkRow: View {
    let network: AccessPoint
    /// nil when there is nothing to expand.
    let isOpen: Bool?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(network.displayName).font(.bodyBold).foregroundStyle(Ink.ink).lineLimit(1)
                    if network.isHidden && network.ssid != nil { Tag("Hidden", filled: false) }
                }
                Text(radio).font(.small).foregroundStyle(Ink.soft)
                Text(network.bssid.description).font(.mono).foregroundStyle(Ink.soft)
                if !network.clients.isEmpty {
                    Text(ScanWords.count(network.clients.count, "device", "devices")).font(.smallBold).foregroundStyle(Ink.ink)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            SignalBars(rssi: network.rssi)
            if let isOpen {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.footnote.weight(.bold))
                    .foregroundStyle(Ink.ink).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var radio: String {
        var parts = [network.band.rawValue, "channel \(network.channel)"]
        if network.security != .unknown { parts.append(network.security == .open ? "no password" : network.security.label) }
        return parts.joined(separator: ", ")
    }
}
