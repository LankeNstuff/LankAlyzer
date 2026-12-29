import SwiftUI
import Charts
import LankCore

/// How crowded one band is: every network drawn over the frequencies it really occupies, as tall as its signal.
struct ChannelChart: View {
    let band: Band
    let accessPoints: [AccessPoint]
    var joined: MACAddress?

    @State private var selected: Int?
    @State private var showsList = false
    /// Past this many the outlines turn to mush, so only the strongest are drawn. The scores and the list count them all.
    private static let mostDrawn = 40

    var body: some View {
        let aps = accessPoints.filter { $0.band == band }
        let loads = Congestion.load(for: band, accessPoints: aps)
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Channels", trailing: AirText.count(aps.count, "network"))
            VStack(alignment: .leading, spacing: 12) {
                if aps.isEmpty {
                    Text("No \(band.rawValue) networks heard. Some sensors can't listen on this band.")
                        .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                } else {
                    ChannelReadout(load: loads.first { $0.channel == selected })
                    ChannelPlot(band: band, humps: humps(aps), total: aps.count, selected: $selected)
                    captions(aps)
                    Hairline()
                    Text(advice(aps)).font(.bodyBold).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            .card()
            if !aps.isEmpty { list(loads) }
        }
        .onChange(of: band) { selected = nil }
    }

    // MARK: Words

    @ViewBuilder private func captions(_ aps: [AccessPoint]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Channel number across, signal in dBm up the side.").font(.small)
            if band != .ghz24 { Text("Scroll sideways to see the whole band.").font(.small) }
            if aps.count > Self.mostDrawn { Text("Only the \(Self.mostDrawn) strongest networks are drawn.").font(.small) }
            if aps.contains(where: { $0.bssid == joined }) { Text("Your network is drawn in black.").font(.small) }
        }
        .foregroundStyle(Ink.soft)
    }

    private func advice(_ aps: [AccessPoint]) -> String {
        guard let best = Congestion.recommended(for: band, accessPoints: aps) else { return "" }
        return best.score >= 50
            ? "Every good channel is crowded. Channel \(best.channel) is the least so right now."
            : "Channel \(best.channel) is the clearest choice right now."
    }

    // MARK: List version

    private func list(_ loads: [ChannelLoad]) -> some View {
        let used = loads.filter { $0.networkCount > 0 }
        return DisclosureGroup(isExpanded: $showsList) {
            VStack(spacing: 0) {
                ForEach(used) { load in
                    FactRow("Channel \(load.channel)", "\(load.label), \(AirText.count(load.networkCount, "network"))", last: load.id == used.last?.id)
                }
                if used.count < loads.count {
                    Text("No networks on the other \(AirText.count(loads.count - used.count, "channel")).")
                        .font(.small).foregroundStyle(Ink.soft).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                }
            }
        } label: {
            Text("Show as list").font(.bodyBold).foregroundStyle(Ink.ink).frame(minHeight: 44)
        }
        .tint(Ink.ink)
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Ink.sheet).overlay(CornerFrame())
    }

    // MARK: Shapes

    private func humps(_ aps: [AccessPoint]) -> [ChannelHump] {
        // Weakest first, so the strongest and the joined network are drawn on top.
        let all = aps.map { ap in
            let span = Congestion.span(channel: ap.channel, band: ap.band, widthMHz: ap.widthMHz)
            return ChannelHump(id: ap.bssid, name: ap.displayName, lower: Double(span.lowerBound), upper: Double(span.upperBound),
                               rssi: Double(min(max(ap.rssi, -98), -30)), isJoined: ap.bssid == joined)
        }
        let ranked = all.sorted { a, b in
            if a.isJoined != b.isJoined { return b.isJoined }
            return a.rssi != b.rssi ? a.rssi < b.rssi : a.id < b.id
        }
        return Array(ranked.suffix(Self.mostDrawn))
    }
}

private struct HumpPoint: Identifiable {
    let mhz: Double, level: Double
    var id: Double { mhz }
}

private struct ChannelHump: Identifiable {
    let id: MACAddress
    let name: String
    let lower: Double, upper: Double, rssi: Double
    let isJoined: Bool

