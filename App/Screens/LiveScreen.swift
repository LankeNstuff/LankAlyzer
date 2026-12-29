import SwiftUI
import Charts
import LankCore

struct LiveScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        Page(title: "live.", seed: 31, accessory: { demoTag }, content: { content })
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { isVisible = true; if scenePhase == .active { model.startLive() } }
            .onDisappear { isVisible = false; model.stopLive() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { model.stopLive() } else if isVisible { model.startLive() }
            }
    }

    @ViewBuilder private var demoTag: some View {
        if model.isDemo { Tag("Demo") }
    }

    @ViewBuilder private var content: some View {
        LiveTools()
        if model.link == nil && !model.isDemo {
            EmptyNote(title: "Not on Wi-Fi", message: "Join a Wi-Fi network in Settings and the graphs start by themselves.")
        } else {
            SignalSection()
            TrafficSection()
            DelaySection()
        }
    }
}

// MARK: - Tools

private struct LiveTools: View {
    var body: some View {
        VStack(spacing: 0) {
            tool("Is it my Wi-Fi?", "Compare your Wi-Fi with your internet provider", "stethoscope") { CheckScreen() }
            Hairline().padding(.horizontal, 16)
            tool("Signal by room", "Find where your Wi-Fi is weak", "square.grid.3x3.square") { RoomsScreen() }
        }
        .background(Ink.sheet).overlay(CornerFrame())
    }

    private func tool<Screen: View>(_ title: String, _ text: String, _ symbol: String, @ViewBuilder screen: @escaping () -> Screen) -> some View {
        NavigationLink(destination: screen) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(Ink.ink).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.head).foregroundStyle(Ink.ink)
                    Text(text).font(.small).foregroundStyle(Ink.soft).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
            }
            .padding(16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Signal

private struct SignalSection: View {
    @Environment(AppModel.self) private var model
    @State private var picked: Date?

    var body: some View {
        let points = recent
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Signal")
            if points.isEmpty { empty } else { chart(points) }
        }
    }

    /// The last ten minutes up to the newest reading, broken where readings stopped for a while.
    private var recent: [TimePoint] {
        let all = model.readings.filter { $0.rssi != nil }
        guard let end = all.last?.date else { return [] }
        let kept = all.filter { end.timeIntervalSince($0.date) <= 600 }
        return TimePoint.runs(kept.map { ($0.date, $0.rssi.map(Double.init)) }, maxGap: 30)
    }

    private func chart(_ points: [TimePoint]) -> some View {
        let values = points.map(\.value)
        let shown = TimePoint.nearest(to: picked, in: points) ?? points[points.count - 1]
        let low = (values.min() ?? -90) < -90 ? -110.0 : -90.0, high = (values.max() ?? -30) > -30 ? -10.0 : -30.0
        return VStack(alignment: .leading, spacing: 14) {
            BigValue(caption: picked == nil ? "Latest, at \(LiveText.clock(shown.date))" : "At \(LiveText.clock(shown.date))",
                     value: LiveText.whole(shown.value), unit: "dBm", note: SignalQuality(rssi: Int(shown.value)).rawValue)
            TimeChart(name: "Signal", unit: "dBm", points: points, times: LiveText.window(points, least: 60), levels: low ... high,
                      ticks: Array(stride(from: low, through: high, by: 20)), picked: $picked)
                .frame(height: 210)
            RangeRow(values: values, unit: "dBm", names: ("Weakest", "Average", "Strongest"), format: LiveText.whole)
            if !model.isDemo { readingButtons }
        }
        .card()
    }

    private var empty: some View {
        EmptyNote(title: "No signal readings yet",
                  message: "iOS doesn't tell apps how strong the Wi-Fi signal is. Apple's Shortcuts app can read it and pass it on, using a shortcut you set up once.") {
            readingButtons.padding(.top, 6)
        }
    }

    private var readingButtons: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Get a reading") { model.runShortcut() }.buttonStyle(SlabButtonStyle())
            NavigationLink { ShortcutGuide() } label: { Text("Set up the shortcut").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
        }
    }
}

// MARK: - Traffic

private struct TrafficSection: View {
    @Environment(AppModel.self) private var model
    @State private var picked: Date?

