import AppKit
import HoloDiscCore
import Observation
import SwiftUI

/// Measure one pack of discs and save it. One screen, one main button.
struct DiscSetupSheet: View {
    @Bindable var setup: DiscSetupModel
    private enum Field { case leave, search }
    @FocusState private var focus: Field?

    private var isWorking: Bool { if case .working = setup.step { true } else { false } }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch setup.step {
                case .choose: choose
                case .products: products
                case .working(let work): working(work)
                case .reload:
                    centered(DiscSetupCopy.reloadTitle, DiscSetupCopy.reload) { symbol("opticaldisc") }
                case .look:
                    centered(DiscSetupCopy.lookTitle, DiscSetupCopy.look) { SetupDiscDiagram() }
                case .faint:
                    centered(DiscSetupCopy.faintTitle, DiscSetupCopy.faint) { symbol("opticaldisc") }
                case .ready:
                    if let pack = setup.saved {
                        centered(DiscSetupCopy.ready(pack.format), DiscSetupCopy.saved(pack.name)) { symbol("checkmark.circle") }
                    }
                case .problem(let text, _):
                    centered(DiscSetupCopy.problemTitle, text) { symbol("exclamationmark.triangle", tint: Theme.warn) } detail: {
                        if setup.timingLog != nil { timingLog }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footer
                .controlSize(isWorking ? .regular : .large)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        // A burn has the size of the burn sheet.
        .frame(width: isWorking ? 600 : 520, height: isWorking ? 580 : 460)
        .tint(Theme.accent)
        // A click outside or Escape must not hide a running burn.
        .interactiveDismissDisabled(setup.isWorking)
        .onExitCommand(perform: setup.close)
        // Never on the button that burns: a stray key must not start a burn.
        .defaultFocus($focus, .leave)
        .task { await setup.watchDrive() }
    }

    // MARK: Choose

    /// The disc in the drive decides what this screen says and which button it has.
    private var choose: some View {
        let state = setup.state
        return centered(DiscSetupCopy.title(state), state == .problem ? setup.reason ?? "" : DiscSetupCopy.text(state, setup.format ?? .cd)) {
            if state == .blank { SetupDiscDiagram() } else { symbol("opticaldisc") }
        } detail: {
            if let again = setup.again { Text(DiscSetupCopy.updates(again.name)).foregroundStyle(.secondary) }
            if setup.drives.count > 1, let drive = setup.drive {
                Picker(DiscSetupCopy.drive, selection: Binding(get: { drive }, set: { setup.select($0) })) {
                    ForEach(setup.drives) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if state == .blank, setup.drive?.isVirtual == false, ParallelsWatch.shared.isOpen { ParallelsNotice() }
            if state != .list {
                Button(DiscSetupCopy.noSpareDisc, action: setup.showProducts)
                    .buttonStyle(.link)
                    .controlSize(.regular)
            }
        }
    }

    // MARK: Product list

    private var products: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(DiscSetupCopy.listTitle, DiscSetupCopy.list)
            TextField(DiscSetupCopy.search, text: $setup.search)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focus, equals: .search)
                .onAppear { focus = .search }
            if setup.canFilterProducts {
                Picker(DiscSetupCopy.discType, selection: $setup.type) {
                    Text(DiscSetupCopy.allTypes).tag(DiscProfile.Format?.none)
                    ForEach(DiscProfile.Format.allCases, id: \.self) { Text(DiscSetupCopy.type($0)).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(DiscSetupCopy.discType)
            }
            let listed = setup.products
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(listed) { product in
                        Button { setup.choose(product.profile) } label: { productRow(product) }
                            .buttonStyle(.plain)
                    }
                }
                if listed.isEmpty { Text(DiscSetupCopy.noMatch).foregroundStyle(.secondary).padding(.top, 20) }
            }
            if let text = setup.issue {
                Text(text).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
    }

    private func productRow(_ product: DiscSetupModel.Product) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(product.profile.name).font(.body.weight(.medium))
            Text([product.profile.kind, product.profile.hubCode, product.sameCode ? DiscSetupCopy.sameCode : nil]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .studioGroupSurface(cornerRadius: 8)
        .contentShape(Rectangle())
    }

    // MARK: Burn, measure and look

    /// The burn sheet shows a running burn with the same parts.
    private func working(_ work: DiscSetupModel.Work) -> some View {
        let burning = work == .burning
        return VStack(spacing: 0) {
            BurnSessionHeader(title: burning ? DiscSetupCopy.burning : DiscSetupCopy.measuring, detail: DiscSetupCopy.keep) {}
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let picture = setup.picture { chamber(picture, burning: burning) }
                ZStack(alignment: .top) {
                    // After a burn this keeps the height of its notes, so that the disc does not jump.
                    if let progress = setup.burnProgress, setup.picture?.rings != nil {
                        BurnProgressView(progress: progress, receivedAt: setup.burnProgressReceivedAt)
                            .opacity(burning ? 1 : 0)
                            .accessibilityHidden(!burning)
                    }
                    if !burning { measurement }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    private var measurement: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            StageProgressView(label: DiscSetupCopy.measuring, trailing: measuredPercent, fraction: setup.measured,
                              elapsedSeconds: max(0, context.date.timeIntervalSince(setup.measuringSince))) {}
        }
    }

    private var measuredPercent: String { "\(Int((setup.measured * 100).rounded(.down)))%" }

    private func chamber(_ picture: DiscSetupModel.Picture, burning: Bool) -> some View {
        let progress = setup.burnProgress, isVirtual = setup.drive?.isVirtual == true
        let edge = picture.map.coveredRadiusMm
        return BurnChamber(
            laser: burning ? .init(format: picture.format, isVirtual: isVirtual,
                                   speed: BurnSpeed.max.displayLabel(format: picture.format, probe: setup.probe),
                                   light: progress?.stage == .completed ? Theme.ok : .laserActive) : nil,
            radius: burning ? (progress?.radiusMm ?? edge.lowerBound, edge.upperBound) : nil,
            status: burning ? "\(Int(((progress?.fraction ?? 0) * 100).rounded()))%" : measuredPercent
        ) {
            LaserBurnMetalView(field: picture.rings ?? .blank(), fieldVersion: picture.rings == nil ? 0 : 1,
                               progress: progress, radialMap: picture.map, isPreparing: false, isVirtual: isVirtual,
                               format: picture.format,
                               readback: burning ? nil : picture.rings == nil ? .plain : .field)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var timingLog: some View {
        VStack(spacing: 10) {
            Text(DiscSetupCopy.logHint).foregroundStyle(.secondary)
            Button(DiscSetupCopy.saveLog, action: setup.saveTimingLog)
            if let text = setup.issue { Text(text).foregroundStyle(Theme.warn) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Buttons

    @ViewBuilder private var footer: some View {
        HStack(spacing: 10) {
            switch setup.step {
            case .choose:
                leave(DiscSetupCopy.cancel, action: setup.close)
                Spacer()
                next
            case .products:
                leave(DiscSetupCopy.back, action: setup.goBack)
                Spacer()
            case .working(.burning):
                CancelBurnButton(isVirtual: setup.drive?.isVirtual == true, isCancelling: setup.isStopping, action: setup.stop)
                    .disabled(!setup.canStop)
                Spacer()
            case .working(.measuring):
                Button(setup.isStopping ? DiscSetupCopy.stopping : DiscSetupCopy.stop, action: setup.stop)
                    .disabled(!setup.canStop)
                Spacer()
            case .look:
                Spacer()
                Button(DiscSetupCopy.ringsFaint) { setup.answerRings(seen: false) }
                primary(DiscSetupCopy.ringsSeen) { setup.answerRings(seen: true) }
            case .reload:
                leave(DiscSetupCopy.cancel, action: setup.close)
                Spacer()
                Button(DiscSetupCopy.openTray, action: setup.openTray).disabled(!setup.canMeasureReloadedDisc)
                primary(DiscSetupCopy.measure, action: setup.measureReloadedDisc).disabled(!setup.canMeasureReloadedDisc)
            case .faint, .ready:
                Spacer()
                primary(DiscSetupCopy.done, action: setup.close)
            case .problem(_, let useList):
                leave(DiscSetupCopy.back, action: setup.goBack)
                Spacer()
                if useList { primary(DiscSetupCopy.listTitle, action: setup.showProducts) }
            }
        }
    }

    /// The one main button of the setup screen.
    @ViewBuilder private var next: some View {
        switch setup.state {
        case .blank:
            // No Return key here. This button writes to a disc.
            Button(DiscSetupCopy.burnTest, action: setup.burnTestDisc).buttonStyle(.borderedProminent)
        case .finished: primary(DiscSetupCopy.measure, action: setup.measureFinishedDisc)
        case .list: primary(DiscSetupCopy.listTitle, action: setup.showProducts)
        case .checking: Button(DiscSetupCopy.checkAgain, action: setup.checkDisc).disabled(true)
        case .noDrive, .empty, .other, .problem: Button(DiscSetupCopy.checkAgain, action: setup.checkDisc)
        }
    }

    private func leave(_ title: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action).keyboardShortcut(.cancelAction).focused($focus, equals: .leave)
    }

    private func primary(_ title: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    }

    // MARK: Parts

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func symbol(_ name: String, tint: Color = Theme.accent) -> some View {
        Image(systemName: name)
            .font(.system(size: 52, weight: .light))
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }

    private func centered<Art: View, Detail: View>(_ title: String, _ text: String, @ViewBuilder art: () -> Art,
                                                   @ViewBuilder detail: () -> Detail) -> some View {
        VStack(spacing: 18) {
            art()
            VStack(spacing: 6) {
                Text(title).font(.title2.weight(.semibold))
                Text(text)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 400)
            detail()
        }
        .padding(24)
    }

    private func centered<Art: View>(_ title: String, _ text: String, @ViewBuilder art: () -> Art) -> some View {
        centered(title, text, art: art, detail: { EmptyView() })
    }
}

/// The test disc as it looks under a lamp: four plain rings.
private struct SetupDiscDiagram: View {
    var body: some View {
        Canvas { context, size in
            let scale = Double(min(size.width, size.height)) / 122 // Room for the outline.
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func circle(_ radius: Double) -> Path {
                let r = CGFloat(radius * scale)
                return Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
            }
            context.fill(circle(60), with: .color(Theme.canvas))
            for ring in DiscProfile.setupRings {
                context.stroke(circle((ring.lowerBound + ring.upperBound) / 2), with: .color(Theme.accent),
                               lineWidth: CGFloat((ring.upperBound - ring.lowerBound) * scale))
            }
            context.stroke(circle(60), with: .color(.secondary.opacity(0.5)), lineWidth: 1)
            context.stroke(circle(20), with: .color(.white.opacity(0.25)), lineWidth: 1)
            context.fill(circle(7.5), with: .color(.white.opacity(0.35)))
        }
        .frame(width: 168, height: 168)
        .accessibilityHidden(true)
    }
}

/// Parallels can take a USB drive in the middle of a burn. The notice does not block.
@MainActor
@Observable
final class ParallelsWatch {
    static let shared = ParallelsWatch()
    private(set) var isOpen = false

    private init() {
        check()
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Self.shared.check() }
            }
        }
    }

    private func check() {
        isOpen = NSRunningApplication.runningApplications(withBundleIdentifier: "com.parallels.desktop.console")
            .contains { !$0.isTerminated }
    }
}

struct ParallelsNotice: View {
    var body: some View {
        NativeBanner(text: DiscSetupCopy.parallels, symbol: "exclamationmark.triangle.fill", tone: .warn)
    }
}

/// Burn sheet: which pack is in the drive.
struct DiscPackPicker: View {
    let model: StudioModel
    let format: DiscProfile.Format

    var body: some View {
        Group {
            if model.discProfiles.profiles.contains(where: { $0.format == format }) { picker } else { first }
        }
        .controlSize(.large)
    }

    /// No pack of this type yet. The burn stays possible.
    private var first: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(DiscSetupCopy.setUpFirst).font(.headline)
                Text(DiscSetupCopy.setUpFirstText).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(DiscSetupCopy.setUp) { model.openDiscSetup(from: .burnSheet) }
        }
        .padding(14)
        .studioGroupSurface(cornerRadius: 12)
    }

    private var picker: some View {
        let active = model.discProfile(for: format.discFormat)
        return VStack(alignment: .leading, spacing: 8) {
            Text(DiscSetupCopy.pack).font(.headline)
            HStack(spacing: 8) {
                Text(active?.name ?? DiscSetupCopy.none)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Menu(DiscSetupCopy.change) {
                    ForEach(model.discProfiles.matching(format, probe: model.insertedDisc)) { pack in
                        choice(pack.name, selected: pack.id == active?.id) {
                            model.chooseDiscProfile(pack.id, for: format)
                        }
                    }
                    choice(DiscSetupCopy.none, selected: active == nil) { model.chooseDiscProfile(nil, for: format) }
                    Divider()
                    Button(DiscSetupCopy.setUpPackMenu) { model.openDiscSetup(from: .burnSheet) }
                }
                .fixedSize()
            }
            if active == nil {
                Text(model.discProfiles.chosen(for: format) == nil ? DiscSetupCopy.withoutPack : DiscSetupCopy.otherDisc)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choice(_ title: String, selected: Bool, action: @escaping @MainActor () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { selected }, set: { _ in action() }))
    }
}
