import SwiftUI
import UIKit
import LankCore

/// The person's own devices, at the top of the Bluetooth screen whether they are heard or not.
struct BluetoothFavourites: View {
    let onOpen: (BluetoothDevice) -> Void
    private let model = BluetoothModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Favourites", trailing: "\(model.present.count.formatted()) of \(model.favourites.count.formatted()) here")
            VStack(spacing: 0) {
                ForEach(model.favourites) { f in
                    Button { onOpen(model.present[f.id] ?? Self.absent(f)) } label: { row(f) }.buttonStyle(.plain)
                    if f.id != model.favourites.last?.id { Hairline().padding(.horizontal, 16) }
                }
            }
            .background(Ink.sheet).overlay(CornerFrame())
        }
    }

    /// Stands in for a device that isn't being heard, so its page can still be opened.
    private static func absent(_ f: BluetoothFavourite) -> BluetoothDevice {
        let last = f.lastHeard ?? .distantPast
        return BluetoothDevice(id: f.id, advert: BluetoothAdvert(), knownName: nil, level: Double(f.lastLevel ?? -100),
                               firstSeen: last, lastSeen: last, nickname: f.name)
    }

    private func row(_ f: BluetoothFavourite) -> some View {
        let device = model.present[f.id]
        return HStack(spacing: 12) {
            Image(systemName: "star.fill").font(.system(size: 18)).foregroundStyle(device == nil ? Ink.hair : Ink.cobalt).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(f.name).font(.bodyBold).foregroundStyle(Ink.ink).lineLimit(2).multilineTextAlignment(.leading)
                    if f.alerts { Image(systemName: "bell.fill").font(.small).foregroundStyle(Ink.soft).accessibilityLabel("Alerts on") }
                }
                Text(status(f, device)).font(.small).foregroundStyle(Ink.soft).monospacedDigit().lineLimit(2).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 8)
            if let device { SignalBars(rssi: device.rssi) }
            Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func status(_ f: BluetoothFavourite, _ device: BluetoothDevice?) -> String {
        if let device {
            let values = device.advert.readings.prefix(2).map(\.value)
            return values.isEmpty ? "Here now, \(device.rssi) dBm" : "Here now, " + values.joined(separator: ", ")
        }
        guard let last = f.lastHeard else { return "Not heard yet" }
        return "Last heard \(last.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// Adds a device to the favourites, names it and turns its alerts on.
struct BluetoothKeepCard: View {
    let device: BluetoothDevice
    private let model = BluetoothModel.shared
    @State private var naming = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Favourite")
            VStack(alignment: .leading, spacing: 14) {
                if let f = model.favourite(device.id) {
                    Text(f.name).font(.head).foregroundStyle(Ink.ink)
                    Toggle(isOn: Binding(get: { f.alerts }, set: { model.setAlerts($0, for: f.id) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tell me when it comes or goes").font(.bodyBold).foregroundStyle(Ink.ink)
                            Text("Works on every screen while LankAlyzer is open and Bluetooth is started. Leaving takes about 45 seconds to notice.")
                                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Ink.cobalt).frame(minHeight: 44)
                    HStack(spacing: 10) {
                        Button("Rename") { draft = f.name; naming = true }.buttonStyle(LineButtonStyle())
                        Button("Remove", role: .destructive) { model.removeFavourite(f.id) }.buttonStyle(LineButtonStyle())
                    }
                } else {
                    Text("Give it your own name, keep it at the top of the list and get told when it comes or goes.")
                        .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                    Button { draft = device.sharedName ?? ""; naming = true } label: { Label("Add to favourites", systemImage: "star") }.buttonStyle(LineButtonStyle())
                }
                Text("Some devices change their address to protect privacy. Then they show up as new, and you have to add them again.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
        .alert("Name this device", isPresented: $naming) {
            TextField("Name", text: $draft)
            Button("Save") { model.keep(device, as: draft) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Sensor values as they arrive. Nothing is asked for.
struct BluetoothReadingsCard: View {
    let device: BluetoothDevice

    var body: some View {
        let lines = device.advert.readings
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Live readings", trailing: device.lastSeen.formatted(date: .omitted, time: .standard))
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .topLeading)], alignment: .leading, spacing: 14) {
                    ForEach(lines, id: \.label) { Stat(label: $0.label, value: $0.value) }
                }
                Text("The device broadcasts these for anyone to hear. LankAlyzer didn't connect to it.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
    }
}

/// Slides in at the top of any screen when a watched favourite comes or goes.
struct BluetoothNotices: View {
    private let model = BluetoothModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let notice = model.notices.first
        VStack {
            if let notice {
                Button { model.dismissNotice(notice.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: notice.isArrival ? "arrow.down.right.circle.fill" : "arrow.up.right.circle.fill").font(.title3).accessibilityHidden(true)
                        Text(notice.text).font(.bodyBold).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "xmark").font(.smallBold).accessibilityHidden(true)
                    }
                    .foregroundStyle(Ink.onInk).padding(16).background(SlabShape().fill(Ink.ink)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("Closes this message")
                .padding(.horizontal, 12).padding(.top, 4)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: notice?.id)
        .task(id: notice?.id) {
            guard let notice else { return }
            UINotificationFeedbackGenerator().notificationOccurred(notice.isArrival ? .success : .warning)
            UIAccessibility.post(notification: .announcement, argument: notice.text)
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { model.dismissNotice(notice.id) }
        }
    }
}
