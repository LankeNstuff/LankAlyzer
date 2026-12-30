import SafariServices
import SwiftUI
import UIKit
import LankCore

/// Icon, title, one line of text and an optional button. Used for every action on Wi-Fi and Bluetooth devices.
struct ActionRow<Action: View>: View {
    let symbol: String, title: String, text: String
    @ViewBuilder var action: Action
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Ink.ink).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.bodyBold).foregroundStyle(Ink.ink)
                    Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                action
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
    }
}
extension ActionRow where Action == EmptyView {
    init(symbol: String, title: String, text: String) { self.init(symbol: symbol, title: title, text: text) { EmptyView() } }
}

/// "Passive" or "Active", and what that means here.
struct ActionHeader: View {
    let title: String, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title)
            Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    func actionCard() -> some View {
        padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading).background(Ink.sheet).overlay(CornerFrame())
    }
}

/// Copies a text and says so for a moment.
struct CopyButton: View {
    let title: String, text: String
    @State private var copied = false
    var body: some View {
        Button(copied ? "Copied" : title) { UIPasteboard.general.string = text; copied = true }
            .buttonStyle(LineButtonStyle())
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
    }
}

/// Apple's own browser view, so passwords typed there never reach LankAlyzer.
struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ v: SFSafariViewController, context: Context) {}
}

// MARK: - Passive

/// Everything that can be done with what is already known. The device never hears about it.
struct DevicePassive: View {
    let device: NetDevice
    let networkKey: String?
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let notes = device.openPorts.compactMap { p in PortNotes.note(p).map { (port: p, text: $0) } }
        VStack(alignment: .leading, spacing: 12) {
            ActionHeader(title: "Passive", text: "Uses what is already known. Nothing is sent to this device.")
            VStack(alignment: .leading, spacing: 0) {
                ActionRow(symbol: "calendar", title: "When it was here", text: past)
                Hairline()
                ActionRow(symbol: "doc.on.doc", title: "Copy or share its details", text: "Name, address, maker, services and open ports.") {
                    HStack(spacing: 10) {
                        CopyButton(title: "Copy", text: summary)
                        ShareLink(item: summary) { Text("Share") }.buttonStyle(LineButtonStyle())
                    }
                }
                if let search {
                    Hairline()
                    ActionRow(symbol: "magnifyingglass", title: "Look it up online", text: "Searches DuckDuckGo for \"\(search.words)\". Nothing else is sent.") {
                        Button("Search") { openURL(search.url) }.buttonStyle(LineButtonStyle())
                    }
                }
                if !notes.isEmpty {
                    Hairline()
                    ActionRow(symbol: "lock.open", title: "Worth checking", text: "Things its open ports can mean.") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(notes, id: \.port) { n in
                                Text("\(Classifier.portName(n.port)): \(n.text)").font(.small).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if !device.isSelf && !device.isGateway {
                    Hairline()
                    ActionRow(symbol: "hand.raised", title: "Block it", text: blocking) {
                        if let id = device.mac?.description ?? device.ip?.description { CopyButton(title: "Copy \(id)", text: id) }
                    }
                }
            }
            .actionCard()
        }
    }

    private var past: String {
        guard let key = networkKey, let p = DevicePast(device, history: model.history, networkKey: key) else {
            return "It shows too little about itself to recognise it in earlier scans."
        }
        guard p.seen > 0, let first = p.first, let last = p.last else { return "Not in any saved scan yet." }
        return "In \(p.seen) of \(p.scans) saved scans of this network. First on \(first.formatted(date: .abbreviated, time: .shortened)), last on \(last.formatted(date: .abbreviated, time: .shortened))."
    }

    private var blocking: String {
        "Only the router can do this. Open the router's settings page, look for something like Access control or Blocked devices, and pick this one."
    }

    /// Maker and model only. A device's own name can contain someone's name.
    private var search: (words: String, url: URL)? {
        let words = [device.vendor, device.model].compactMap { $0 }.joined(separator: " ")
        guard !words.isEmpty, var c = URLComponents(string: "https://duckduckgo.com/") else { return nil }
        c.queryItems = [URLQueryItem(name: "q", value: words)]
        return c.url.map { (words, $0) }
    }

    private var summary: String {
        var lines = [device.nickname ?? device.displayName, "Kind: \(device.kind.rawValue)"]
        if let v = device.ip { lines.append("Address: \(v)") }
        if let v = device.hostname { lines.append("Host name: \(v)") }
        if let v = device.mac { lines.append("Hardware address: \(v)") }
        if let v = device.vendor { lines.append("Maker: \(v)") }
        if let v = device.model { lines.append("Model: \(v)") }
        let services = ScanWords.services(device.services)
        if !services.isEmpty { lines.append("Services: \(services.joined(separator: ", "))") }
        if !device.openPorts.isEmpty { lines.append("Open ports: \(device.openPorts.map { Classifier.portName($0) }.joined(separator: ", "))") }
        lines.append("Last seen: \(device.lastSeen.formatted(date: .abbreviated, time: .shortened))")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Active

/// Everything that contacts the device.
struct DeviceActive<Check: View>: View {
    let device: NetDevice
    @ViewBuilder var check: Check
    @Environment(AppModel.self) private var model
    @State private var page: DeviceLink?
    @State private var failed: DeviceLink?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ActionHeader(title: "Active", text: "Contacts this device over Wi-Fi. Only do this with devices that are yours or that you may use.")
            check
            if model.isDemo {
                Text("The demo's devices aren't real, so there is nothing to open or control.").font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            } else {
                links
                DeviceWatchCard(device: device)
                DeviceControls(device: device)
            }
        }
        .sheet(item: $page) { link in
            if let url = URL(string: link.address) { SafariPage(url: url).ignoresSafeArea() }
        }
    }

    private var links: some View {
        let all = DeviceLink.list(for: device)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(all) { link in
                ActionRow(symbol: link.symbol, title: link.title, text: failed == link ? "No app on this iPhone opens it. The address is copied." : link.text) {
                    if link.address.hasPrefix("smb:") {
                        CopyButton(title: "Copy address", text: link.address)
                    } else {
                        Button("Open") { open(link) }.buttonStyle(LineButtonStyle())
                    }
                }
                if link != all.last { Hairline() }
            }
        }
        .actionCard()
    }

