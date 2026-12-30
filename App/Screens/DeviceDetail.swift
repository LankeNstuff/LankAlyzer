import SwiftUI
import UIKit
import LankCore

/// One device: a device on the joined network, a client heard by the sensor, or a stored copy from the log.
struct DeviceDetail: View {
    let device: NetDevice
    var canInspect = true
    /// A stored copy must never be swapped for a live device that happens to have the same address today.
    var isStored = false
    var isDemo = false
    /// Network of the saved scan a stored copy comes from, to find its nickname.
    var recordKey: String?

    @Environment(AppModel.self) private var model
    @State private var editing: DeviceEditing?

    private var current: NetDevice {
        guard !isStored else { return device }
        if let live = model.devices.first(where: { $0.id == device.id }) { return live }
        let heard = model.accessPoints.flatMap(\.clients).filter { $0.id == device.id }
        return heard.max { $0.lastSeen < $1.lastSeen } ?? device
    }

    private func label(for d: NetDevice) -> DeviceLabel? {
        isStored ? recordKey.flatMap { model.label(for: d, in: $0, isDemo: isDemo) } : model.label(for: d)
    }

    private var showsDemo: Bool { isStored ? isDemo : model.isDemo || isDemo }

    var body: some View {
        let d = current, written = label(for: d)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DeviceHeader(device: d.labelled(written), isDemo: showsDemo)
                if !isStored && model.canLabel(d) { editButton(d) }
                if let note = written?.note { noteCard(note) }
                DevicePassive(device: d.labelled(written), networkKey: isStored ? recordKey : model.lastScan?.networkKey)
                if canInspect && !isStored && !d.isSelf && d.ip != nil {
                    DeviceActive(device: d.labelled(written)) { DeviceCheckButton(device: d) }
                }
                facts(d, written)
                services(d)
                ports(d)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 11))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(item: $editing) { DeviceEditor(subject: $0) }
    }

    private func editButton(_ d: NetDevice) -> some View {
        Button { editing = model.editing(d) } label: { Label("Edit name", systemImage: "pencil").frame(maxWidth: .infinity) }
            .buttonStyle(LineButtonStyle())
    }

    private func noteCard(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Note")
            Text(note).font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true).card()
        }
    }

    private func facts(_ d: NetDevice, _ written: DeviceLabel?) -> some View {
        var own: [ScanFact] = []
        if written?.nickname != nil { own.append(ScanFact(label: "Original name", value: d.displayName, copies: true)) }
        if let k = written?.kind, k != d.kind { own.append(ScanFact(label: "Detected as", value: d.kind.rawValue)) }
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Details")
            ScanFactTable(facts: own + ScanFact.list(for: d))
            if d.mac == nil {
                Text("iOS hides hardware addresses from apps, so none is shown here.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func services(_ d: NetDevice) -> some View {
        let names = ScanWords.services(d.services)
        if !names.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Services", trailing: "\(names.count)")
                ScanFactTable(facts: names.map { ScanFact(label: $0, value: "") })
            }
        }
    }

    @ViewBuilder private func ports(_ d: NetDevice) -> some View {
        if !d.openPorts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Open ports", trailing: "\(d.openPorts.count)")
                ScanFactTable(facts: d.openPorts.map { ScanFact.port($0) })
            }
        }
    }
}

private struct DeviceHeader: View {
    /// With its nickname, if it has one.
    let device: NetDevice
    let isDemo: Bool

    private var name: String { device.nickname ?? device.displayName }

    var body: some View {
        ScanSkyPanel(seed: 5) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: device.kind.symbol).font(.title).frame(minWidth: 40).padding(.top, 4)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.display(32)).tracking(-1.3).lineLimit(3).minimumScaleFactor(0.6)
                            .accessibilityAddTraits(.isHeader)
                        if let kind = kindText { Text(kind).font(.bodyText).foregroundStyle(Ink.pale) }
                    }
                }
                if !tags.isEmpty {
                    HStack(spacing: 8) { ForEach(tags, id: \.self) { ScanLightTag(text: $0) } }
                }
            }
        }
    }

    private var kindText: String? {
        if device.kind == .unknown { return "Unknown kind of device" }
        return device.kind.rawValue == name ? nil : device.kind.rawValue
    }

    private var tags: [String] {
        var t: [String] = []
        if device.isSelf { t.append("This iPhone") }
        if device.isTrusted == true { t.append("Yours") }
        if device.isNew { t.append("New") }
        if isDemo { t.append("Demo") }
        return t
    }
}

