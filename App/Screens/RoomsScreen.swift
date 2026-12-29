import SwiftUI
import UIKit
import LankCore

/// The joined network's rooms on a grid the person lays out like their home, coloured by signal.
struct RoomsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var open: UUID?
    @State private var naming: RoomNaming?
    @State private var doomed: Room?
    @State private var asksToDelete = false

    private var rooms: RoomModel { RoomModel.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                intro
                if rooms.isLoaded || model.isDemo { content }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 47))
        .navigationTitle("Signal by room")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $open) { RoomDetail(roomID: $0) }
        .sheet(item: $naming) { RoomNameSheet(naming: $0) }
        .alert("Delete this room?", isPresented: $asksToDelete, presenting: doomed) { room in
            Button("Delete", role: .destructive) { rooms.delete(room.id) }
            Button("Cancel", role: .cancel) {}
        } message: { room in
            Text("\(room.name) and all its measurements will be removed.")
        }
        .task { rooms.load() }
        .onChange(of: rooms.hint, initial: true) { rooms.recognise() }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Display("rooms.", size: 46)
            Ticks(seed: 47)
            if !rooms.isAway || rooms.map != nil {
                HStack(spacing: 8) {
                    Text(rooms.networkName).font(.head).foregroundStyle(Ink.ink)
                    if model.isDemo { Tag("Demo") }
                }
            }
            if rooms.isAway, rooms.map != nil {
                Label("Not on Wi-Fi. This is the map you used last.", systemImage: "wifi.slash").font(.small).foregroundStyle(Ink.soft)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let map = rooms.map, !map.rooms.isEmpty {
            RoomMapSection(map: map, open: { open = $0 }, rename: { naming = .rename($0) }, delete: { doomed = $0; asksToDelete = true })
            addButton
            AdviceCard(sentences: map.advice)
            RoomList(map: map) { open = $0 }
        } else if rooms.canAddRoom {
            EmptyNote(title: "No rooms yet", message: "Add the rooms of your home, then measure the Wi-Fi in each one. The map shows where it is weak.") {
                Button("Add a room") { naming = .add }.buttonStyle(SlabButtonStyle()).padding(.top, 6)
            }
        } else {
            EmptyNote(title: "Not on Wi-Fi", message: "Join a Wi-Fi network in Settings, then come back to map its signal.")
        }
    }

    private var addButton: some View {
        Button { naming = .add } label: { Label("Add a room", systemImage: "plus").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
    }
}

// MARK: - Map

/// One blue in four steps, light for weak to deep for strong, the same in light and dark mode.
/// The words are always readable on their step, and an outline keeps both ends visible on any paper.
struct RoomShade {
    let fill: Color, text: Color
    init(_ q: SignalQuality) {
        switch q {
        case .weak: fill = Ink.rgb(0xC9E2FF); text = Ink.rgb(0x090A0C)
        case .fair: fill = Ink.rgb(0x7DB5FA); text = Ink.rgb(0x090A0C)
        case .good: fill = Ink.rgb(0x2467DC); text = Ink.rgb(0xFFFFFF)
        case .excellent: fill = Ink.rgb(0x0A2F8F); text = Ink.rgb(0xFFFFFF)
        }
    }
}

private struct RoomMapSection: View {
    let map: RoomMap
    let open: (UUID) -> Void
    let rename: (Room) -> Void
    let delete: (Room) -> Void