    private func open(_ link: DeviceLink) {
        guard !link.isWebPage else { page = link; return }
        guard let url = URL(string: link.address) else { return }
        UIApplication.shared.open(url) { done in
            if !done {
                UIPasteboard.general.string = link.address
                failed = link
            }
        }
    }
}

/// Asks the device again every two seconds and shows when it answered.
private struct DeviceWatchCard: View {
    let device: NetDevice
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOn = false
    @State private var samples: [Sample] = []

    struct Sample: Equatable { let date: Date, isHere: Bool, ms: Double? }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ActionRow(symbol: "waveform.path.ecg", title: "Watch it", text: isOn ? "Asking every 2 seconds." : "Shows live whether it's online and how fast it answers.") {
                if !samples.isEmpty { results }
                Button(isOn ? "Stop" : samples.isEmpty ? "Start" : "Start again") {
                    if !isOn { samples = [] }
                    isOn.toggle()
                }
                .buttonStyle(LineButtonStyle())
            }
        }
        .actionCard()
        .task(id: isOn && scenePhase == .active) { await watch() }
    }

    private var results: some View {
        let last = samples.last, delays = samples.compactMap(\.ms).sorted()
        let share = Double(samples.filter(\.isHere).count) / Double(max(samples.count, 1)) * 100
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: last?.isHere == true ? "checkmark.circle.fill" : "xmark.circle").accessibilityHidden(true)
                Text(last?.isHere == true ? "Online" : "No answer").font(.head)
            }
            .foregroundStyle(last?.isHere == true ? Ink.ink : Ink.alert)
            Canvas { ctx, size in
                // Two minutes, newest on the right.
                let top = max(20, (delays.last ?? 20) * 1.15), end = last?.date ?? Date()
                var line = Path(), previous: Sample?
                for s in samples {
                    let x = size.width * CGFloat(1 - end.timeIntervalSince(s.date) / 120)
                    if let ms = s.ms {
                        let p = CGPoint(x: x, y: 2 + (size.height - 12) * CGFloat(1 - ms / top))
                        if let q = previous, q.ms != nil, s.date.timeIntervalSince(q.date) < 8 { line.addLine(to: p) } else { line.move(to: p); line.addLine(to: CGPoint(x: p.x + 0.5, y: p.y)) }
                    }
                    if !s.isHere { ctx.fill(Path(CGRect(x: x - 2, y: size.height - 6, width: 4, height: 6)), with: .color(Ink.alert)) }
                    previous = s
                }
                ctx.stroke(line, with: .color(Ink.cobalt), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 64).overlay(alignment: .bottom) { Rectangle().fill(Ink.hair).frame(height: 1) }
            .accessibilityLabel("Response time over the last two minutes")
            HStack(alignment: .top, spacing: 10) {
                Stat(label: "Answered", value: "\(Int(share.rounded()))%")
                Stat(label: "Now", value: last?.ms.map { ScanWords.latency($0) } ?? "None")
                Stat(label: "Typical", value: delays.isEmpty ? "None" : ScanWords.latency(delays[delays.count / 2]))
            }
            if last?.isHere == true, last?.ms == nil {
                Text("It ignores ping but answers in another way, so there is no response time.").font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func watch() async {
        guard isOn, scenePhase == .active, let ip = device.ip else { return }
        let prober = Prober(interface: model.monitor.interface)
        let doors = device.openPorts.isEmpty ? Prober.sweepPorts : Array(device.openPorts.prefix(3))
        while !Task.isCancelled {
            guard model.realLink?.subnet.contains(ip) == true else { isOn = false; return }
            let ms = await prober.ping(ip, timeout: 1)
            var isHere = ms != nil
            if !isHere, !Task.isCancelled { isHere = await prober.tcpProbe(doors.map { (ip: ip, port: $0) }, timeout: 0.8)[ip]?.isEmpty == false }
            if Task.isCancelled { return }
            samples.append(Sample(date: Date(), isHere: isHere, ms: ms))
            samples.removeAll { Date().timeIntervalSince($0.date) > 120 }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

// MARK: - Controls

private struct DeviceControls: View {
    let device: NetDevice
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var board = GadgetBoard()
    @State private var asking = false

    private var isAllowed: Bool { GadgetBoard.allowed.contains(device.id) || model.label(for: device)?.isTrusted == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                ActionRow(symbol: "av.remote", title: "Control it", text: text) {
                    Button { if isAllowed { look() } else { asking = true } } label: {
                        HStack(spacing: 8) {
                            if board.phase == .looking { ProgressView() }
                            Text(board.phase == .looking ? "Looking" : board.phase == .done ? "Look again" : "Find controls")
                        }
                    }
                    .buttonStyle(LineButtonStyle()).disabled(board.phase == .looking || model.isScanning)
                    .confirmationDialog("Control \(device.nickname ?? device.displayName)?", isPresented: $asking, titleVisibility: .visible) {
                        Button("I may control it") { GadgetBoard.allowed.insert(device.id); look() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("On shared Wi-Fi this can be someone else's TV, speaker or light. Only go on if it's yours or you have permission.")
                    }
                }
            }
            .actionCard()
            ForEach(board.gadgets, id: \.id) { GadgetCard(gadget: $0, board: board) }
        }
        .task(id: board.phase == .done && scenePhase == .active) {
            guard board.phase == .done, scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { await board.refresh() }
            }
        }
        .onDisappear { board.close() }
    }

    private var text: String {
        switch board.phase {
        case .idle: return "Finds out whether it's a TV, speaker, printer, light, plug or router that this app can control or read."
        case .looking: return "Asking what it understands. This takes a few seconds."
        case .done:
            if !board.gadgets.isEmpty { return "Found \(ScanWords.count(board.gadgets.count, "way", "ways")) to control or read it." }
            if device.services.contains(where: { $0.hasPrefix("_hap.") || $0.hasPrefix("_matter") || $0.hasPrefix("_homekit") }) { return "It only takes commands from Apple's Home app or its own app." }
            return "None found. It may only work with its own app, or be asleep."
        }
    }

    private func look() {
        guard let ip = device.ip, model.realLink?.subnet.contains(ip) == true else { return }
        Task { await board.look(at: ip) }
    }
}

/// Draws whatever a gadget says it can do.
private struct GadgetCard: View {
    let gadget: any Gadget
    let board: GadgetBoard

    var body: some View {
        let s = board.states[gadget.id], isBusy = board.busy.contains(gadget.id)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(gadget.title).font(.head).foregroundStyle(Ink.ink).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if isBusy { ProgressView().accessibilityLabel("Working") }
            }
            if let trouble = board.troubles[gadget.id] {
                Label(trouble, systemImage: "exclamationmark.triangle").font(.small).foregroundStyle(Ink.alert).fixedSize(horizontal: false, vertical: true)
            }
            if let s {
                if let p = s.pairing { pairing(p, isBusy) }
                if let m = s.media { media(m) }
                if let v = s.volume { volume(v, s.isMuted) }
                if !s.keys.isEmpty { RemotePad { k in send(.key(k)) } }
                if !s.apps.isEmpty { apps(s.apps) }
                ForEach(s.switches) { SwitchRow(item: $0, send: send) }
                if let p = s.printer { PrinterStatus(status: p) }
                if !s.facts.isEmpty { facts(s.facts) }
                if let note = s.note { Text(note).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .card()
    }

    private func send(_ c: GadgetCommand) { Task { await board.perform(c, on: gadget) } }

    private func pairing(_ p: GadgetState.Pairing, _ isBusy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(p.text).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            Button(isBusy ? "Waiting" : p.button) { send(.pair) }.buttonStyle(LineButtonStyle()).disabled(isBusy)
        }
    }

    private func media(_ m: GadgetState.Media) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title ?? (m.isPlaying ? "Playing" : "Not playing")).font(.bodyBold).foregroundStyle(Ink.ink).lineLimit(2)
                if let a = m.artist { Text(a).font(.small).foregroundStyle(Ink.soft).lineLimit(1) }
            }
            HStack(spacing: 10) {
                if m.canSkip { icon("backward.fill", "Previous") { send(.previous) } }
                icon(m.isPlaying ? "pause.fill" : "play.fill", m.isPlaying ? "Pause" : "Play") { send(m.isPlaying ? .pause : .play) }
                icon("stop.fill", "Stop") { send(.stop) }
                if m.canSkip { icon("forward.fill", "Next") { send(.next) } }
            }
        }
    }

    private func volume(_ v: Int, _ muted: Bool?) -> some View {
        HStack(spacing: 12) {
            if let muted { icon(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "Turn sound on" : "Mute") { send(.mute(!muted)) } }
            LevelSlider(label: "Volume", value: v) { send(.volume($0)) }
        }
    }

    private func apps(_ all: [GadgetState.App]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) { ForEach(all) { a in Button(a.name) { send(.launch(a.id)) }.buttonStyle(LineButtonStyle()).lineLimit(1) } }
        }
        .scrollIndicators(.hidden)
    }

    private func facts(_ all: [GadgetState.Fact]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(all.enumerated()), id: \.offset) { i, f in FactRow(f.label, f.value, last: i == all.count - 1) }
        }
    }

    private func icon(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(minWidth: 20) }.buttonStyle(LineButtonStyle()).accessibilityLabel(name)
    }
}