private struct DeviceCheckButton: View {
    let device: NetDevice
    @Environment(AppModel.self) private var model

    private var isChecking: Bool { model.inspectingID == device.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await model.inspect(device) }
            } label: {
                HStack(spacing: 10) {
                    Text(isChecking ? "Checking" : "Check it")
                    Spacer()
                    if isChecking {
                        ProgressView().tint(Ink.onInk)
                    } else {
                        Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(SlabButtonStyle())
            .disabled(model.inspectingID != nil || model.isScanning)
            Text("Measures its response time and looks for open ports. Doing this first finds more things to open below.")
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Shared by the scan, device and log screens

/// Sky panel with the wire sculpture on top and a black slab for text underneath, so the text is always readable.
struct ScanSkyPanel<Content: View>: View {
    let seed: Int
    var active = false
    var height: CGFloat = 230
    @ViewBuilder var content: Content

    var body: some View {
        content
            .foregroundStyle(Ink.onInk)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SlabShape(notch: 16).fill(Ink.ink))
            .padding(.top, height * 0.55)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .bottom)
            .background {
                ZStack {
                    Ink.skyGradient
                    WireArt(seed: seed, active: active)
                }
                .accessibilityHidden(true)
            }
            .clipped()
    }
}

/// `Tag` for use on black.
struct ScanLightTag: View {
    let text: String
    var body: some View {
        Text(text).font(.smallBold).foregroundStyle(Ink.ink).padding(.horizontal, 7).padding(.vertical, 3)
            .background(Ink.onInk).fixedSize()
    }
}

/// Device line for lists. Put it inside a single card with dividers between rows.
/// Shows the nickname and trust of a `labelled` device.
struct ScanDeviceRow: View {
    let device: NetDevice

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.kind.symbol).font(.title3).foregroundStyle(Ink.ink).frame(minWidth: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title
                if let n = device.nickname, n != device.displayName {
                    Text(device.displayName).font(.small).foregroundStyle(Ink.soft).lineLimit(1)
                }
                details
            }
            Spacer(minLength: 8)
            trailing
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Ink.hair).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 60).contentShape(Rectangle())
    }

    private var name: some View {
        Text(device.nickname ?? device.displayName).font(.bodyBold).foregroundStyle(Ink.ink).multilineTextAlignment(.leading)
    }

    private var title: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { name.lineLimit(1); tags }
            VStack(alignment: .leading, spacing: 4) { name.lineLimit(2); tags }
        }
    }

    @ViewBuilder private var tags: some View {
        if device.isNew || device.isSelf || device.isTrusted == true {
            HStack(spacing: 6) {
                if device.isTrusted == true {
                    Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(Ink.cobalt).accessibilityLabel("Yours")
                }
                if device.isNew { Tag("New") }
                if device.isSelf { Tag("This iPhone", filled: false) }
            }
        }
    }

    private var details: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) { detailTexts }
            VStack(alignment: .leading, spacing: 2) { detailTexts }
        }
        .foregroundStyle(Ink.soft)
    }

    @ViewBuilder private var detailTexts: some View {
        if let a = device.ip?.description ?? device.mac?.description { Text(a).font(.mono).lineLimit(1) }
        if let about = ScanWords.about(device) { Text(about).font(.small).lineLimit(1) }
    }

    @ViewBuilder private var trailing: some View {
        if let ms = device.latencyMs {
            Text(ScanWords.latency(ms)).font(.small).monospacedDigit().foregroundStyle(Ink.soft).fixedSize()
                .accessibilityLabel("Response time \(ScanWords.latency(ms))")
        } else if let rssi = device.rssi {
            SignalBars(rssi: rssi)
        }
    }
}

struct ScanFact: Identifiable {
    let label: String
    let value: String
    var mono = false
    var copies = false
    var note: String?
    var id: String { label + value }

    static func port(_ port: Int) -> ScanFact {
        let name = Classifier.portName(port)
        return name == "Port \(port)" ? ScanFact(label: name, value: "") : ScanFact(label: name, value: "Port \(port)", mono: true)
    }

