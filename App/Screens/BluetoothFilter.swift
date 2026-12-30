import SwiftUI
import LankCore

enum BluetoothSort: String, CaseIterable, Identifiable {
    case signal = "Strongest signal", newest = "Newest first", oldest = "Oldest first", name = "Name", maker = "Maker"
    var id: String { rawValue }

    func precedes(_ a: BluetoothDevice, _ b: BluetoothDevice, levels: [UUID: Int]) -> Bool {
        switch self {
        case .signal: break
        case .newest: if a.firstSeen != b.firstSeen { return a.firstSeen > b.firstSeen }
        case .oldest: if a.firstSeen != b.firstSeen { return a.firstSeen < b.firstSeen }
        case .name: if let order = Self.order(a.name, b.name) { return order }
        case .maker:
            if let order = Self.order(a.advert.maker, b.advert.maker) { return order }
            if let order = Self.order(a.name, b.name) { return order }
        }
        let la = levels[a.id] ?? a.rssi, lb = levels[b.id] ?? b.rssi
        return la != lb ? la > lb : a.id.uuidString < b.id.uuidString
    }

    /// Alphabetical, with missing ones last. Nil when they are equal.
    private static func order(_ a: String?, _ b: String?) -> Bool? {
        guard let a else { return b == nil ? nil : false }
        guard let b else { return true }
        let result = a.localizedStandardCompare(b)
        return result == .orderedSame ? nil : result == .orderedAscending
    }
}

enum BluetoothReach: CaseIterable, Hashable {
    case any, near, close
    var label: String {
        switch self { case .any: return "Any"; case .near: return "Near"; case .close: return "Very near" }
    }
    var weakest: Int {
        switch self { case .any: return -200; case .near: return -70; case .close: return -55 }
    }
}

struct BluetoothFilter: Equatable {
    static let noMaker = "Unknown maker", noKind = "Unknown kind"

    var search = ""
    var namedOnly = false
    var connectableOnly = false
    var readingsOnly = false
    var reach = BluetoothReach.any
    /// Empty means all.
    var makers: Set<String> = []
    var kinds: Set<String> = []

    private var query: String { search.trimmingCharacters(in: .whitespaces) }
    var isActive: Bool { namedOnly || !query.isEmpty || !parts.isEmpty }

    static func maker(_ d: BluetoothDevice) -> String { d.advert.maker ?? noMaker }
    static func kind(_ d: BluetoothDevice) -> String { d.advert.kind?.label ?? noKind }

    func includes(_ d: BluetoothDevice, rssi: Int) -> Bool {
        if namedOnly && d.name == nil { return false }
        if connectableOnly && d.advert.isConnectable != true { return false }
        if readingsOnly && d.advert.readings.isEmpty { return false }
        if rssi < reach.weakest { return false }
        if !makers.isEmpty && !makers.contains(Self.maker(d)) { return false }
        if !kinds.isEmpty && !kinds.contains(Self.kind(d)) { return false }
        let q = query
        return q.isEmpty || d.displayName.localizedStandardContains(q) || d.summary.localizedStandardContains(q)
    }

    struct Part: Identifiable {
        let label: String
        let without: BluetoothFilter
        var id: String { label }
    }

    /// Each active choice from the sheet, with the filter that is left when it is removed.
    var parts: [Part] {
        var out: [Part] = []
        func add(_ label: String, _ change: (inout BluetoothFilter) -> Void) {
            var f = self
            change(&f)
            out.append(Part(label: label, without: f))
        }
        if reach != .any { add(reach.label) { $0.reach = .any } }
        if connectableOnly { add("Accepts connections") { $0.connectableOnly = false } }
        if readingsOnly { add("Sends readings") { $0.readingsOnly = false } }
        for k in kinds.sorted() { add(k) { $0.kinds.remove(k) } }
        for m in makers.sorted() { add(m) { $0.makers.remove(m) } }
        return out
    }
}