/// Sends its value when the finger lifts, and follows the device otherwise.
private struct LevelSlider: View {
    let label: String, value: Int
    let onSet: (Int) -> Void
    @State private var draft: Double?

    var body: some View {
        let shown = draft ?? Double(value)
        HStack(spacing: 12) {
            Slider(value: Binding(get: { shown }, set: { draft = $0 }), in: 0 ... 100) { isEditing in
                if !isEditing, let d = draft { onSet(Int(d.rounded())) }
            }
            .tint(Ink.cobalt).accessibilityLabel(label)
            Text("\(Int(shown.rounded()))%").font(.small).foregroundStyle(Ink.ink).monospacedDigit().frame(minWidth: 44, alignment: .trailing).accessibilityHidden(true)
        }
        .onChange(of: value) { draft = nil }
        // Lets go of a value the device didn't take.
        .task(id: draft) {
            guard draft != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { draft = nil }
        }
    }
}

private struct SwitchRow: View {
    let item: GadgetState.Switch
    let send: (GadgetCommand) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { item.isOn }, set: { send(.turn(item.id, $0)) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.bodyBold).foregroundStyle(Ink.ink)
                    if !item.isReachable { Text("Can't be reached right now").font(.small).foregroundStyle(Ink.soft) }
                }
            }
            .tint(Ink.cobalt).frame(minHeight: 44)
            if let level = item.level, item.isOn { LevelSlider(label: "\(item.name) brightness", value: level) { send(.level(item.id, $0)) } }
        }
        .disabled(!item.isReachable)
    }
}