    var middle: Double { (lower + upper) / 2 }
    var tint: Color { isJoined ? Ink.ink : Ink.cobalt }
    /// A flat-topped hill with steep shoulders, roughly the outline a real transmission has.
    var points: [HumpPoint] {
        let outline: [(Double, Double)] = [(0, 0), (0.05, 0.62), (0.14, 0.93), (0.5, 1), (0.86, 0.93), (0.95, 0.62), (1, 0)]
        return outline.map { x, y in HumpPoint(mhz: lower + (upper - lower) * x, level: -100 + (rssi + 100) * y) }
    }
}

private struct ChannelReadout: View {
    let load: ChannelLoad?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(load.map { "Channel \($0.channel)" } ?? "Every channel").font(.head).foregroundStyle(Ink.ink)
            Text(load.map { "\($0.label), \(AirText.count($0.networkCount, "network")) reaching it" } ?? "Tap the chart to check one channel")
                .font(.small).foregroundStyle(Ink.soft)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Plot

private struct ChannelPlot: View {
    let band: Band
    let humps: [ChannelHump]
    let total: Int
    @Binding var selected: Int?

    /// Room for one 20 MHz channel and its number; grows with the text size.
    @ScaledMetric(relativeTo: .footnote) private var slot: CGFloat = 34
    @ScaledMetric(relativeTo: .footnote) private var axisWidth: CGFloat = 34
    @State private var available: CGFloat = 0
    @State private var plot = CGRect(x: 0, y: 0, width: 0, height: 220)
    @State private var position = ScrollPosition(edge: .leading)

    private let floorLevel = -100.0
    private let ceiling = -22.0          // a little headroom above -30 for the name labels

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            levelAxis
            ScrollView(.horizontal) {
                chart.frame(width: max(contentWidth, 1), height: 220 + slot * 0.8)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        }
        .onChange(of: "\(band.rawValue) \(Int(contentWidth))", initial: true) { showBusiestPart() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Channel chart for \(band.rawValue)")
        .accessibilityValue(summary)
        .accessibilityHint("Show as list, below, gives the same information in words")
    }

    // MARK: Geometry

    private var domain: ClosedRange<Double> {
        let first = Double(band.centerMHz(channel: band.channels.first ?? 1)) - 12
        let last = Double(band.centerMHz(channel: band.channels.last ?? 13)) + 12
        return min(first, humps.map(\.lower).min() ?? first) ... max(last, humps.map(\.upper).max() ?? last)
    }
    private var megahertz: Double { domain.upperBound - domain.lowerBound }
    private var contentWidth: CGFloat { band == .ghz24 ? available : max(available, CGFloat(megahertz / 20) * slot) }
    private var scrolls: Bool { contentWidth > available + 1 }

    private func x(_ mhz: Double) -> CGFloat { CGFloat((mhz - domain.lowerBound) / megahertz) * contentWidth }

    /// Every channel number when there is room, otherwise the three that don't overlap.
    private var labelledChannels: [Int] {
        guard band == .ghz24 else { return band.channels }
        return CGFloat(5 / megahertz) * contentWidth >= slot * 0.55 ? band.channels : [1, 6, 11]
    }

    private func showBusiestPart() {
        guard scrolls, let target = humps.last else { return }
        position.scrollTo(x: min(max(x(target.middle) - available / 2, 0), contentWidth - available))
    }

    // MARK: Fixed level axis, so it stays put while the band scrolls

