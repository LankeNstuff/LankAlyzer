import SwiftUI
import UIKit
import LankCore

/// Helps to find one Bluetooth device by its signal, and lists what else can be done with it.
struct BluetoothDetail: View {
    /// As it was when the row was tapped. Newer data comes from the model.
    let device: BluetoothDevice

    private let model = BluetoothModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ticks = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.state == .scanning {
                    finder
                    if !current.advert.readings.isEmpty { BluetoothReadingsCard(device: current) }
                    BluetoothActions(device: current)
                } else {
                    BluetoothStateNote(state: model.state)
                }
                BluetoothKeepCard(device: current)
                BluetoothFacts(device: current)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 29))
        .navigationTitle(current.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear {
            model.follow(device)
            model.show("finder", sceneActive: scenePhase == .active)
        }
        .onDisappear {
            model.hide("finder")
            model.unfollow(device.id)
        }
        .onChange(of: scenePhase) { _, phase in
            model.setSceneActive(phase == .active)
            // Not on .inactive, which is also what an iOS pairing question causes.
            if phase == .background { model.disconnect("Disconnected because you left the app.") }
        }
        .onChange(of: word) { _, now in UIAccessibility.post(notification: .announcement, argument: now.rawValue) }
        .task(id: isTicking) { await tick() }
    }

    private var current: BluetoothDevice {
        if let d = model.followed, d.id == device.id { return d }
        return device
    }
    private var word: SignalFollower.Word { model.follower?.word ?? .listening }
    private var isLost: Bool { word == .lost }

    // MARK: Finder

    @ViewBuilder private var finder: some View {
        SkyBanner(seed: 29, active: !isLost && !reduceMotion, minHeight: 190) {
            SlabLabel(text: word.rawValue, size: 44).accessibilityAddTraits(.updatesFrequently)
        }
        VStack(alignment: .leading, spacing: 16) {
            level
            SignalTrail(samples: model.follower?.samples ?? [], end: model.follower?.now ?? Date())
            Text(hint).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            Hairline()
            Toggle(isOn: $ticks) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vibrate").font(.bodyBold).foregroundStyle(Ink.ink)
                    Text("Ticks get faster as the signal grows.").font(.small).foregroundStyle(Ink.soft)
                }
            }
            .tint(Ink.cobalt).frame(minHeight: 44)
        }
        .card()
    }

    private var level: some View {
        let rssi = current.rssi
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(rssi)").font(.display(56)).tracking(-2.5).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                Text("dBm").font(.head)
                Spacer(minLength: 8)
                Text(isLost ? "Last heard" : SignalQuality(rssi: rssi).rawValue).font(.bodyBold)
            }
            .foregroundStyle(isLost ? Ink.soft : Ink.ink)
            Rectangle().fill(Ink.faint).frame(height: 14)
                .overlay {
                    Rectangle().fill(isLost ? Ink.hair : Ink.ink)
                        .scaleEffect(x: max(0.01, CGFloat(SignalQuality.fraction(rssi: rssi))), anchor: .leading)
                        .animation(reduceMotion ? nil : .linear(duration: 0.3), value: rssi)
                }
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isLost ? "Last signal" : "Signal")
        .accessibilityValue("\(SignalQuality(rssi: rssi).rawValue), \(rssi) dBm")
    }

    private var hint: String {
        isLost
            ? "Nothing heard for 10 seconds. It may be out of range, switched off, or using a new made-up address, which makes it show up as a new device."
            : "Walk slowly and pause now and then. Signal is a rough guide, because walls and bodies change it."
    }

    // MARK: Haptics

    private var isTicking: Bool { ticks && scenePhase == .active && model.state == .scanning && !isLost }

    /// Ends by itself when the view goes away, the app leaves the front or the signal is lost.
    private func tick() async {
        guard isTicking else { return }
        let haptic = UIImpactFeedbackGenerator(style: .light)
        while !Task.isCancelled {
            haptic.impactOccurred()
            haptic.prepare()
            // From 1.4 seconds apart when far away to an eighth of a second up close.
            let near = SignalQuality.fraction(rssi: current.rssi)
            try? await Task.sleep(for: .milliseconds(Int(1400 - 1275 * near)))
        }
    }
}

/// The last minute of signal as one line, newest on the right.
private struct SignalTrail: View {
    let samples: [SignalFollower.Sample]
    let end: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Last minute").font(.small).foregroundStyle(Ink.soft)
            Canvas { ctx, size in
                var line = Path(), last: Date?
                for s in samples {
                    let age: Double = end.timeIntervalSince(s.date) / SignalFollower.window
                    let height: Double = min(max((s.level + 100) / 70, 0), 1)
                    let p = CGPoint(x: size.width * CGFloat(1 - age), y: 1.5 + (size.height - 3) * CGFloat(1 - height))
                    // Leave a gap where nothing was heard.
                    if let l = last, s.date.timeIntervalSince(l) < 5 { line.addLine(to: p) } else { line.move(to: p) }
                    last = s.date
                }
                ctx.stroke(line, with: .color(Ink.cobalt), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 56)
            Rectangle().fill(Ink.hair).frame(height: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Signal over the last minute")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        let levels = samples.map(\.level)
        guard let low = levels.min(), let high = levels.max() else { return "Nothing heard yet" }
        return "Between \(Int(low.rounded())) and \(Int(high.rounded())) dBm"
    }
}

private struct BluetoothFacts: View {
    let device: BluetoothDevice

    var body: some View {
        let ad = device.advert
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Facts")
            VStack(alignment: .leading, spacing: 0) {
                FactRow("Name", device.sharedName ?? "Not shared")
                FactRow("Maker", ad.maker ?? "Unknown")
                if let kind = ad.kind { FactRow("Likely kind", kind.label) }
                if let open = ad.isConnectable { FactRow("Accepts connections", open ? "Yes" : "No") }
                if let power = ad.txPower { FactRow("Sending power", "\(power) dBm") }
                if !ad.services.isEmpty { FactRow("Service codes", codes(ad.services)) }
                FactRow("First heard", device.firstSeen.formatted(date: .omitted, time: .standard))
                FactRow("Last heard", device.lastSeen.formatted(date: .omitted, time: .standard), last: true)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(Ink.sheet).overlay(CornerFrame())
            Text("All of this comes from what the device broadcasts, so it can be incomplete or wrong. iOS hides its real address.")
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func codes(_ ids: [UInt16]) -> String {
        let shown = ids.prefix(6).map { id in
            let hex = String(id, radix: 16, uppercase: true)
            return String(repeating: "0", count: 4 - hex.count) + hex
        }
        return shown.joined(separator: ", ") + (ids.count > 6 ? " and \(ids.count - 6) more" : "")
    }
}