    private struct Spot: Equatable { let col: Int, row: Int }
    private enum Direction: String, CaseIterable, Identifiable {
        case left = "Move left", right = "Move right", up = "Move up", down = "Move down"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .left: return "arrow.left"
            case .right: return "arrow.right"
            case .up: return "arrow.up"
            case .down: return "arrow.down"
            }
        }
        func spot(from r: Room) -> Spot {
            switch self {
            case .left: return Spot(col: r.col - 1, row: r.row)
            case .right: return Spot(col: r.col + 1, row: r.row)
            case .up: return Spot(col: r.col, row: r.row - 1)
            case .down: return Spot(col: r.col, row: r.row + 1)
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var target: Spot?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Map")
            VStack(spacing: 8) {
                ForEach(0 ..< map.rowCount, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(0 ..< RoomMap.columns, id: \.self) { col in cell(Spot(col: col, row: row)) }
                    }
                }
            }
            legend
            Text("To move a room, press and hold it, then drag it to where it lies in your home.")
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cell(_ spot: Spot) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                if let room = map.room(col: spot.col, row: spot.row) { tile(room) } else { emptyCell }
            }
            .overlay {
                if target == spot { Rectangle().strokeBorder(Ink.cobalt, lineWidth: 3).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { (items: [String], _: CGPoint) -> Bool in
                guard let id = items.first.flatMap({ UUID(uuidString: $0) }), map.canMove(id, toCol: spot.col, row: spot.row) else { return false }
                move(id, to: spot)
                return true
            } isTargeted: { isOver in
                if isOver { target = spot } else if target == spot { target = nil }
            }
    }

    private var emptyCell: some View {
        Rectangle().fill(Ink.hair).frame(width: 5, height: 5).accessibilityHidden(true)
    }

    private func tile(_ room: Room) -> some View {
        Button { open(room.id) } label: { RoomTile(room: room, isMeasuring: RoomModel.shared.pending?.roomID == room.id) }
            .buttonStyle(.plain)
            .contextMenu {
                Button { rename(room) } label: { Label("Rename", systemImage: "pencil") }
                ForEach(moves(room)) { d in
                    Button { move(room.id, to: d.spot(from: room)) } label: { Label(d.rawValue, systemImage: d.symbol) }
                }
                Button(role: .destructive) { delete(room) } label: { Label("Delete", systemImage: "trash") }
            }
            .draggable(room.id.uuidString)
            .accessibilityValue("Column \(room.col + 1), row \(room.row + 1)")
            .accessibilityHint("Shows measurements")
            .accessibilityActions {
                ForEach(moves(room)) { d in
                    Button(d.rawValue) { move(room.id, to: d.spot(from: room)) }
                }
            }
    }

    private func moves(_ room: Room) -> [Direction] {
        Direction.allCases.filter { d in
            let s = d.spot(from: room)
            return map.canMove(room.id, toCol: s.col, row: s.row)
        }
    }

    private func move(_ id: UUID, to spot: Spot) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { RoomModel.shared.move(id, toCol: spot.col, row: spot.row) }
        UIAccessibility.post(notification: .announcement, argument: "Moved to column \(spot.col + 1), row \(spot.row + 1)")
    }

    /// Every tile already says its quality in words, so VoiceOver can skip this.
    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach([SignalQuality.weak, .fair, .good, .excellent], id: \.self) { q in
                HStack(spacing: 6) {
                    Rectangle().fill(RoomShade(q).fill).overlay { Rectangle().strokeBorder(Ink.ink, lineWidth: 1) }.frame(width: 16, height: 16)
                    Text(q.rawValue).font(.small).foregroundStyle(Ink.soft)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Fills its square. Text growth is limited here because the list below repeats everything at full size.
private struct RoomTile: View {
    let room: Room
    let isMeasuring: Bool

    var body: some View {
        let quality = room.rssi.map { SignalQuality(rssi: $0) }
        let shade = quality.map { RoomShade($0) }
        VStack(alignment: .leading, spacing: 0) {
            Text(room.name).font(.smallBold).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 2)
            if let rssi = room.rssi {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(rssi)").font(.display(24)).tracking(-0.8).monospacedDigit()
                    Text("dBm").font(.small)
                }
                .lineLimit(1)
            }
            Text(isMeasuring ? "Measuring" : quality?.rawValue ?? "Not measured").font(.small).lineLimit(quality == nil ? 2 : 1).multilineTextAlignment(.leading)
        }
        .foregroundStyle(shade?.text ?? Ink.ink)
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shade?.fill ?? Color.clear)
        .overlay { Rectangle().strokeBorder(Ink.ink, lineWidth: 1) }
        .contentShape(Rectangle())
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Advice and list

private struct AdviceCard: View {
    let sentences: [String]
    var body: some View {
        if !sentences.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("What this shows")
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(sentences, id: \.self) { s in
                        Text(s).font(.bodyText).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .card()
            }
        }
    }
}

