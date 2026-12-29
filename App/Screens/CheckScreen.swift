import SwiftUI
import Accessibility
import Charts
import LankCore

/// "Is it my Wi-Fi or my provider?" Verdict first, then the numbers behind it.
struct CheckScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let check = CheckModel.shared

    var body: some View {
        CheckPage(title: "Connection check") {
            if let live = check.live {
                running(live)
            } else {
                // Real results stay out of sight while the demo is on.
                if let r = check.latest, !model.isDemo { CheckDetails(result: r) } else { opening }
                CheckStart()
                if !model.isDemo { CheckHistory(results: check.history.filter { $0.id != check.latest?.id }) }
            }
        }
        .onAppear { check.prepare() }
        .sensoryFeedback(.success, trigger: check.latest?.id) { _, now in now != nil }
        .onChange(of: check.latest?.id) { _, now in
            guard now != nil, let r = check.latest else { return }
            let text = "Check finished. " + r.verdict.title
            AccessibilityNotification.Announcement(text).post()
        }
        .onChange(of: check.live?.step) { _, now in
            if let now { AccessibilityNotification.Announcement(CheckText.doing(now)).post() }
        }
    }

    private var opening: some View {
        SkyBanner(seed: 61, active: false, minHeight: 190) {
            SlabLabel(text: "Wi-Fi or provider?", size: 30).accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private func running(_ live: CheckModel.Live) -> some View {
        SkyBanner(seed: 61, active: !reduceMotion, minHeight: 190) {
            SlabLabel(text: CheckText.doing(live.step), size: 30).accessibilityAddTraits(.isHeader)
        }
        VStack(alignment: .leading, spacing: 14) {
            ProgressView(value: live.overall).tint(Ink.cobalt).accessibilityLabel("Progress of the check")
            VStack(spacing: 0) {
                ForEach(CheckModel.Step.allCases, id: \.self) { s in
                    StepRow(step: s, live: live)
                    if s != .upload { Hairline() }
                }
            }
            if live.step == .download || live.step == .upload {
                SpeedChart(name: live.step == .download ? "Download" : "Upload", points: live.points, seconds: 8)
            }
        }
        .card()
        Button { check.cancel() } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
        Text("Keep LankAlyzer open until it's done. It takes about half a minute.")
            .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }
}

/// Layout shared by the check and by an earlier result.
private struct CheckPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 61))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

private enum CheckText {
    static func doing(_ s: CheckModel.Step) -> String {
        switch s {
        case .router: return "Timing your router"
        case .internet: return "Timing the internet"
        case .download: return "Measuring download"
        case .upload: return "Measuring upload"
        }
    }
    static func name(_ s: CheckModel.Step) -> String {
        switch s {
        case .router: return "Router delay"
        case .internet: return "Internet delay"
        case .download: return "Download"
        case .upload: return "Upload"
        }
    }
    static func delay(_ d: DelayResult?) -> String {
        guard let d, d.sent > 0 else { return "Not measured" }
        return d.medianMs.map { ConnectionCheck.number(ms: $0) + " ms" } ?? "No reply"
    }
    static func speed(_ s: SpeedResult?) -> String { s.map { ConnectionCheck.number(mbps: $0.mbps) + " Mbps" } ?? "Not measured" }
    static func when(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? "Today, " + d.formatted(date: .omitted, time: .shortened) : d.formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - While running

private struct StepRow: View {
    let step: CheckModel.Step
    let live: CheckModel.Live

    private var isDone: Bool { step.rawValue < live.step.rawValue }
    private var isNow: Bool { step == live.step }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isDone ? "checkmark" : isNow ? "arrow.right" : "circle.dotted")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(isDone || isNow ? Ink.ink : Ink.soft).frame(width: 24)
                .accessibilityHidden(true)
            Text(CheckText.name(step)).font(isNow ? .bodyBold : .bodyText).foregroundStyle(isDone || isNow ? Ink.ink : Ink.soft)
            Spacer(minLength: 8)
            Text(value).font(isDone ? .bodyBold : .bodyText).foregroundStyle(isDone || isNow ? Ink.ink : Ink.soft).monospacedDigit()
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var value: String {
        guard isDone else {
            guard isNow else { return "Waiting" }
            if step == .download || step == .upload, let p = live.points.last { return ConnectionCheck.number(mbps: p.mbps) + " Mbps" }
            return "Now"
        }
        switch step {
        case .router: return CheckText.delay(live.router)
        case .internet: return CheckText.delay(live.internet)
        case .download: return CheckText.speed(live.download)
        case .upload: return CheckText.speed(live.upload)
        }
    }
}

// MARK: - Start

private struct CheckStart: View {
    @Environment(AppModel.self) private var model
    private let check = CheckModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let note = check.stopNote { notice(note, "stop.circle") }
            if check.latest == nil || model.isDemo {
                Text("Times the way to your router and on to the internet, then measures your speed. Comparing them shows where things slow down.")
                    .font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
            }
            Text("This contacts Cloudflare, an outside company, which will see your internet address. It can use up to 400 MB on a fast connection.")
                .font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
            if check.usesMobileData { notice("This Wi-Fi seems to run on a mobile connection, such as a personal hotspot. The check would use its data.", "exclamationmark.triangle.fill") }
            if check.vpn {
                notice("A VPN seems to be on, which changes the result. Turn it off first if you can.", "exclamationmark.triangle.fill")
            } else {
                Text("If you use a VPN, turn it off first, because it changes the result.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            if let why = check.obstacle { notice(why, "info.circle") }
            Button(check.latest == nil || model.isDemo ? "Start" : "Check again") { check.start() }
                .buttonStyle(SlabButtonStyle()).disabled(check.obstacle != nil)
        }
        .card()
    }

