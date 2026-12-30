import SwiftUI
import UIKit
import LankCore

/// What can be done with one Bluetooth device from here, and what can't.
struct BluetoothActions: View {
    let device: BluetoothDevice

    private let model = BluetoothModel.shared
    @State private var confirming = false
    @State private var copied = false

    private var visit: BluetoothVisit? { model.visit?.id == device.id ? model.visit : nil }
    private var isLive: Bool { visit?.isLive == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("What you can do")
            VStack(alignment: .leading, spacing: 0) {
                item("location.fill", "Find it", "Follow Warmer and Colder above.") { EmptyView() }
                Hairline()
                connectItem
                Hairline()
                ringItem
                Hairline()
                item("doc.on.doc", "Copy its details", "Name, maker, signal and anything it told you.") {
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = summary
                        copied = true
                    }
                    .buttonStyle(LineButtonStyle())
                }
                if let tip {
                    Hairline()
                    item("app.badge", tip.title, tip.text) { EmptyView() }
                }
            }
            .padding(.horizontal, 16).background(Ink.sheet).overlay(CornerFrame())
            if let visit, !visit.details.isEmpty || !visit.offers.isEmpty || visit.otherOffers > 0 { answers(visit) }
            Text("Apps can't see its messages, files or sound, or use it without its agreement.")
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .onChange(of: connectText) { _, now in
            if visit != nil { UIAccessibility.post(notification: .announcement, argument: now) }
        }
    }

    // MARK: Connect

    private var connectItem: some View {
        item("link", "Connect and read details", connectText) {
            if isLive {
                Button("Disconnect") { model.disconnect("Disconnected.") }.buttonStyle(LineButtonStyle())
            } else if device.advert.isConnectable != false {
                Button("Connect") { confirming = true }.buttonStyle(LineButtonStyle())
                    .confirmationDialog("Connect to \(device.displayName)?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Connect") { model.connect(device.id) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Only connect to a device that's yours or that you may use. If iOS asks to pair, cancel unless you want that.")
                    }
            }
        }
    }

    private var connectText: String {
        switch visit?.stage {
        case .connecting: return "Connecting."
        case .reading: return "Connected. Reading what it shares."
        case .open: return visit?.details.isEmpty == true ? "Connected, but it doesn't share any details." : "Connected. Its details are below."
        case .ended(let reason) where !reason.isEmpty: return reason
        default:
            return device.advert.isConnectable == false
                ? "This device only broadcasts. It doesn't accept connections."
                : "Asks for its model, battery and sensor values. Many devices refuse."
        }
    }

    // MARK: Ring

    private var ringItem: some View {
        item("bell.fill", "Make it beep", ringText) {
            if isLive, let visit, visit.canRing {
                Button(visit.isRinging ? "Stop" : "Beep") { model.ring(!visit.isRinging) }.buttonStyle(LineButtonStyle())
            }
        }
    }

    private var ringText: String {
        guard let visit, visit.isLive else {
            return device.advert.isConnectable == false ? "Not possible, because it doesn't accept connections." : "Some trackers and tags can. Connect first to find out."
        }
        if visit.isRinging { return "Asked it to beep or flash. Stops after 15 seconds." }
        if visit.canRing { return "This device has an alert you can set off." }
        return visit.stage == .open ? "This device doesn't offer it." : "Checking."
    }

    // MARK: Tip

    private var tip: (title: String, text: String)? {
        switch device.advert.kind {
        case .smartTag: return ("Use Samsung's app", "Only the SmartThings app can control this tag, and it needs a Samsung phone.")
        case .tile: return ("Use the Tile app", "If the tracker is yours, the Tile app can ring it.")
        case .fastPair, .input: return ("Use it with this iPhone", "Pair it under Bluetooth in the Settings app. Put it in pairing mode first.")
        case .heartRate, .cycling: return ("Use a fitness app", "If the sensor is yours, a fitness app can show its readings.")
        case .environment, .beacon, .googleServices, nil: return nil
        }
    }

    // MARK: Pieces

    private func answers(_ visit: BluetoothVisit) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("What it told you").padding(.top, 8)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visit.details, id: \.label) { line in
                    FactRow(line.label, line.value, last: line == visit.details.last && offers(visit) == nil)
                }
                if let offers = offers(visit) { FactRow("Offers", offers, last: true) }
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(Ink.sheet).overlay(CornerFrame())
        }
    }

    private func offers(_ visit: BluetoothVisit) -> String? {
        var parts = visit.offers
        if visit.otherOffers > 0 { parts.append("\(visit.otherOffers) only its own app understands") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func item<Action: View>(_ symbol: String, _ title: String, _ text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Ink.ink).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.bodyBold).foregroundStyle(Ink.ink)
                    Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                action()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
    }

    private var summary: String {
        var lines = ["Name: \(device.sharedName ?? "Not shared")", "Maker: \(device.advert.maker ?? "Unknown")"]
        if let kind = device.advert.kind { lines.append("Likely kind: \(kind.label)") }
        lines += device.advert.readings.map { "\($0.label): \($0.value)" }
        lines.append("Signal: \(device.rssi) dBm")
        lines.append("Last heard: \(device.lastSeen.formatted(date: .abbreviated, time: .standard))")
        if let visit {
            lines += visit.details.map { "\($0.label): \($0.value)" }
            if let offers = offers(visit) { lines.append("Offers: \(offers)") }
        }
        return lines.joined(separator: "\n")
    }
}