    static func list(for d: NetDevice) -> [ScanFact] {
        var f: [ScanFact] = []
        if let ip = d.ip { f.append(ScanFact(label: "Address", value: ip.description, mono: true, copies: true)) }
        if let h = d.hostname, !h.isEmpty { f.append(ScanFact(label: "Host name", value: h, mono: true, copies: true)) }
        if let m = d.mac {
            let note = m.isRandomized ? "Private address. The device made this one up to avoid tracking, so its maker is unknown." : nil
            f.append(ScanFact(label: "Hardware address", value: m.description, mono: true, copies: true, note: note))
        }
        if let v = d.vendor { f.append(ScanFact(label: "Maker", value: v, copies: true)) }
        if let m = d.model { f.append(ScanFact(label: "Model", value: m, copies: true)) }
        if let ms = d.latencyMs { f.append(ScanFact(label: "Response time", value: ScanWords.latency(ms))) }
        if let r = d.rssi { f.append(ScanFact(label: "Signal", value: ScanWords.signal(r))) }
        if let n = d.frames { f.append(ScanFact(label: "Transmissions heard", value: n.formatted())) }
        f.append(ScanFact(label: "First seen", value: ScanWords.moment(d.firstSeen)))
        f.append(ScanFact(label: "Last seen", value: ScanWords.moment(d.lastSeen)))
        let found = DiscoverySource.allCases.filter { d.sources.contains($0) }.map { ScanWords.source($0) }
        if !found.isEmpty { f.append(ScanFact(label: "Found by", value: found.joined(separator: ", "))) }
        return f
    }
}

/// Label and value rows in one card. Rows marked `copies` copy their value when tapped.
struct ScanFactTable: View {
    let facts: [ScanFact]
    @State private var copied: String?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                if index > 0 { Divider().overlay(Ink.hair).padding(.leading, 16) }
                if fact.copies { copyRow(fact) } else { row(fact) }
            }
        }
        .card(padding: 0)
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func copyRow(_ fact: ScanFact) -> some View {
        Button {
            UIPasteboard.general.string = fact.value
            copied = fact.id
            UIAccessibility.post(notification: .announcement, argument: "Copied")
        } label: { row(fact) }
            .buttonStyle(.plain)
            .accessibilityHint("Copies this value")
    }

    private func row(_ fact: ScanFact) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        label(fact).lineLimit(1)
                        Spacer(minLength: 0)
                        value(fact).lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        label(fact)
                        value(fact)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if fact.copies { copyIcon(fact) }
            }
            if let note = fact.note {
                Text(note).font(.small).foregroundStyle(Ink.soft).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 48).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func label(_ fact: ScanFact) -> some View {
        Text(fact.label).font(.bodyText).foregroundStyle(fact.value.isEmpty ? Ink.ink : Ink.soft)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder private func value(_ fact: ScanFact) -> some View {
        if !fact.value.isEmpty {
            Text(fact.value).font(fact.mono ? .mono : .bodyText).foregroundStyle(Ink.ink).multilineTextAlignment(.leading)
        }
    }

    private func copyIcon(_ fact: ScanFact) -> some View {
        Image(systemName: copied == fact.id ? "checkmark" : "doc.on.doc").font(.footnote)
            .foregroundStyle(copied == fact.id ? Ink.cobalt : Ink.soft).frame(width: 20).accessibilityHidden(true)
    }
}

/// Up to three stats side by side, stacked at the largest text sizes.
struct ScanStatRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content
    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) { content }.card()
        } else {
            HStack(alignment: .top, spacing: 12) { content }.card()
        }
    }
}

enum ScanWords {
    static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

    static func latency(_ ms: Double) -> String {
        if ms < 1 { return "under 1 ms" }
        return ms < 10 ? String(format: "%.1f ms", ms) : "\(Int(ms.rounded())) ms"
    }

    static func signal(_ rssi: Int) -> String { "\(SignalQuality(rssi: rssi).rawValue), \(rssi) dBm" }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func moment(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today, \(time(date))" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday, \(time(date))" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Maker and kind, leaving out whatever is unknown or already in the name.
    static func about(_ d: NetDevice) -> String? {
        var parts: [String] = []
        if let v = d.vendor, d.displayName != "\(v) device" { parts.append(v) }
        if d.kind != .unknown, d.kind.rawValue != d.displayName { parts.append(d.kind.rawValue) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Friendly names without repeats: several service types mean "Printing".
    static func services(_ types: [String]) -> [String] {
        Set(types.map { Classifier.serviceNames[$0] ?? $0 }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func source(_ s: DiscoverySource) -> String {
        switch s {
        case .bonjour: return "Bonjour announcement"
        case .ping: return "ping reply"
        case .tcp: return "connection test"
        case .dns: return "name lookup"
        case .sensor: return "sensor"
        case .system: return "iOS"
        }
    }
}
