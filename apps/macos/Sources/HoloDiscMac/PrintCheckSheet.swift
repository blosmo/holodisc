import AppKit
import HoloDiscCore
import Observation
import SwiftUI

/// Finds out from a photo why a print came out twisted. Nothing here can burn a disc.
@MainActor
@Observable
final class PrintCheckModel {
    enum Step { case photo, outline, working, unsure, result(PrintCheck.Cause), fixed(name: String) }

    let print: BurnedPrint
    private let studio: StudioModel
    private(set) var step: Step = .photo
    private(set) var photo: DiscPhoto?
    private(set) var note: String?
    private(set) var isAsking = false
    var outline = DiscOutline(x: 0, y: 0, radius: 1)
    private var check: PrintCheck?
    private var job: Task<Void, Never>?

    init(print: BurnedPrint, studio: StudioModel) {
        self.print = print
        self.studio = studio
    }

    /// The agent the person already connected. Antigravity needs 20 to 40 seconds and the others 5, so it comes last.
    var agent: PrintCheckAgent? {
        let connected = studio.subscriptions.connectedProviders
        if let provider = [.claude, .codex, .antigravity].first(where: connected.contains) { return .subscription(provider, studio.subscriptions.manager) }
        return studio.account.connected ? .chatGPT(studio.account.client) : nil
    }

    func choosePhoto() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.image]
        if picker.runModal() == .OK, let url = picker.url { open(url) }
    }

    func open(_ url: URL) {
        start {
            let photo = try await Task.detached(priority: .userInitiated) { try DiscPhoto(url) }.value
            try Task.checkCancellation()
            self.photo = photo
            self.outline = photo.firstOutline
            self.step = .outline
        }
    }

    /// Only the button that names the receiver calls this.
    func askAgent() {
        guard let photo, let agent else { return }
        start {
            self.isAsking = true
            defer { if !Task.isCancelled { self.isAsking = false } }
            let answer = try await agent.ask(about: photo)
            try Task.checkCancellation()
            if let outline = answer.outline { self.outline = outline }
            self.note = answer.advice ?? (answer.outline == nil ? PrintCheckCopy.noEdge : PrintCheckCopy.placed)
        }
    }

    func run() {
        guard let photo, canCheck else { return }
        step = .working
        start {
            do {
                let check = try await PrintCheck.run(photo, outline: self.outline, print: self.print)
                try Task.checkCancellation()
                self.check = check
                self.step = check.cause.map(Step.result) ?? .unsure
            } catch {
                if !Task.isCancelled { self.step = .outline }
                throw error
            }
        }
    }

    var canCheck: Bool { photo != nil && !isAsking && outline.radius >= 200 }

    func fitAgain() {
        stop()
        step = .outline
    }

    func stop() {
        job?.cancel()
        job = nil
        isAsking = false
        note = nil
    }

    /// Read when it is needed: the person can change the pack in another window.
    var fix: (pack: DiscProfile, isNew: Bool)? {
        try? check?.fix(for: print, stored: studio.discProfiles.profiles.first { $0.id == print.pack.id })
    }

    func applyFix() {
        guard let fix else { return }
        do {
            try studio.saveDiscProfile(fix.pack)
            step = .fixed(name: fix.pack.name)
        } catch { note = PrintCheckCopy.notSaved }
    }

    private func start(_ work: @escaping @MainActor () async throws -> Void) {
        stop()
        job = Task { [weak self] in
            do { try await work() } catch { if !Task.isCancelled { self?.note = error.localizedDescription } }
        }
    }
}

struct PrintCheckSheet: View {
    @State private var model: PrintCheckModel
    @Environment(\.dismiss) private var dismiss

    init(print: BurnedPrint, studio: StudioModel) {
        _model = State(initialValue: PrintCheckModel(print: print, studio: studio))
    }

    init(model: PrintCheckModel) { _model = State(initialValue: model) }