    private func notice(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.bodyBold).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Result

private struct CheckDetails: View {
    let result: CheckResult
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let verdict = result.verdict
        SkyBanner(seed: 61, active: false, minHeight: 190) {
            SlabLabel(text: verdict.title, size: 32).accessibilityAddTraits(.isHeader)
        }
        VStack(alignment: .leading, spacing: 14) {
            Text(verdict.reason).font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
            Hairline()
            Text("What you can do").font(.head).foregroundStyle(Ink.ink).accessibilityAddTraits(.isHeader)
            ForEach(verdict.suggestions, id: \.self) { s in
                Label(s, systemImage: "arrow.right").font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
        sides(verdict)
        speeds
        Text(footnote).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }

    private func sides(_ v: ConnectionVerdict) -> some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            SideCard(title: "Your Wi-Fi", side: v.wifi, delay: result.router, delayLabel: "Router delay",
                     extra: underLoad)
            SideCard(title: "Your provider", side: v.provider, delay: result.internet, delayLabel: "Internet delay", extra: beyond)
        }
        // Makes the two cards equally tall.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var underLoad: (String, String)? {
        guard let busy = result.routerBusy?.medianMs else { return nil }
        return ("During download", ConnectionCheck.number(ms: busy))
    }

    /// What the internet adds on top of the Wi-Fi.
    private var beyond: (String, String)? {
        guard let net = result.internet?.medianMs, let router = result.router?.medianMs, net >= router else { return nil }
        return ("Beyond your router", ConnectionCheck.number(ms: net - router))
    }

    private var speeds: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Speed")
            VStack(alignment: .leading, spacing: 18) {
                if let t = result.trouble {
                    Label(t.text, systemImage: "exclamationmark.triangle.fill").font(.bodyBold).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
                }
                if let d = result.download { SpeedBlock(name: "Download", speed: d) }
                if result.download != nil && result.upload != nil { Hairline() }
                if let u = result.upload { SpeedBlock(name: "Upload", speed: u) }
                if result.download == nil && result.upload == nil && result.trouble == nil {
                    Text("Not measured.").font(.bodyText).foregroundStyle(Ink.soft)
                }
            }
            .card()
        }
    }

    private var footnote: String {
        var s = "\(CheckText.when(result.date)) on \(result.networkName)."
        if result.bytesUsed >= 1_000_000 { s += " Used about \((result.bytesUsed / 1_000_000).formatted()) MB." }
        if result.vpn { s += " A VPN seemed to be on." }
        if result.internet?.method == .web { s += " Pings to the internet got no reply, so small web requests were timed instead." }
        return s + " Internet delay includes the way through your Wi-Fi. Other devices using the connection can lower the speed."
    }
}