private struct RoomList: View {
    let map: RoomMap
    let open: (UUID) -> Void

    var body: some View {
        let shown = map.sorted
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Rooms", trailing: map.weakestFirst.count > 1 ? "Weakest first" : nil)
            VStack(spacing: 0) {
                ForEach(shown) { room in
                    Button { open(room.id) } label: { RoomRow(room: room) }.buttonStyle(.plain).accessibilityHint("Shows measurements")
                    if room.id != shown.last?.id { Hairline().padding(.horizontal, 16) }
                }
            }
            .background(Ink.sheet).overlay(CornerFrame())
        }
    }
}

private struct RoomRow: View {
    let room: Room

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(room.name).font(.head).foregroundStyle(Ink.ink)
                if let m = room.latestSignal, let rssi = m.rssi {
                    Text("\(rssi) dBm, \(SignalQuality(rssi: rssi).rawValue.lowercased())").font(.bodyText).foregroundStyle(Ink.ink).monospacedDigit()
                    Text(["Measured \(RoomText.day(m.date))", m.band?.rawValue].compactMap { $0 }.joined(separator: ", ")).font(.small).foregroundStyle(Ink.soft)
                } else {
                    Text("Signal not measured").font(.bodyText).foregroundStyle(Ink.soft)
                }
                if let c = room.latestConnection { Text(RoomText.connection(c)).font(.small).foregroundStyle(Ink.soft) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if let rssi = room.rssi { SignalBars(rssi: rssi).accessibilityHidden(true) }
            Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Naming

enum RoomNaming: Identifiable {
    case add, rename(Room)
    var id: String {
        switch self {
        case .add: return "add"
        case .rename(let r): return r.id.uuidString
        }
    }
    var room: Room? { if case .rename(let r) = self { return r } else { return nil } }
}

struct RoomNameSheet: View {
    let naming: RoomNaming
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(naming: RoomNaming) {
        self.naming = naming
        _name = State(initialValue: naming.room?.name ?? "")
    }

    private var map: RoomMap? { RoomModel.shared.map }
    private var trimmed: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) }
    private var isTaken: Bool { map?.hasRoom(named: trimmed, except: naming.room?.id) ?? false }
    private var suggestions: [String] { RoomMap.suggestions.filter { s in map?.hasRoom(named: s) != true } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    field
                    if !suggestions.isEmpty { quickNames }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .background(Paper(seed: 53))
            .navigationTitle(naming.room == nil ? "Add a room" : "Rename room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Name").font(.small).foregroundStyle(Ink.soft).accessibilityHidden(true)
            TextField("Room name", text: $name)
                .font(.bodyText).foregroundStyle(Ink.ink).textInputAutocapitalization(.sentences).submitLabel(.done)
                .onSubmit { save(trimmed) }
                .padding(.horizontal, 14).frame(minHeight: 50).background(Ink.sheet).overlay(CornerFrame())
            if isTaken { Text("You already have a room with this name.").font(.small).foregroundStyle(Ink.ink) }
            Button(naming.room == nil ? "Add" : "Save") { save(trimmed) }.buttonStyle(SlabButtonStyle()).disabled(trimmed.isEmpty || isTaken)
        }
    }

    private var quickNames: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Or pick one").font(.small).foregroundStyle(Ink.soft)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                ForEach(suggestions, id: \.self) { s in
                    Button { save(s) } label: { Text(s).multilineTextAlignment(.center).frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
                }
            }
        }
    }

    private func save(_ text: String) {
        guard !text.isEmpty, map?.hasRoom(named: text, except: naming.room?.id) != true else { return }
        if let room = naming.room { RoomModel.shared.rename(room.id, to: text) } else { RoomModel.shared.addRoom(named: text) }
        dismiss()
    }
}
