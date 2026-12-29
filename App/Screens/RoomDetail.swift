import SwiftUI
import LankCore

/// One room: what was measured, and two ways to measure again.
struct RoomDetail: View {
    let roomID: UUID

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var naming: RoomNaming?
    @State private var asksToDelete = false
    @State private var doomed: RoomMeasurement?
    @State private var asksToDeleteMeasurement = false

    private var rooms: RoomModel { RoomModel.shared }

    var body: some View {
        let room = rooms.room(roomID)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let room { details(room) } else { EmptyNote(title: "Room not found", message: "This room is not on the map of the network you are using.") }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 59))
        .navigationTitle("Room")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let room { menu(room) }
            }
        }
        .sheet(item: $naming) { RoomNameSheet(naming: $0) }
        .alert("Delete this room?", isPresented: $asksToDelete) {
            Button("Delete", role: .destructive) {
                rooms.delete(roomID)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The room and all its measurements will be removed.")
        }
        .sensoryFeedback(trigger: rooms.outcome) { _, now in
            guard let now, now.roomID == roomID else { return nil }
            return now.isSuccess ? .success : .warning
        }
        .task(id: rooms.outcome) {
            // Good news needs no closing. Problems stay until they are read.
            guard let o = rooms.outcome, o.roomID == roomID, o.isSuccess else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { rooms.dismissOutcome() }
        }
    }

    private func menu(_ room: Room) -> some View {
        Menu {
            Button { naming = .rename(room) } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { asksToDelete = true } label: { Label("Delete room", systemImage: "trash") }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    @ViewBuilder private func details(_ room: Room) -> some View {
        SkyBanner(seed: seed, active: false, minHeight: 150) {
            VStack(alignment: .leading, spacing: 8) {
                if model.isDemo { Tag("Demo") }
                SlabLabel(text: room.name, size: 30).accessibilityAddTraits(.isHeader)
            }
        }
        if let m = room.latestSignal, let rssi = m.rssi { LevelCard(measurement: m, rssi: rssi) }
        if rooms.pending?.roomID == roomID {
            PendingCard()
        } else if let test = rooms.test, test.roomID == roomID {
            TestCard(done: test.done)
        } else {
            if let o = rooms.outcome, o.roomID == roomID { OutcomeCard(outcome: o) }
            RoomActions(roomID: roomID)
        }
        if room.measurements.isEmpty {
            EmptyNote(title: "Nothing measured yet", message: "Stand where you normally use your devices in this room, then measure.")
        } else {
            LatestFacts(room: room)
            past(room)
        }
    }

    private func past(_ room: Room) -> some View {
        let shown = Array(room.measurements.reversed())
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Measurements", trailing: "Newest first")
            VStack(spacing: 0) {
                ForEach(shown) { m in
                    MeasurementRow(measurement: m) {
                        doomed = m
                        asksToDeleteMeasurement = true
                    }
                    if m.id != shown.last?.id { Hairline().padding(.horizontal, 16) }
                }
            }
            .background(Ink.sheet).overlay(CornerFrame())
            if shown.count >= Room.measurementLimit {
                Text("Only the latest \(Room.measurementLimit) are kept.").font(.small).foregroundStyle(Ink.soft)
            }
        }
        .alert("Delete this measurement?", isPresented: $asksToDeleteMeasurement, presenting: doomed) { m in
            Button("Delete", role: .destructive) { rooms.delete(measurement: m.id, from: roomID) }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("Taken \(RoomText.moment(m.date)).")
        }
    }

    /// Every room gets its own artwork, and keeps it.
    private var seed: Int { roomID.uuidString.utf8.reduce(17) { $0 &* 31 &+ Int($1) } }
}

// MARK: - Measuring

private struct RoomActions: View {
    let roomID: UUID
    @Environment(AppModel.self) private var model

    var body: some View {
        let rooms = RoomModel.shared
        let signalObstacle = rooms.obstacle(for: roomID), testObstacle = rooms.obstacle(for: roomID, needsRouter: true)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Button("Measure here") { rooms.measure(roomID) }.buttonStyle(SlabButtonStyle()).disabled(signalObstacle != nil || rooms.test != nil)
                note("Opens Shortcuts and runs your LankAlyzer shortcut. Readings that arrive in the next two minutes are averaged for this room.")
                if !model.isDemo {
                    NavigationLink { ShortcutGuide() } label: { Text("Set up the shortcut").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
                }
            }
            Hairline()
            VStack(alignment: .leading, spacing: 10) {
                Button { rooms.testConnection(roomID) } label: { Text("Test connection here").frame(maxWidth: .infinity) }
                    .buttonStyle(LineButtonStyle()).disabled(testObstacle != nil || rooms.test != nil || rooms.pending != nil)
                note("Contacts your router with \(RoomModel.pingCount) pings to measure delay and lost replies. Works without the shortcut.")
            }
            if let why = testObstacle {
                Label(why, systemImage: "info.circle").font(.small).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
            } else if rooms.pending != nil || rooms.test != nil {
                Label(rooms.test != nil ? "Another room is being tested right now." : "Another room is still waiting for readings. Measuring here ends that.", systemImage: "info.circle")
                    .font(.small).foregroundStyle(Ink.ink).fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }
}

private struct PendingCard: View {
    var body: some View {
        let rooms = RoomModel.shared
        let count = rooms.pending?.samples.count ?? 0
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView().accessibilityHidden(true)
                Text(count == 0 ? "Waiting for a reading" : "\(AirText.count(count, "reading")) so far").font(.head).foregroundStyle(Ink.ink).monospacedDigit()
            }
            Text(text(rooms, count)).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            if rooms.isOverdue {
                NavigationLink { ShortcutGuide() } label: { Text("Set up the shortcut").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
            }
            if count > 0 { Button("Done") { rooms.finishMeasuring() }.buttonStyle(SlabButtonStyle()) }
            Button { rooms.cancelMeasuring() } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
        }
        .card()
    }