    var body: some View {
        let samples = model.traffic
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Traffic")
            VStack(alignment: .leading, spacing: 18) {
                if samples.count < 2 {
                    Text(model.link == nil ? "Join a Wi-Fi network to see its traffic." : "Measuring. The first values take a second or two.")
                        .font(.bodyText).foregroundStyle(Ink.soft)
                } else {
                    charts(samples)
                }
                Text("This iPhone's own Wi-Fi traffic. Reads counters already on this iPhone. Sends nothing.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
    }

    @ViewBuilder private func charts(_ samples: [TrafficSample]) -> some View {
        let down = TimePoint.runs(samples.map { ($0.date, $0.downMbps) }, maxGap: 5)
        let up = TimePoint.runs(samples.map { ($0.date, $0.upMbps) }, maxGap: 5)
        let times = LiveText.lastTwoMinutes(down)
        TrafficChart(name: "Download", points: down, times: times, showsTime: false, picked: $picked)
        Hairline()
        TrafficChart(name: "Upload", points: up, times: times, showsTime: true, picked: $picked)
    }
}

private struct TrafficChart: View {
    let name: String
    let points: [TimePoint]
    let times: ClosedRange<Date>
    let showsTime: Bool
    @Binding var picked: Date?

    var body: some View {
        let values = points.map(\.value)
        let top = LiveText.niceTop(values.max() ?? 0, least: 0.1)
        let shown = TimePoint.nearest(to: picked, in: points) ?? points[points.count - 1]
        VStack(alignment: .leading, spacing: 10) {
            BigValue(caption: picked == nil ? name : "\(name) at \(LiveText.clock(shown.date))", value: LiveText.rate(shown.value), unit: "Mbps", size: 34)
            TimeChart(name: name, unit: "Mbps", points: points, times: times, levels: 0 ... top, ticks: [0, top / 2, top], showsTime: showsTime, picked: $picked)
                .frame(height: showsTime ? 146 : 120)
            RangeRow(values: values, unit: nil, names: ("Lowest", "Average", "Highest"), format: LiveText.rate)
        }
    }
}

// MARK: - Router delay

private struct DelaySection: View {
    @Environment(AppModel.self) private var model
    @State private var picked: Date?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Router delay")
            VStack(alignment: .leading, spacing: 16) {
                Toggle(isOn: $model.latencyEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Measure delay").font(.bodyBold).foregroundStyle(Ink.ink)
                        Text("Pings your router once a second.").font(.small).foregroundStyle(Ink.soft)
                    }
                }
                .tint(Ink.cobalt).frame(minHeight: 44)
                if model.latencyEnabled { results(model.latency) }
            }
            .card()
        }
    }

    @ViewBuilder private func results(_ samples: [LatencySample]) -> some View {
        let points = TimePoint.runs(samples.map { ($0.date, $0.ms) }, maxGap: 5)
        let missed = samples.filter { $0.ms == nil }.count
        if model.link?.gateway == nil && samples.isEmpty {
            words("No router address was found, so there is nothing to measure.")
        } else if samples.isEmpty {
            words("Waiting for the first reply.")
        } else if points.isEmpty {
            words("The router hasn't replied. Some routers ignore pings.")
        } else {
            chart(points, samples)
            if missed > 0 { words("\(AirText.count(missed, "ping")) got no reply. These show as gaps.") }
        }
    }

    private func words(_ text: String) -> some View {
        Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func chart(_ points: [TimePoint], _ samples: [LatencySample]) -> some View {
        let values = points.map(\.value)
        let top = LiveText.niceTop(values.max() ?? 0, least: 10)
        let shown = pickedSample(samples)
        BigValue(caption: picked == nil ? "Now" : shown.map { "At \(LiveText.clock($0.date))" } ?? "Now",
                 value: shown?.ms.map(LiveText.delay) ?? "No reply", unit: shown?.ms == nil ? nil : "ms")
        TimeChart(name: "Delay", unit: "ms", points: points, times: LiveText.lastTwoMinutes(samples.map(\.date)), levels: 0 ... top, ticks: [0, top / 2, top], snapped: shown?.date, picked: $picked)
            .frame(height: 190)
        RangeRow(values: values, unit: "ms", names: ("Lowest", "Average", "Highest"), format: LiveText.delay)
    }

    private func pickedSample(_ samples: [LatencySample]) -> LatencySample? {
        guard let picked else { return samples.last }
        return samples.min { abs($0.date.timeIntervalSince(picked)) < abs($1.date.timeIntervalSince(picked)) }
    }
}

// MARK: - Data for a time chart

private struct TimePoint: Identifiable, Equatable {
    let date: Date
    let value: Double
    /// Points in the same run are joined by a line; a new run starts after a gap.
    let run: Int
    var id: Date { date }

    static func runs(_ samples: [(Date, Double?)], maxGap: TimeInterval) -> [TimePoint] {
        var out: [TimePoint] = [], run = 0, broken = false
        for (date, value) in samples {
            guard let value else { broken = true; continue }
            if let last = out.last, broken || date.timeIntervalSince(last.date) > maxGap { run += 1 }
            broken = false
            out.append(TimePoint(date: date, value: value, run: run))
        }
        return out
    }