struct BluetoothFilterSheet: View {
    let count: Int
    @Binding var filter: BluetoothFilter
    @Binding var sort: BluetoothSort
    @Environment(\.dismiss) private var dismiss
    // As they were when the sheet opened, so rows don't move under the finger.
    @State private var kinds: [Choice]
    @State private var makers: [Choice]

    struct Choice: Identifiable {
        let name: String, count: Int
        var id: String { name }
    }

    init(devices: [BluetoothDevice], count: Int, filter: Binding<BluetoothFilter>, sort: Binding<BluetoothSort>) {
        self.count = count
        _filter = filter
        _sort = sort
        let f = filter.wrappedValue
        _kinds = State(initialValue: Self.choices(devices.map { BluetoothFilter.kind($0) }, chosen: f.kinds, last: BluetoothFilter.noKind))
        _makers = State(initialValue: Self.choices(devices.map { BluetoothFilter.maker($0) }, chosen: f.makers, last: BluetoothFilter.noMaker))
    }

    private static func choices(_ all: [String], chosen: Set<String>, last: String) -> [Choice] {
        var counts: [String: Int] = [:]
        for name in chosen { counts[name] = 0 }
        for name in all { counts[name, default: 0] += 1 }
        return counts.map { Choice(name: $0.key, count: $0.value) }.sorted { a, b in
            if (a.name == last) != (b.name == last) { return b.name == last }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    section("Sort by") {
                        rows(BluetoothSort.allCases) { s in
                            row(s.rawValue, isOn: sort == s) { sort = s }
                        }
                    }
                    section("Signal") {
                        SlabPicker(options: BluetoothReach.allCases.map { ($0, $0.label) }, selection: $filter.reach)
                        Text("Near is about the same room. Very near is within a few steps. Walls and bodies change this.")
                            .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                    }
                    section("Show only") {
                        VStack(spacing: 0) {
                            row("Has a name", isOn: filter.namedOnly) { filter.namedOnly.toggle() }
                            Hairline().padding(.horizontal, 16)
                            row("Accepts connections", isOn: filter.connectableOnly) { filter.connectableOnly.toggle() }
                            Hairline().padding(.horizontal, 16)
                            row("Sends readings", isOn: filter.readingsOnly) { filter.readingsOnly.toggle() }
                        }
                        .background(Ink.sheet).overlay(CornerFrame())
                    }
                    if !kinds.isEmpty {
                        section("Kind") {
                            rows(kinds) { c in
                                row(c.name, count: c.count, isOn: filter.kinds.contains(c.name)) { filter.kinds.formSymmetricDifference([c.name]) }
                            }
                        }
                    }
                    if !makers.isEmpty {
                        section("Maker") {
                            rows(makers) { c in
                                row(c.name, count: c.count, isOn: filter.makers.contains(c.name)) { filter.makers.formSymmetricDifference([c.name]) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(Paper(seed: 31))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button(count == 1 ? "Show 1 device" : "Show \(count.formatted()) devices") { dismiss() }
                    .buttonStyle(SlabButtonStyle())
                    .padding(.horizontal, 20).padding(.vertical, 10).background(Ink.paper)
            }
            .navigationTitle("Filter and sort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { filter = BluetoothFilter() }.disabled(!filter.isActive)
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title)
            content()
        }
    }

    private func rows<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Hairline().padding(.horizontal, 16) }
            }
        }
        .background(Ink.sheet).overlay(CornerFrame())
    }

    private func row(_ title: String, count: Int? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title).font(isOn ? .bodyBold : .bodyText).foregroundStyle(Ink.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let count { Text(count.formatted()).font(.small).foregroundStyle(Ink.soft).monospacedDigit() }
                Image(systemName: "checkmark").font(.bodyBold).foregroundStyle(Ink.cobalt).opacity(isOn ? 1 : 0).accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