    private func text(_ rooms: RoomModel, _ count: Int) -> String {
        if let other = rooms.pending?.otherNetwork { return "The last reading came from \(other), which is not this room's network, so it was left out." }
        if count > 0 { return "Stay in the room. This finishes by itself once no more readings arrive." }
        if rooms.isOverdue { return "Nothing has arrived yet. You may still need to set up the shortcut. It must be named LankAlyzer and end with Log Wi-Fi Reading." }
        return "Stay in the room while Shortcuts reads the signal, then come back here."
    }
}

private struct TestCard: View {
    let done: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Testing the connection").font(.head).foregroundStyle(Ink.ink)
            ProgressView(value: Double(min(done, RoomModel.pingCount)), total: Double(RoomModel.pingCount)).tint(Ink.cobalt)
                .accessibilityLabel("Pings finished")
            Text("Contacting your router. Stay in the room for a few seconds.").font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            Button { RoomModel.shared.cancelTest() } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
        }
        .card()
    }
}

private struct OutcomeCard: View {
    let outcome: RoomModel.Outcome
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(outcome.title, systemImage: outcome.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.head).foregroundStyle(outcome.isSuccess ? Ink.ink : Ink.alert)
            if let m = outcome.message { Text(m).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true) }
            if outcome.isAboutShortcut {
                NavigationLink { ShortcutGuide() } label: { Text("Show me how").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
            }
            if !outcome.isSuccess {
                Button { RoomModel.shared.dismissOutcome() } label: { Text("Close").frame(maxWidth: .infinity) }.buttonStyle(LineButtonStyle())
            }
        }
        .card()
    }
}

// MARK: - Results

private struct LevelCard: View {
    let measurement: RoomMeasurement
    let rssi: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Signal, \(RoomText.moment(measurement.date))").font(.small).foregroundStyle(Ink.soft)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(rssi)").font(.display(46)).tracking(-1.8).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                Text("dBm").font(.bodyBold)
                Spacer(minLength: 8)
                Text(SignalQuality(rssi: rssi).rawValue).font(.head)
            }
            .foregroundStyle(Ink.ink)
        }
        .accessibilityElement(children: .combine)
        .card()
    }
}

private struct LatestFacts: View {
    let room: Room

    var body: some View {
        let rows = facts
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Latest details")
            VStack(spacing: 0) {
                ForEach(rows, id: \.name) { f in FactRow(f.name, f.value, last: f.name == rows.last?.name) }
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(Ink.sheet).overlay(CornerFrame())
        }
    }

    private var facts: [(name: String, value: String)] {
        var out: [(name: String, value: String)] = []
        if let m = room.latestSignal {
            if room.signalCount > 1, let a = room.averageRSSI { out.append(("Average of all visits", "\(a) dBm")) }
            if let n = m.noise { out.append(("Noise", "\(n) dBm")) }
            if let s = m.snr { out.append(("Signal above noise", "\(s) dB")) }
            if let c = m.channel { out.append(("Channel", "\(c)")) }
            if let b = m.band { out.append(("Band", b.rawValue)) }
            if let b = m.bssid { out.append(("Access point", b.description)) }
            if let t = m.txMbps { out.append(("Link speed", "\(RoomText.whole(t)) Mbps")) }
            out.append(("Readings averaged", "\(m.samples)"))
        }
        if let c = room.latestConnection {
            if let d = c.delayMs { out.append(("Router delay", RoomText.ms(d))) }
            if let j = c.jitterMs { out.append(("Jitter", RoomText.ms(j))) }
            if let l = c.lossPercent { out.append(("Pings lost", "\(RoomText.whole(l))%")) }
            out.append(("Connection tested", RoomText.moment(c.date)))
        }
        return out
    }
}

private struct MeasurementRow: View {
    let measurement: RoomMeasurement
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.bodyBold).foregroundStyle(Ink.ink).monospacedDigit()
                if let detail { Text(detail).font(.small).foregroundStyle(Ink.soft) }
                Text(RoomText.moment(measurement.date)).font(.small).foregroundStyle(Ink.soft)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button(action: delete) {
                Image(systemName: "trash").font(.system(size: 17)).foregroundStyle(Ink.ink).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Delete measurement from \(RoomText.moment(measurement.date))")
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
    }

    private var title: String {
        if let r = measurement.rssi { return "\(r) dBm, \(SignalQuality(rssi: r).rawValue.lowercased())" }
        return "Connection test"
    }
    private var detail: String? { measurement.isConnectionTest ? RoomText.connection(measurement) : RoomText.channel(measurement) }
}

// MARK: - Words

enum RoomText {
    static func whole(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0))) }
    static func ms(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 10 ? 1 : 0))) + " ms" }

    static func day(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? "today" : d.formatted(date: .abbreviated, time: .omitted)
    }
    static func moment(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(d) ? "today at \(time)" : "\(d.formatted(date: .abbreviated, time: .omitted)) at \(time)"
    }
    static func channel(_ m: RoomMeasurement) -> String? {
        let parts = [m.channel.map { "Channel \($0)" }, m.band?.rawValue].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    static func connection(_ m: RoomMeasurement) -> String {
        [m.delayMs.map { "Router delay \(ms($0))" }, m.lossPercent.map { "\(whole($0))% lost" }].compactMap { $0 }.joined(separator: ", ")
    }
}