    static func nearest(to date: Date?, in points: [TimePoint]) -> TimePoint? {
        guard let date else { return nil }
        return points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    /// Points with no neighbour to draw a line to; they get a dot instead.
    static func alone(_ points: [TimePoint]) -> [TimePoint] {
        let sizes = Dictionary(grouping: points, by: \.run)
        return points.filter { sizes[$0.run]?.count == 1 }
    }
}

private enum LiveText {
    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .standard) }
    static func whole(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0))) }
    static func rate(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 1 ? 2 : v < 100 ? 1 : 0))) }
    static func delay(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 10 ? 1 : 0))) }
    static func tick(_ v: Double) -> String { v.formatted(.number.precision(.significantDigits(1 ... 4))) }

    /// The next round number above the data: 1, 2 or 5 times a power of ten.
    static func niceTop(_ v: Double, least: Double) -> Double {
        let target = max(v, least)
        let power = pow(10, log10(target).rounded(.down))
        for step in [1.0, 2, 5] where step * power >= target * 0.9999 { return step * power }
        return 10 * power
    }

    static func window(_ points: [TimePoint], least: TimeInterval) -> ClosedRange<Date> {
        let end = points.last?.date ?? Date(), first = points.first?.date ?? end
        return min(first, end.addingTimeInterval(-least)) ... end
    }
    static func lastTwoMinutes(_ points: [TimePoint]) -> ClosedRange<Date> { lastTwoMinutes(points.map(\.date)) }
    static func lastTwoMinutes(_ dates: [Date]) -> ClosedRange<Date> {
        let end = dates.last ?? Date()
        return min(dates.first ?? end, end.addingTimeInterval(-119)) ... end
    }
}

// MARK: - Parts

private struct BigValue: View {
    let caption: String
    let value: String
    var unit: String?
    var note: String?
    var size: CGFloat = 46
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).font(.small).foregroundStyle(Ink.soft).monospacedDigit()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.display(size)).tracking(-size * 0.04).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                if let unit { Text(unit).font(.bodyBold) }
                if let note { Spacer(minLength: 8); Text(note).font(.head) }
            }
            .foregroundStyle(Ink.ink)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RangeRow: View {
    let values: [Double]
    let unit: String?
    let names: (String, String, String)
    let format: (Double) -> String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Stat(label: names.0, value: format(values.min() ?? 0), unit: unit)
            Stat(label: names.1, value: format(values.reduce(0, +) / Double(max(values.count, 1))), unit: unit)
            Stat(label: names.2, value: format(values.max() ?? 0), unit: unit)
        }
    }
}

/// One measure over time: a single 2 pt line, one axis, hairline grid, drag to inspect.
private struct TimeChart: View {
    let name: String
    let unit: String
    let points: [TimePoint]
    let times: ClosedRange<Date>
    let levels: ClosedRange<Double>
    let ticks: [Double]
    var showsTime = true
    /// Lets charts with gaps stop on a moment that has no value.
    var snapped: Date?
    @Binding var picked: Date?

    /// Fixed so that stacked charts line up on the same time axis.
    @ScaledMetric(relativeTo: .footnote) private var labelWidth: CGFloat = 38

    var body: some View {
        Chart {
            ForEach(points) { p in line(p) }
            ForEach(TimePoint.alone(points)) { p in dot(p, area: 24) }
            if let mark {
                RuleMark(x: .value("Time", mark)).foregroundStyle(Ink.ink).lineStyle(StrokeStyle(lineWidth: 1))
            }
            if let p = highlighted { dot(p, area: mark == nil ? 60 : 90) }
        }
        .chartXScale(domain: times)
        .chartYScale(domain: levels)
        .chartLegend(.hidden)
        .chartXSelection(value: $picked)
        .chartYAxis { levelAxis }
        .chartXAxis { timeAxis }
        .accessibilityLabel("\(name) over time, in \(unit)")
    }

    /// Where the inspection line sits: the caller's snapped time, else the nearest point.
    private var mark: Date? { picked == nil ? nil : snapped ?? TimePoint.nearest(to: picked, in: points)?.date }
    /// The inspected point, or the newest one. Nothing when the inspected moment is a gap.
    private var highlighted: TimePoint? {
        guard let mark else { return points.last }
        return points.first { $0.date == mark }
    }

    private func line(_ p: TimePoint) -> some ChartContent {
        LineMark(x: .value("Time", p.date), y: .value(name, p.value), series: .value("Run", p.run))
            .foregroundStyle(Ink.cobalt)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    private func dot(_ p: TimePoint, area: CGFloat) -> some ChartContent {
        PointMark(x: .value("Time", p.date), y: .value(name, p.value)).foregroundStyle(Ink.cobalt).symbolSize(area)
    }

    private var levelAxis: some AxisContent {
        AxisMarks(position: .leading, values: ticks) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7)).foregroundStyle(Ink.faint)
            AxisValueLabel {
                if let v = value.as(Double.self) {
                    Text(LiveText.tick(v)).font(.small).monospacedDigit().foregroundStyle(Ink.soft)
                        .lineLimit(1).minimumScaleFactor(0.7).frame(width: labelWidth, alignment: .trailing)
                }
            }
        }
    }

    private var timeAxis: some AxisContent {
        let short = times.upperBound.timeIntervalSince(times.lowerBound) < 300
        return AxisMarks(values: .automatic(desiredCount: 3)) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7)).foregroundStyle(Ink.faint)
            if showsTime {
                AxisValueLabel {
                    if let d = value.as(Date.self) {
                        Text(clock(d, seconds: short)).font(.small).monospacedDigit().foregroundStyle(Ink.soft)
                    }
                }
            }
        }
    }

    private func clock(_ d: Date, seconds: Bool) -> String {
        let base = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()
        return d.formatted(seconds ? base.second() : base)
    }
}