    private var levelAxis: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
            ForEach([-40, -60, -80, -100], id: \.self) { level in
                let y = levelY(level)
                Text(verbatim: "\(level)").font(.small).monospacedDigit().foregroundStyle(Ink.soft).fixedSize()
                    .alignmentGuide(.top) { d in d[VerticalAlignment.center] - y }
            }
        }
        .frame(width: axisWidth, height: 220 + slot * 0.8)
    }

    private func levelY(_ level: Int) -> CGFloat {
        plot.minY + plot.height * CGFloat((ceiling - Double(level)) / (ceiling - floorLevel))
    }

    // MARK: Chart

    private var chart: some View {
        let named = labelledHumps
        return Chart {
            ForEach(humps) { hump in outline(hump) }
            if let ch = selected {
                RuleMark(x: .value("Channel", Double(band.centerMHz(channel: ch))))
                    .foregroundStyle(Ink.ink).lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(named) { hump in label(hump) }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: floorLevel ... ceiling)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(values: [-40.0, -60.0, -80.0, -100.0]) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7)).foregroundStyle(Ink.faint)
            }
        }
        .chartXAxis { channelAxis }
        .chartOverlay { proxy in touchLayer(proxy) }
    }

    @ChartContentBuilder private func outline(_ hump: ChannelHump) -> some ChartContent {
        ForEach(hump.points) { p in
            AreaMark(x: .value("Frequency", p.mhz), yStart: .value("Floor", floorLevel), yEnd: .value("Signal", p.level),
                     series: .value("Network", hump.id.description))
                .foregroundStyle(hump.tint.opacity(0.09))
                .interpolationMethod(.monotone)
        }
        ForEach(hump.points) { p in
            LineMark(x: .value("Frequency", p.mhz), y: .value("Signal", p.level), series: .value("Network", hump.id.description))
                .foregroundStyle(hump.tint)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private func label(_ hump: ChannelHump) -> some ChartContent {
        PointMark(x: .value("Frequency", hump.middle), y: .value("Signal", hump.rssi))
            .symbolSize(0)
            .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                Text(short(hump.name)).font(hump.isJoined ? .smallBold : .small).foregroundStyle(Ink.ink).fixedSize()
                    .padding(.horizontal, 2).background(Ink.sheet.opacity(0.85))
            }
    }

    private var channelAxis: some AxisContent {
        let ticks = labelledChannels.map { Double(band.centerMHz(channel: $0)) }
        return AxisMarks(values: ticks) { value in
            AxisTick(length: 4, stroke: StrokeStyle(lineWidth: 0.7)).foregroundStyle(Ink.hair)
            AxisValueLabel(anchor: .top) {
                if let mhz = value.as(Double.self) {
                    Text(verbatim: "\(channel(at: mhz))").font(.small).monospacedDigit().foregroundStyle(Ink.ink).fixedSize()
                }
            }
        }
    }

    // MARK: Touch

    private func touchLayer(_ proxy: ChartProxy) -> some View {
        GeometryReader { geo in
            let frame = proxy.plotFrame.map { geo[$0] } ?? .zero
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .onTapGesture { point in select(point.x - frame.minX, proxy) }
                // Dragging only inspects when the chart itself doesn't scroll, and leaves up and down to the page.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10).onChanged { drag in
                        if abs(drag.translation.width) > abs(drag.translation.height) { select(drag.location.x - frame.minX, proxy) }
                    },
                    including: scrolls ? .subviews : .all
                )
                .onChange(of: frame, initial: true) { _, now in if now.height > 0 { plot = now } }
        }
    }

    private func select(_ x: CGFloat, _ proxy: ChartProxy) {
        guard let mhz = proxy.value(atX: x, as: Double.self) else { return }
        let ch = channel(at: mhz)
        if selected != ch { selected = ch }
    }

    private func channel(at mhz: Double) -> Int {
        band.channels.min { abs(Double(band.centerMHz(channel: $0)) - mhz) < abs(Double(band.centerMHz(channel: $1)) - mhz) } ?? 1
    }

    // MARK: Labels

    private func short(_ name: String) -> String { name.count > 16 ? name.prefix(15) + "…" : name }

    /// Up to four names, joined network first and then the strongest, skipping any that would touch one already placed.
    private var labelledHumps: [ChannelHump] {
        guard contentWidth > 0 else { return [] }
        var placed: [CGRect] = [], chosen: [ChannelHump] = []
        let scale = slot / 34
        for hump in humps.reversed() where chosen.count < 4 {
            let width = CGFloat(short(hump.name).count) * 7.8 * scale + 8, height = 18 * scale
            let left = min(max(x(hump.middle) - width / 2, 0), max(contentWidth - width, 0))
            let top = plot.height * CGFloat((ceiling - hump.rssi) / (ceiling - floorLevel)) - height - 2
            let box = CGRect(x: left, y: top, width: width, height: height).insetBy(dx: -4, dy: -3)
            if placed.contains(where: { $0.intersects(box) }) { continue }
            placed.append(box)
            chosen.append(hump)
        }
        return chosen
    }

    private var summary: String {
        let top = humps.reversed().prefix(3).map { "\($0.name) near channel \(channel(at: $0.middle))" }
        return "\(AirText.count(total, "network")). Strongest: " + top.joined(separator: ", ")
    }
}
