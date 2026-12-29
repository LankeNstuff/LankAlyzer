import SwiftUI
import UIKit
import LankCore

/// How to build the "LankAlyzer" shortcut that passes Wi-Fi details from Apple's Shortcuts app to this one.
struct ShortcutGuide: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                intro
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle("Build it once")
                    steps
                }
                tryIt
                liveGraph
                Text("The wording in Shortcuts can differ slightly between iOS versions.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Paper(seed: 43))
        .navigationTitle("Shortcut")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Display("shortcut.", size: 46)
            Ticks(seed: 43)
            Text("iOS keeps signal strength and channel away from apps, but lets Apple's Shortcuts app read them. This shortcut passes them on.")
                .font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 20) {
            GuideStep(number: 1, title: "Make a new shortcut", text: "Open Shortcuts and name the new shortcut exactly LankAlyzer.") {
                Button { copyName() } label: { Label(copied ? "Copied" : "Copy name", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(LineButtonStyle())
                Button { openShortcuts() } label: { Label("Open Shortcuts", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(LineButtonStyle())
            }
            Hairline()
            GuideStep(number: 2, title: "Read the details",
                      text: "Add the action Get Network Details, then tap the detail in it to choose which one it reads. Add it once for each of these.") {
                details
            }
            Hairline()
            GuideStep(number: 3, title: "Send them here",
                      text: "Add the action Log Wi-Fi Reading from LankAlyzer. Tap each box and pick the matching value from the actions above. Leave the other boxes empty.") { EmptyView() }
            Hairline()
            GuideStep(number: 4, title: "Allow it", text: "The first time it runs, Shortcuts may ask for permission. Choose Allow.") { EmptyView() }
        }
        .card()
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.fields, id: \.name) { field in
                HStack(spacing: 10) {
                    Text(field.name).font(field.needed ? .bodyBold : .bodyText).foregroundStyle(Ink.ink)
                    Spacer(minLength: 8)
                    Text(field.needed ? "Needed" : "Optional").font(field.needed ? .smallBold : .small).foregroundStyle(field.needed ? Ink.ink : Ink.soft)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                Hairline()
            }
        }
    }

    private static let fields: [(name: String, needed: Bool)] = [
        ("RSSI", true), ("Channel Number", true), ("Network Name", false), ("BSSID", false),
        ("Noise", false), ("TX Rate", false), ("RX Rate", false), ("Wi-Fi Standard", false),
    ]

    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Try it")
            VStack(alignment: .leading, spacing: 14) {
                LastReading()
                Button("Get a reading") { model.runShortcut() }.buttonStyle(SlabButtonStyle())
                Text("This opens Shortcuts and runs the one named LankAlyzer. Come back here afterwards if you aren't brought back.")
                    .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        }
    }

    private var liveGraph: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("For a live graph")
            VStack(alignment: .leading, spacing: 20) {
                GuideStep(number: 1, title: "Repeat it", text: "Add the action Repeat, set it to 60 times, and drag all the other actions inside it.") { EmptyView() }
                Hairline()
                GuideStep(number: 2, title: "Slow it down", text: "Add the action Wait as the last one inside Repeat, set to 1 second.") { EmptyView() }
            }
            .card()
            Text("Optional. One run then sends about a minute of readings, which draw the signal line on the live screen.")
                .font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyName() {
        UIPasteboard.general.string = "LankAlyzer"
        copied = true
        copies += 1
    }

    private func openShortcuts() {
        if let url = URL(string: "shortcuts://create-shortcut") { openURL(url) }
    }
}

private struct GuideStep<Extra: View>: View {
    let number: Int, title: String, text: String
    @ViewBuilder var extra: Extra

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)").font(.head).foregroundStyle(.white).frame(minWidth: 34, minHeight: 34)
                .background(SlabShape(notch: 8).fill(Ink.ink)).accessibilityLabel("Step \(number)")
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.head).foregroundStyle(Ink.ink).padding(.top, 6)
                Text(text).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                extra
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
