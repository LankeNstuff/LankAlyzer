import SwiftUI
import UIKit
import LankCore

/// The way in, with the number found so far.
struct BluetoothCompanionsLink: View {
    let onOpen: () -> Void
    private let model = BluetoothModel.shared

    var body: some View {
        let count = model.companions.count
        Button(action: onOpen) {
            HStack(spacing: 14) {
                Image(systemName: "figure.walk").font(.system(size: 20, weight: .semibold)).foregroundStyle(Ink.ink).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Near you a while").font(.head).foregroundStyle(Ink.ink)
                    Text(count == 0 ? "None so far" : count == 1 ? "1 device" : "\(count.formatted()) devices").font(.small).foregroundStyle(Ink.soft).monospacedDigit()
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.smallBold).foregroundStyle(Ink.soft).accessibilityHidden(true)
            }
            .padding(16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Ink.sheet).overlay(CornerFrame())
    }
}

/// Devices that have stayed in range for ten minutes or more, and with location allowed, only those that moved along.
struct BluetoothCompanions: View {
    private let model = BluetoothModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    // Not a link in the row, because a device that leaves the list would take its open page with it.
    @State private var open: BluetoothDevice?

    var body: some View {
        let found = model.companions
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(intro).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                location
                if model.state != .scanning {
                    BluetoothStateNote(state: model.state)
                } else if found.isEmpty {
                    EmptyNote(title: "None so far", message: model.spotAccess == .allowed
                              ? "Start listening, go somewhere else and open LankAlyzer again there. Anything that came along shows up here."
                              : "Devices appear here after ten minutes in range.")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(found) { d in
                            Button { open = d } label: { BluetoothRow(device: d, note: note(d)) }.buttonStyle(.plain)
                            if d.id != found.last?.id { Hairline().padding(.horizontal, 16) }
                        }
                    }
                    .background(Ink.sheet).overlay(CornerFrame())
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("What this means").font(.head).foregroundStyle(Ink.ink)
                    Text("Usually it's something of your own, or someone travelling with you. Add your own devices to favourites and they are left out.")
                    Text("Many phones, watches and trackers change their address, so this list can miss them. An empty list doesn't prove that nothing is following you. Your iPhone's own alerts for unknown trackers work all the time, so keep those on.")
                }
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 33))
        .navigationTitle("Near you a while")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $open) { BluetoothDetail(device: $0) }
        .onAppear { model.show("companions", sceneActive: scenePhase == .active) }
        .onDisappear { model.hide("companions") }
    }

    private var intro: String {
        model.spotAccess == .allowed
            ? "Devices heard for ten minutes or more that also moved at least 200 metres with you. It only listens while LankAlyzer is open."
            : "Devices heard for ten minutes or more. It only listens while LankAlyzer is open."
    }

    @ViewBuilder private var location: some View {
        switch model.spotAccess {
        case .allowed: EmptyView()
        case .notAsked:
            EmptyNote(title: "Check whether they move with you", message: "Without your location, this also lists things that simply stand nearby, such as a neighbour's TV. Your location is never stored or sent.") {
                Button("Use my location") { model.askForLocation() }.buttonStyle(SlabButtonStyle()).padding(.top, 6)
                    .disabled(model.state != .scanning)
            }
        case .imprecise:
            EmptyNote(title: "Precise Location is off", message: "Turn it on for LankAlyzer in Settings to see which devices move with you.") { settings }
        case .refused:
            EmptyNote(title: "Location isn't allowed", message: "This also lists things that simply stand nearby. Allow location for LankAlyzer in Settings to leave those out.") { settings }
        }
    }

    private var settings: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        .buttonStyle(LineButtonStyle()).padding(.top, 6)
    }

    private func note(_ d: BluetoothDevice) -> String {
        let minutes = Int(d.lastSeen.timeIntervalSince(d.firstSeen) / 60)
        let time = minutes < 120 ? "\(minutes) minutes" : "\(minutes / 60) hours"
        guard d.carried >= BluetoothModel.stayDistance else { return "Near you for \(time)" }
        let far = Measurement(value: (d.carried / 100).rounded(.down) * 100, unit: UnitLength.meters)
        return "Near you for \(time), over at least \(far.formatted(.measurement(width: .abbreviated, usage: .road)))"
    }
}