    private var size: CGSize {
        switch model.step {
        case .outline: CGSize(width: 760, height: 600)
        case .result: CGSize(width: 760, height: 470)
        default: CGSize(width: 520, height: 400)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch model.step {
                case .photo:
                    centered(PrintCheckCopy.photoTitle, PrintCheckCopy.photo) { symbol("opticaldisc") } detail: { note }
                case .outline: outline
                case .working:
                    centered(PrintCheckCopy.working, PrintCheckCopy.workingText) { ProgressView().controlSize(.large) } detail: { EmptyView() }
                case .unsure:
                    centered(PrintCheckCopy.unsureTitle, PrintCheckCopy.unsure) { symbol("questionmark.circle") } detail: { note }
                case .result(let cause): result(cause)
                case .fixed(let name):
                    centered(PrintCheckCopy.fixed, PrintCheckCopy.fixedText(name)) { symbol("checkmark.circle") } detail: { EmptyView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: size.width, height: size.height)
        .tint(Theme.accent)
        .onDisappear(perform: model.stop)
    }

    // MARK: Fit the circles

    private var outline: some View {
        VStack(spacing: 12) {
            heading(PrintCheckCopy.outlineTitle, PrintCheckCopy.outline)
            if let photo = model.photo { OutlinePicker(photo: photo, outline: $model.outline).disabled(model.isAsking) }
            HStack(spacing: 12) {
                Text(PrintCheckCopy.size)
                if let photo = model.photo {
                    let side = Double(min(photo.width, photo.height))
                    Slider(value: $model.outline.radius, in: side * 0.15...side * 1.2) { Text(PrintCheckCopy.size) }.labelsHidden()
                }
            }
            .frame(width: 320)
            .disabled(model.isAsking)
            if model.isAsking, let agent = model.agent {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(PrintCheckCopy.asking(agent.name)).foregroundStyle(.secondary)
                }
            } else {
                note
                if let agent = model.agent {
                    HStack(spacing: 8) {
                        Button(PrintCheckCopy.ask(agent.name), action: model.askAgent)
                        Text(PrintCheckCopy.askNote(agent.company)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(20)
    }

    // MARK: Result

    private func result(_ cause: PrintCheck.Cause) -> some View {
        let words = PrintCheckCopy.explain(cause.finding, model.print.pack.format)
        return VStack(spacing: 22) {
            heading(words.title, words.text)
            HStack(alignment: .top, spacing: 16) {
                picture(cause.before, PrintCheckCopy.yourPhoto)
                if let after = cause.after { picture(after, PrintCheckCopy.straightened) }
                picture(cause.design, PrintCheckCopy.yourDesign)
            }
            if model.fix?.isNew == true { Text(PrintCheckCopy.changed).foregroundStyle(.secondary) }
            note
        }
        .padding(24)
    }

    private func picture(_ image: CGImage, _ label: String) -> some View {
        VStack(spacing: 8) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .background(Theme.canvas)
                .clipShape(Circle())
                .frame(maxWidth: 260)
            Text(label).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
    }

    // MARK: Buttons

    @ViewBuilder private var footer: some View {
        HStack(spacing: 10) {
            switch model.step {
            case .photo:
                leave(PrintCheckCopy.cancel)
                Spacer()
                primary(PrintCheckCopy.choose, action: model.choosePhoto)
            case .outline:
                leave(PrintCheckCopy.cancel)
                Spacer()
                Button(PrintCheckCopy.other, action: model.choosePhoto)
                primary(PrintCheckCopy.check, action: model.run).disabled(!model.canCheck)
            case .working:
                Button(PrintCheckCopy.stop, action: model.fitAgain).keyboardShortcut(.cancelAction)
                Spacer()
            case .unsure:
                leave(PrintCheckCopy.cancel)
                Spacer()
                Button(PrintCheckCopy.fitAgain, action: model.fitAgain)
                primary(PrintCheckCopy.choose, action: model.choosePhoto)
            case .result:
                if model.fix == nil {
                    Spacer()
                    primary(PrintCheckCopy.done) { dismiss() }
                } else {
                    leave(PrintCheckCopy.notNow)
                    Spacer()
                    // No Return key. A stray key must not change a pack.
                    Button(PrintCheckCopy.fix, action: model.applyFix).buttonStyle(.borderedProminent)
                }
            case .fixed:
                Spacer()
                primary(PrintCheckCopy.done) { dismiss() }
            }
        }
    }

    private func leave(_ title: String) -> some View {
        Button(title) { dismiss() }.keyboardShortcut(.cancelAction)
    }

    private func primary(_ title: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    }

    // MARK: Parts

    @ViewBuilder private var note: some View {
        if let text = model.note {
            Text(text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 480)
        }
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 52, weight: .light))
            .foregroundStyle(Theme.accent)
            .accessibilityHidden(true)
    }

    private func centered<Art: View, Detail: View>(_ title: String, _ text: String, @ViewBuilder art: () -> Art,
                                                   @ViewBuilder detail: () -> Detail) -> some View {
        VStack(spacing: 18) {
            art()
            heading(title, text).frame(maxWidth: 400)
            detail()
        }
        .padding(24)
    }
}

/// The photo with two circles on it: the outer edge and the centre hole.
private struct OutlinePicker: View {
    let photo: DiscPhoto
    @Binding var outline: DiscOutline
    @State private var dragged: DiscOutline?

    var body: some View {
        GeometryReader { space in
            let scale = min(space.size.width / CGFloat(photo.width), space.size.height / CGFloat(photo.height))
            let size = CGSize(width: CGFloat(photo.width) * scale, height: CGFloat(photo.height) * scale)
            ZStack {
                Image(decorative: photo.image, scale: 1).resizable().interpolation(.high)
                Canvas { context, _ in
                    for mm in [60, 7.5] {
                        let r = outline.radius * mm / 60 * scale
                        let circle = Path(ellipseIn: CGRect(x: outline.x * scale - r, y: outline.y * scale - r, width: 2 * r, height: 2 * r))
                        context.stroke(circle, with: .color(.black.opacity(0.67)), lineWidth: 5)
                        context.stroke(circle, with: .color(.white), lineWidth: 2)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let from = dragged ?? outline
                    dragged = from
                    move(from, by: drag.translation.width / scale, drag.translation.height / scale)
                }
                .onEnded { _ in dragged = nil })
            .focusable()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                let far = press.modifiers.contains(.shift) ? 10.0 : 2
                switch press.key {
                case .leftArrow: move(outline, by: -far, 0)
                case .rightArrow: move(outline, by: far, 0)
                case .upArrow: move(outline, by: 0, -far)
                default: move(outline, by: 0, far)
                }
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(PrintCheckCopy.outlineLabel)
            .position(x: space.size.width / 2, y: space.size.height / 2)
        }
    }

    /// The centre stays in the photo, so the circles cannot get lost.
    private func move(_ from: DiscOutline, by x: Double, _ y: Double) {
        outline.x = min(max(from.x + x, 0), Double(photo.width))
        outline.y = min(max(from.y + y, 0), Double(photo.height))
    }
}

/// Shown for a distorted print whose picture was kept.
struct PrintCheckOffer: View {
    let print: BurnedPrint
    let studio: StudioModel
    @State private var isChecking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(PrintCheckCopy.offer).foregroundStyle(.secondary)
            Button(PrintCheckCopy.open) { isChecking = true }.buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $isChecking) { PrintCheckSheet(print: print, studio: studio) }
    }
}