private struct SideCard: View {
    let title: String
    let side: ConnectionVerdict.Side
    let delay: DelayResult?
    let delayLabel: String
    /// Label and milliseconds.
    var extra: (String, String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.head).foregroundStyle(Ink.ink).accessibilityAddTraits(.isHeader)
                Label(state.words, systemImage: state.symbol).font(.smallBold).foregroundStyle(side == .bad ? Ink.alert : Ink.ink)
            }
            Hairline()
            if let ms = delay?.medianMs {
                Stat(label: delayLabel, value: ConnectionCheck.number(ms: ms), unit: "ms")
                if let extra { Stat(label: extra.0, value: extra.1, unit: "ms") }
                if let j = delay?.jitterMs { Stat(label: "Varies by", value: ConnectionCheck.number(ms: j), unit: "ms") }
                if let d = delay { Stat(label: "No reply", value: "\(d.lost)", unit: "of \(d.sent)") }
            } else {
                Text(delay == nil ? "\(delayLabel) wasn't measured." : "None of \(delay?.sent ?? 0) tries got a reply.")
                    .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14).background(Ink.sheet).overlay(CornerFrame())
    }

    private var state: (words: String, symbol: String) {
        switch side {
        case .good: return ("Looks fine", "checkmark.circle.fill")
        case .bad: return ("Trouble here", "exclamationmark.triangle.fill")
        case .unknown: return ("Can't tell", "questionmark.circle")
        }
    }
}

private struct SpeedBlock: View {
    let name: String
    let speed: SpeedResult
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.small).foregroundStyle(Ink.soft)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ConnectionCheck.number(mbps: speed.mbps)).font(.display(46)).tracking(-1.8).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                    Text("Mbps").font(.bodyBold)
                }
                .foregroundStyle(Ink.ink)
            }
            .accessibilityElement(children: .combine)
            if speed.points.count > 1 { SpeedChart(name: name, points: speed.points) }
        }
    }
}

/// Speed during one transfer: a single line, one axis.
private struct SpeedChart: View {
    let name: String
    let points: [SpeedPoint]
    /// Fixed while running, so the line grows to the right instead of being squeezed.
    var seconds: Double?

    var body: some View {
        let top = Self.niceTop(points.map(\.mbps).max() ?? 0), end = max(seconds ?? 0, points.last?.seconds ?? 1)
        Chart(points) { p in
            LineMark(x: .value("Seconds", p.seconds), y: .value(name, p.mbps))
                .foregroundStyle(Ink.cobalt)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .chartXScale(domain: 0 ... end)
        .chartYScale(domain: 0 ... top)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, top / 2, top]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7)).foregroundStyle(Ink.faint)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(v.formatted(.number.precision(.significantDigits(1 ... 4)))).font(.small).monospacedDigit().foregroundStyle(Ink.soft)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7)).foregroundStyle(Ink.faint)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text("\(v.formatted(.number.precision(.fractionLength(0 ... 1)))) s").font(.small).monospacedDigit().foregroundStyle(Ink.soft)
                    }
                }
            }
        }
        .frame(height: 130)
        .accessibilityLabel("\(name) speed during the test, in Mbps")
    }

    /// The next round number above the data: 1, 2 or 5 times a power of ten.
    private static func niceTop(_ v: Double) -> Double {
        let target = max(v, 0.1), power = pow(10, log10(target).rounded(.down))
        for step in [1.0, 2, 5] where step * power >= target * 0.9999 { return step * power }
        return 10 * power
    }
}

// MARK: - Earlier checks

private struct CheckHistory: View {
    let results: [CheckResult]
    @State private var asksToClear = false

    var body: some View {
        if !results.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Earlier checks")
                VStack(spacing: 0) {
                    ForEach(results) { r in
                        NavigationLink {
                            CheckPage(title: "Earlier check") { CheckDetails(result: r) }
                        } label: { CheckRow(result: r) }
                            .buttonStyle(.plain)
                        if r.id != results.last?.id { Hairline().padding(.horizontal, 16) }
                    }
                }
                .background(Ink.sheet).overlay(CornerFrame())
                Button { asksToClear = true } label: { Text("Clear all checks").frame(maxWidth: .infinity) }
                    .buttonStyle(LineButtonStyle())
                    .confirmationDialog("Clear all checks?", isPresented: $asksToClear, titleVisibility: .visible) {
                        Button("Clear", role: .destructive) { CheckModel.shared.clearHistory() }
                        Button("Cancel", role: .cancel) {}
                    }
                Text("The last 30 checks stay on this iPhone.").font(.small).foregroundStyle(Ink.soft)
            }
        }
    }
}

private struct CheckRow: View {
    let result: CheckResult
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.verdict.title).font(.bodyBold).foregroundStyle(Ink.ink)
                Text("\(CheckText.when(result.date)), \(result.networkName)").font(.small).foregroundStyle(Ink.soft)
                if let d = result.download {
                    Text("Download \(CheckText.speed(d))" + (result.upload.map { ", upload \(CheckText.speed($0))" } ?? ""))
                        .font(.small).foregroundStyle(Ink.ink).monospacedDigit()
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
