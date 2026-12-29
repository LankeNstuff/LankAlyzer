import SwiftUI
import LankCore
import UniformTypeIdentifiers

/// Listing nearby networks with nothing but the iPhone: scan in Apple's AirPort Utility, copy, paste here.
struct NearbyScanGuide: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Display("nearby.", size: 46)
                    Ticks(seed: 47)
                    Text("Apple's free AirPort Utility app is allowed to list nearby networks, which other apps aren't. It finds networks you haven't joined, without their password. Scan there, then paste the results here.")
                        .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                }
                steps
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle("Bring it here")
                    VStack(alignment: .leading, spacing: 14) { PasteScan { dismiss() } }.card()
                }
                Text("Each paste replaces the last one. Hidden networks are included, but without their names. The list doesn't say how a network is secured or who is connected to it. Wording can differ slightly between iOS versions.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 47))
        .navigationTitle("Nearby networks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 20) {
            GuideStep(number: 1, title: "Get AirPort Utility", text: "It's made by Apple and free. You don't need an AirPort router.") {
                Button {
                    if let url = URL(string: "https://apps.apple.com/app/id427276530") { openURL(url) }
                } label: { Label("Open the App Store", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(LineButtonStyle())
            }
            Hairline()
            GuideStep(number: 2, title: "Turn on its scanner", text: "In the Settings app, open Apps, then AirPort Utility, and turn on Wi-Fi Scanner. You only do this once.") { EmptyView() }
            Hairline()
            GuideStep(number: 3, title: "Scan", text: "Open AirPort Utility, tap Wi-Fi Scan, then Scan. Give it about 30 seconds, walking around if you like, then stop it.") { EmptyView() }
            Hairline()
            GuideStep(number: 4, title: "Copy the results", text: "Tap the share button and choose Copy. If there is no Copy, save it to Files instead.") { EmptyView() }
        }
        .card()
    }
}

/// Apple's paste button, which reads the clipboard only when tapped and so needs no permission prompt.
struct PasteScan: View {
    @Environment(AppModel.self) private var model
    var onImported: () -> Void = {}
    @State private var failed = false
    @State private var choosingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PasteButton(payloadType: String.self) { items in
                let text = items.joined(separator: "\n")
                Task { @MainActor in bring(text) }
            }
            .buttonBorderShape(.roundedRectangle(radius: 0)).tint(Ink.ink).controlSize(.large)
            .accessibilityHint("Imports a scan copied from AirPort Utility")
            Button { choosingFile = true } label: { Label("Choose a saved file", systemImage: "folder") }
                .buttonStyle(LineButtonStyle())
                .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.text, .commaSeparatedText, .data]) { result in
                    guard case let .success(url) = result else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    bring((try? Data(contentsOf: url)).map { String(decoding: $0.prefix(20_000_000), as: UTF8.self) } ?? "")
                }
            if failed {
                Label("No networks found in what you pasted. Copy the results from AirPort Utility and try again.", systemImage: "exclamationmark.triangle.fill")
                    .font(.smallBold).foregroundStyle(Ink.alert).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension PasteScan {
    func bring(_ text: String) {
        let n = model.importAirScan(text)
        failed = n == 0
        if n > 0 { onImported() }
    }
}

/// Says plainly what is and isn't possible with a network you haven't joined.
struct AccessCard: View {
    let ap: AccessPoint
    let hasSensor: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("What you can do")
            VStack(alignment: .leading, spacing: 14) {
                Text("Without joining").font(.head).foregroundStyle(Ink.ink)
                line(true, "See its router address, signal and channel.")
                line(true, "Find the router: the signal gets stronger as you get closer.\(hasSensor ? "" : " Scan again from another spot to compare.")")
                line(true, "Check whether it crowds your own network, on the Channels tab.")
                if ap.isHidden && ap.ssid == nil {
                    line(hasSensor, hasSensor ? "Learn its hidden name when a device joins it." : "Learn its hidden name. That needs a sensor.")
                }
                line(hasSensor, hasSensor ? "See which devices are talking to it." : "See which devices are connected. That needs a sensor.")
                line(false, "Use its internet, look inside it or read its traffic.")
                Hairline()
                Text("To scan the devices on it").font(.head).foregroundStyle(Ink.ink)
                Text(joining).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
    }

    private var joining: String {
        switch ap.security {
        case .open, .owe:
            return "This network has no password. If you're allowed to use it, join it in the Settings app, then run a scan here. Public networks often stop devices from seeing each other, so you may find very little."
        case .unknown:
            return "Join it in the Settings app first, then run a scan here. If it shows a padlock there, you need the password from its owner."
        default:
            return "You need the password from its owner. Join it in the Settings app, then run a scan here."
        }
    }

    private func line(_ ok: Bool, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: ok ? "checkmark" : "xmark").font(.smallBold).foregroundStyle(ok ? Ink.cobalt : Ink.soft).frame(width: 18)
                .accessibilityLabel(ok ? "You can" : "You can't")
            Text(text).font(.bodyText).foregroundStyle(ok ? Ink.ink : Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Points out a same-named network from another maker, without calling it an attack.
struct TwinNote: View {
    let twins: [AccessPoint]
    var body: some View {
        if let t = twins.first {
            VStack(alignment: .leading, spacing: 8) {
                Label("Another router uses this name", systemImage: "square.on.square").font(.head).foregroundStyle(Ink.ink)
                Text("\(t.vendor ?? "Another maker")'s router at \(t.bssid.description) has the same name but a different maker. That is often just an extender. If you don't recognise it, don't join it: a fake network can copy a real one's name.")
                    .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
    }
}
