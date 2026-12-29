import SwiftUI
import LankCore

struct SettingsScreen: View {
    var body: some View {
        Page(title: "setup.", seed: 41) {
            LookSection()
            ShortcutSection()
            SensorSection()
            AlertSection()
            DemoSection()
            VisibilitySection()
            AboutSection()
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct SetupSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title)
            VStack(alignment: .leading, spacing: 14) { content }.card()
        }
    }
}

private struct Words: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true) }
}

// MARK: - Sections

private struct LookSection: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Look")
            SlabPicker(options: Appearance.allCases.map { ($0, $0.label) }, selection: $appearance)
        }
    }
}

private struct ShortcutSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        SetupSection(title: "Wi-Fi details") {
            Words("The network's name, signal and channel come from Apple's Shortcuts app, through a shortcut you set up once.")
            LastReading()
            Button("Get a reading") { model.runShortcut() }.buttonStyle(SlabButtonStyle())
            NavigationLink { ShortcutGuide() } label: { Text("Set up the shortcut").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
        }
    }
}

/// When the last reading arrived and what was in it.
struct LastReading: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Label { Text(line).font(.bodyText).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: reading == nil ? "circle.dashed" : "checkmark.circle.fill")
        }
        .foregroundStyle(Ink.ink)
        .accessibilityElement(children: .combine)
    }

    private var reading: WiFiReading? { model.currentReading }

    private var line: String {
        guard let r = reading else { return "No reading yet for this network" }
        let when = Calendar.current.isDateInToday(r.date) ? r.date.formatted(date: .omitted, time: .shortened) : r.date.formatted(date: .abbreviated, time: .shortened)
        var parts: [String] = []
        if let rssi = r.rssi { parts.append("signal \(rssi) dBm") }
        if let ch = r.channel { parts.append("channel \(ch)") }
        let start = "\(model.isDemo ? "Last demo reading" : "Last reading") at \(when)"
        return parts.isEmpty ? start : start + ": " + parts.joined(separator: ", ")
    }
}

private struct SensorSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        SetupSection(title: "Sensor") {
            state
            facts
            button
            Words("Optional. A small Wi-Fi sensor is the only way to see who is connected to networks you haven't joined. Its software hasn't been made yet, so there is nothing to connect for now. Everything on the scan and live screens works without it.")
        }
    }

    private var state: some View {
        Label { Text(AirText.sensor(model.sensor)).font(.bodyBold).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }
            .foregroundStyle(isBlocked ? Ink.alert : Ink.ink)
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var facts: some View {
        if model.sensorBattery != nil || model.sensorFirmware != nil {
            VStack(spacing: 0) {
                if let b = model.sensorBattery { FactRow("Battery", "\(b)%", last: model.sensorFirmware == nil) }
                if let f = model.sensorFirmware { FactRow("Sensor software", f, last: true) }
            }
        }
    }

    @ViewBuilder private var button: some View {
        switch model.sensor {
        case .off, .bluetoothUnavailable, .demo:
            Button { model.connectSensor() } label: { wide(isBlocked ? "Try again" : "Connect a sensor") }.buttonStyle(LineButtonStyle())
        case .searching, .connecting:
            Button { model.disconnectSensor() } label: { wide("Stop looking") }.buttonStyle(LineButtonStyle())
        case .connected:
            Button { model.disconnectSensor() } label: { wide("Disconnect") }.buttonStyle(LineButtonStyle())
        }
    }

    private func wide(_ text: String) -> some View { Text(text).frame(maxWidth: .infinity) }

    private var isBlocked: Bool {
        if case .bluetoothUnavailable = model.sensor { return true }
        return false
    }

    private var symbol: String {
        switch model.sensor {
        case .off: return "circle.dashed"
        case .bluetoothUnavailable: return "exclamationmark.triangle.fill"
        case .searching, .connecting: return "magnifyingglass"
        case .connected: return "checkmark.circle.fill"
        case .demo: return "theatermasks"
        }
    }
}

private struct AlertSection: View {
    @Environment(AppModel.self) private var model
    @State private var asksToForget = false

    var body: some View {
        @Bindable var model = model
        SetupSection(title: "Alerts") {
            Toggle(isOn: $model.alertsEnabled) { Text("New device alerts").font(.bodyBold).foregroundStyle(Ink.ink) }
                .tint(Ink.cobalt).frame(minHeight: 44).disabled(model.isDemo)
            Words("Tells you when a scan finds a device it hasn't seen on that network before. iOS only lets this app scan while it's open, so it can't watch in the background.")
            Button(role: .destructive) { asksToForget = true } label: { Text("Forget known devices").frame(maxWidth: .infinity) }
                .buttonStyle(LineButtonStyle()).disabled(model.isDemo)
                .confirmationDialog("Forget known devices?", isPresented: $asksToForget, titleVisibility: .visible) {
                    Button("Forget all", role: .destructive) { model.forgetKnownDevices() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The next scan of each network starts a fresh list and marks nothing as new. Saved scans stay in the log.")
                }
        }
    }
}

private struct DemoSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let isOn = Binding<Bool>(get: { model.isDemo }, set: { model.setDemo($0) })
        SetupSection(title: "Demo") {
            Toggle(isOn: isOn) { Text("Show demo data").font(.bodyBold).foregroundStyle(Ink.ink) }.tint(Ink.cobalt).frame(minHeight: 44)
            Words("Fills the app with made-up networks and readings, so you can see what a sensor would add. Demo results are always marked.")
        }
    }
}

// MARK: - What the app can see

private struct VisibilitySection: View {
    private enum Reach {
        case works, shortcuts, airport, sensor, never
        var words: String {
            switch self {
            case .works: return "Works"
            case .shortcuts: return "Through Shortcuts"
            case .airport: return "Through AirPort Utility"
            case .sensor: return "Needs a sensor"
            case .never: return "Hidden by iOS"
            }
        }
        var symbol: String {
            switch self {
            case .works: return "checkmark"
            case .shortcuts: return "square.stack.3d.up"
            case .airport: return "doc.on.clipboard"
            case .sensor: return "antenna.radiowaves.left.and.right"
            case .never: return "xmark"
            }
        }
    }

    private let rows: [(String, Reach)] = [
        ("Devices on your network", .works),
        ("Your network's name, signal and channel", .shortcuts),
        ("Nearby networks", .airport),
        ("Hidden networks", .airport),
        ("Clients of other networks", .sensor),
        ("Hardware addresses of devices on your network", .never),
    ]

    var body: some View {
        SetupSection(title: "What this app can see") {
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { i in row(rows[i].0, rows[i].1, last: i == rows.count - 1) }
            }
        }
    }

    private func row(_ name: String, _ reach: Reach, last: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(name).font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Label(reach.words, systemImage: reach.symbol).font(.smallBold).foregroundStyle(reach == .works ? Ink.ink : Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 11).frame(minHeight: 44)
            if !last { Hairline() }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AboutSection: View {
    var body: some View {
        SetupSection(title: "About") {
            FactRow("Version", version, last: true)
            Words("Vendor names from the IEEE registry. Results stay on this iPhone. An active scan asks your network's name server what devices are called.")
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "Unknown"
        guard let build = info?["CFBundleVersion"] as? String else { return short }
        return "\(short) (\(build))"
    }
}