private struct RemotePad: View {
    let press: (RemoteKey) -> Void
    private static let rows: [[RemoteKey?]] = [[.back, .home, .power], [nil, .up, nil], [.left, .select, .right], [nil, .down, nil],
                                               [.volumeDown, .mute, .volumeUp], [.rewind, .play, .forward]]
    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, key in
                        if let key { button(key) } else { Color.clear.frame(maxWidth: .infinity, minHeight: 52).accessibilityHidden(true) }
                    }
                }
            }
        }
    }

    private func button(_ k: RemoteKey) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            press(k)
        } label: {
            Image(systemName: Self.look(k).symbol).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(k == .select ? Ink.onInk : Ink.ink).frame(maxWidth: .infinity, minHeight: 52)
                .background(k == .select ? Ink.ink : Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Self.look(k).name)
    }

    private static func look(_ k: RemoteKey) -> (symbol: String, name: String) {
        switch k {
        case .back: return ("arrow.uturn.backward", "Back")
        case .home: return ("house.fill", "Home")
        case .power: return ("power", "Power")
        case .up: return ("chevron.up", "Up")
        case .down: return ("chevron.down", "Down")
        case .left: return ("chevron.left", "Left")
        case .right: return ("chevron.right", "Right")
        case .select: return ("circle.fill", "Select")
        case .volumeDown: return ("speaker.minus.fill", "Volume down")
        case .volumeUp: return ("speaker.plus.fill", "Volume up")
        case .mute: return ("speaker.slash.fill", "Mute")
        case .rewind: return ("backward.fill", "Rewind")
        case .play: return ("playpause.fill", "Play or pause")
        case .forward: return ("forward.fill", "Fast forward")
        }
    }
}

