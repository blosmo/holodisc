import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Disc packs. Every saved pack, editable.
struct DiscProfilesSettings: View {
    let model: StudioModel
    @State private var expanded: String?
    @State private var issue: String?

    init(model: StudioModel, expanded: String? = nil) {
        self.model = model
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        Section {
            if model.discProfiles.profiles.isEmpty {
                Text(DiscSetupCopy.noPacks).foregroundStyle(.secondary)
            }
            ForEach(model.discProfiles.profiles) { profile in
                DisclosureGroup(isExpanded: Binding(get: { expanded == profile.id },
                                                    set: { expanded = $0 ? profile.id : nil })) {
                    // A saved change must refill the fields.
                    DiscProfileEditor(model: model, profile: profile).id(profile)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                        Text("\(profile.kind) · \(Self.origin(profile))").font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture { expanded = expanded == profile.id ? nil : profile.id }
                }
            }
            HStack {
                Button(DiscSetupCopy.setUpPack) { model.openDiscSetup(from: .settings) }
                    .disabled(model.isBurnActive)
                Button(DiscSetupCopy.importPack, action: importProfile)
            }
            if let issue { Text(issue).foregroundStyle(Theme.warn) }
        } header: {
            Text(DiscSetupCopy.packs)
        }
    }

    private static func origin(_ profile: DiscProfile) -> String {
        guard profile.source == .measured else { return DiscSetupCopy.fromList }
        return profile.ringsSeen ? DiscSetupCopy.measuredAndSeen : DiscSetupCopy.measured
    }

    private func importProfile() {
        guard let url = model.openPanel(types: [.json], multiple: false).first else { return }
        do {
            var profile = try DiscProfile.importing(Data(contentsOf: url, options: .mappedIfSafe))
            // Never replace a profile the person already has.
            profile.id = UUID().uuidString
            try model.saveDiscProfile(profile)
            issue = nil
            expanded = profile.id
        } catch { issue = error.localizedDescription }
    }
}

struct DiscProfileEditor: View {
    let model: StudioModel
    let profile: DiscProfile
    @State private var edit: DiscProfile
    @State private var issue: String?
    @State private var confirmsDelete = false
    @State private var adjusts = Self.startsAdjusting
    /// Only the screenshot run turns this on.
    static var startsAdjusting = false

    init(model: StudioModel, profile: DiscProfile) {
        self.model = model
        self.profile = profile
        _edit = State(initialValue: profile)
    }

    /// Why these values cannot be saved.
    private var problem: String? {
        do { _ = try edit.checked(); return nil } catch { return error.localizedDescription }
    }

    private static let millimetres = FloatingPointFormatStyle<Double>().precision(.fractionLength(0...4))

    var body: some View {
        note(DiscSetupCopy.source(profile))
        TextField(DiscSetupCopy.name, text: $edit.name)
        DisclosureGroup(DiscSetupCopy.adjust, isExpanded: $adjusts) {
            LabeledContent(DiscSetupCopy.twist) {
                HStack(spacing: 8) {
                    Slider(value: $edit.twistDeg, in: -45...45)
                        .labelsHidden()
                        .accessibilityLabel(DiscSetupCopy.twist)
                    TextField(DiscSetupCopy.twist, value: $edit.twistDeg,
                              format: .number.precision(.fractionLength(0...1)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                    Text("°").accessibilityHidden(true)
                }
            }
            note(DiscSetupCopy.twistHelp)
            if edit.format != .cd {
                Picker(DiscSetupCopy.readAhead, selection: readAhead) {
                    ForEach(0...DiscProfile.maxReadAhead, id: \.self) { Text(DiscSetupCopy.readAhead($0)).tag($0) }
                }
                note(DiscSetupCopy.readAheadHelp)
            }
            if edit.format == .cd {
                Toggle(DiscSetupCopy.plainRing, isOn: $edit.plainRing)
                note(DiscSetupCopy.plainRingHelp)
            }
            TextField(DiscSetupCopy.innerEdge, value: edge(\.innerMm), format: Self.millimetres)
            TextField(DiscSetupCopy.outerEdge, value: edge(\.outerMm), format: Self.millimetres)
            if !facts.isEmpty { note(facts) }
        }
        if let text = problem ?? issue { Text(text).foregroundStyle(Theme.warn) }
        HStack {
            Button(DiscSetupCopy.saveChanges) {
                attempt {
                    var changed = edit
                    changed.twistDeg = (changed.twistDeg * 10).rounded() / 10
                    try model.updateDiscProfile(changed)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(edit == profile || problem != nil)
            Button(DiscSetupCopy.measureAgain) { model.openDiscSetup(from: .settings, again: profile) }
                .disabled(model.isBurnActive)
            Button(DiscSetupCopy.exportPack, action: export)
            Spacer()
            Button(DiscSetupCopy.delete, role: .destructive) { confirmsDelete = true }
        }
        .confirmationDialog(DiscSetupCopy.deleteTitle(profile.name), isPresented: $confirmsDelete) {
            Button(DiscSetupCopy.delete, role: .destructive) { model.deleteDiscProfile(profile.id) }
        } message: {
            Text(DiscSetupCopy.deleteHelp)
        }
    }

    private var readAhead: Binding<Int> {
        Binding(get: { edit.readAhead ?? 0 },
                set: { blocks in attempt { edit = try edit.withReadAhead(blocks) } })
    }

    /// The field shows four decimals and hands that text back when it loses the focus. Only a number
    /// the person changed may replace the exact edge.
    private func edge(_ path: WritableKeyPath<DiscProfile, Double>) -> Binding<Double> {
        Binding(get: { edit[keyPath: path] }, set: { typed in
            if typed.formatted(Self.millimetres) != edit[keyPath: path].formatted(Self.millimetres) { edit[keyPath: path] = typed }
        })
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `Code 97:26.66 · ±0.3°`
    private var facts: String {
        [profile.mediaId.isEmpty ? nil : DiscSetupCopy.code(profile.mediaId),
         profile.rmsDeg.map { String(format: "±%.1f°", $0) }].compactMap { $0 }.joined(separator: " · ")
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = profile.name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: " ")
            + ".holodisc-disc.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try profile.exported().write(to: url, options: .atomic) }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work(); issue = nil } catch { issue = error.localizedDescription }
    }
}
