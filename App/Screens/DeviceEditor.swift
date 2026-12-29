import SwiftUI
import LankCore

/// What the editor opens with. The key keeps the label on the right network even if Wi-Fi changes meanwhile.
struct DeviceEditing: Identifiable {
    let device: NetDevice
    let label: DeviceLabel?
    let key: String
    var id: String { device.id }
}

extension AppModel {
    func editing(_ d: NetDevice) -> DeviceEditing? {
        labelKey(for: d).map { DeviceEditing(device: d, label: label(for: d), key: $0) }
    }

    func setTrusted(_ on: Bool, for d: NetDevice) {
        var l = label(for: d) ?? DeviceLabel()
        l.isTrusted = on
        setLabel(l, for: d)
    }
}

/// Nickname, kind, note and trust for one device.
struct DeviceEditor: View {
    let subject: DeviceEditing

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var note: String
    @State private var kind: DeviceKind?
    @State private var isMine: Bool
    @State private var confirmingRemoval = false

    init(subject: DeviceEditing) {
        self.subject = subject
        _name = State(initialValue: subject.label?.nickname ?? "")
        _note = State(initialValue: subject.label?.note ?? "")
        _kind = State(initialValue: subject.label?.kind)
        _isMine = State(initialValue: subject.label?.isTrusted ?? false)
    }

    private var edited: DeviceLabel { DeviceLabel(nickname: name, note: note, isTrusted: isMine, kind: kind).tidied }

    private var hasChanges: Bool {
        let new = edited, old = subject.label
        return new.nickname != old?.nickname || new.note != old?.note || new.isTrusted != (old?.isTrusted ?? false) || new.kind != old?.kind
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    nameField
                    kindMenu
                    noteField
                    mine
                    if let warning { caption(warning) }
                    if subject.label != nil { removeButton }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(Paper(seed: 29))
            .navigationTitle("Edit device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
        .tint(Ink.cobalt)
        .interactiveDismissDisabled(hasChanges)
    }

    private func save() {
        if hasChanges { model.setLabel(edited, for: subject.device, key: subject.key) }
        dismiss()
    }

    // MARK: Fields

    private var nameField: some View {
        section("Name") {
            TextField("Name", text: $name, prompt: Text(subject.device.displayName).foregroundStyle(Ink.soft))
                .font(.bodyText).foregroundStyle(Ink.ink).submitLabel(.done)
                .padding(.horizontal, 12).frame(minHeight: 48)
                .background(Ink.sheet).overlay(CornerFrame())
                .onChange(of: name) { _, now in
                    if now.count > DeviceLabel.maxNickname { name = String(now.prefix(DeviceLabel.maxNickname)) }
                }
        }
    }

    private var noteField: some View {
        section("Note") {
            TextField("Note", text: $note, prompt: Text("Where it is, or whose it is").foregroundStyle(Ink.soft), axis: .vertical)
                .font(.bodyText).foregroundStyle(Ink.ink).lineLimit(3...8)
                .padding(12).frame(minHeight: 48)
                .background(Ink.sheet).overlay(CornerFrame())
                .onChange(of: note) { _, now in
                    if now.count > DeviceLabel.maxNote { note = String(now.prefix(DeviceLabel.maxNote)) }
                }
        }
    }

    private var automatic: String {
        subject.device.kind == .unknown ? "Automatic" : "Automatic, \(subject.device.kind.rawValue)"
    }

    private var kindMenu: some View {
        section("Kind") {
            Menu {
                Picker("Kind", selection: $kind) {
                    Text(automatic).tag(DeviceKind?.none)
                    ForEach(DeviceKind.allCases.filter { $0 != .unknown }, id: \.self) { k in
                        Label(k.rawValue, systemImage: k.symbol).tag(DeviceKind?.some(k))
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: (kind ?? subject.device.kind).symbol).accessibilityHidden(true)
                    Text(kind?.rawValue ?? automatic).font(.bodyText).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down").font(.footnote.weight(.bold)).accessibilityHidden(true)
                }
                .foregroundStyle(Ink.ink).padding(.horizontal, 12).frame(minHeight: 48)
                .background(Ink.sheet).overlay(CornerFrame()).contentShape(Rectangle())
            }
            .accessibilityLabel("Kind of device")
            .accessibilityValue(kind?.rawValue ?? automatic)
        }
    }

    private var mine: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $isMine) { Text("This is mine").font(.bodyBold).foregroundStyle(Ink.ink) }
                .tint(Ink.cobalt).frame(minHeight: 44)
            caption("Your devices get a checkmark and are never reported as new.")
        }
        .card()
    }

    private var warning: String? {
        switch DeviceBook.hold(on: subject.device, label: subject.label) {
        case .firm: return nil
        case .privateAddress: return "This device uses a private address, which it may change. After that, the app can't tell it's the same device and this name is lost."
        case .addressOnly: return "This device has only shown its address. The name stays as long as a scan finds it there at least once a week."
        }
    }

    private var removeButton: some View {
        Button(role: .destructive) { confirmingRemoval = true } label: { Text("Remove name and details").frame(maxWidth: .infinity) }
            .buttonStyle(LineButtonStyle())
            .confirmationDialog("Remove name and details?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    model.removeLabel(for: subject.device, key: subject.key)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The device goes back to its original name. Its note and checkmark are removed too.")
            }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.smallBold).foregroundStyle(Ink.ink).accessibilityHidden(true)
            content()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.small).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }
}