private struct PrinterStatus: View {
    let status: IPP.Status

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                if let m = status.model { FactRow("Model", m) }
                FactRow("State", status.state)
                if let n = status.waiting { FactRow("Waiting to print", n.formatted()) }
                FactRow("Problems", status.problems.isEmpty ? "None" : status.problems.joined(separator: ", "), last: true)
            }
            ForEach(Array(status.supplies.enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text(s.name).font(.bodyText); Spacer(minLength: 8); Text(s.percent.map { "\($0)%" } ?? "Unknown").font(.bodyBold).monospacedDigit() }.foregroundStyle(Ink.ink)
                    Rectangle().fill(Ink.faint).frame(height: 8)
                        .overlay { Rectangle().fill((s.percent ?? 0) < 15 ? Ink.alert : Ink.ink).scaleEffect(x: CGFloat(s.percent ?? 0) / 100, anchor: .leading) }
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            Button("Print a test page") { print() }.buttonStyle(LineButtonStyle())
            Text("Opens the iPhone's print screen. Nothing prints until you confirm there.").font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    @MainActor private func print() {
        let c = UIPrintInteractionController.shared, info = UIPrintInfo.printInfo()
        info.jobName = "LankAlyzer test page"
        info.outputType = .general
        c.printInfo = info
        let f = UISimpleTextPrintFormatter(text: "LankAlyzer test page\n\n\(status.model ?? "Printer")\n\(Date().formatted(date: .long, time: .shortened))\n\nABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789\n\nIf you can read this clearly, the printer works.")
        f.perPageContentInsets = UIEdgeInsets(top: 72, left: 72, bottom: 72, right: 72)
        c.printFormatter = f
        c.present(animated: true, completionHandler: nil)
    }
}
