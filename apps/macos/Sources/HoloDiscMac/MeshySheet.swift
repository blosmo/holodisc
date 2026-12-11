import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

/// Meshy text / image → 3D model generation with live progress, thumbnail preview,
/// one-click add, and access to previously saved 3D assets.
struct MeshySheet: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @State private var imageTargeted = false
    @State private var pickedImagePreview: NSImage?
    @State private var pasteFeedback: String?
    @State private var pasteEventMonitor: Any?
    @FocusState private var promptFocused: Bool

    var body: some View {
        let meshy = model.meshy
        let saved = meshy.mode == .saved
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(saved ? "Saved 3D Assets" : "3D Model")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Picker("Mode", selection: Bindable(meshy).mode) {
                    ForEach(MeshyStudio.Mode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                .disabled(meshy.isWorking)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Group {
                if saved {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 16) {
                            SavedAssetsList(model: model)
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if meshy.mode == .image {
                    VStack(alignment: .leading, spacing: 14) {
                        imageDrop
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        topologyControl

                        result
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onDrop(of: [.fileURL, .png, .jpeg, .tiff, .image], isTargeted: $imageTargeted) { providers in
                        handleImageDrop(providers)
                    }
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 16) {
                            generator
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            footerBar
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 560, height: 540)
        .onAppear {
            if model.meshy.mode == .text { promptFocused = true }
            installPasteMonitor()
        }
        .onDisappear {
            removePasteMonitor()
        }
    }

    private var topologyControl: some View {
        FieldGroup(
            "Mesh Topology",
            help: MeshyModelType.allCases
                .map { "\($0.label): \($0.tooltip)." }
                .joined(separator: "\n\n")
        ) {
            SegmentedRow(
                title: "Topology",
                selection: Bindable(model.meshy).modelType,
                options: MeshyModelType.allCases.map { ($0, $0.label) }
            )
        }
    }

    @ViewBuilder private var generator: some View {
        let meshy = model.meshy
        TextField(
            "Describe one sculptural object — e.g. chrome koi fish, coiled",
            text: Bindable(meshy).prompt,
            axis: .vertical
        )
        .font(.system(size: 13))
        .lineLimit(2...8)
        .textFieldStyle(.plain)
        .padding(12)
        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(promptFocused ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: 1)
        )
        .focused($promptFocused)
        .disabled(meshy.isWorking)
        .accessibilityLabel("3D model prompt")

        Toggle("Refine with PBR textures (slower)", isOn: Bindable(meshy).refineWithPBR)
            .font(Theme.label)

        topologyControl

        result
    }

    private var footerBar: some View {
        let meshy = model.meshy
        return HStack(spacing: 10) {
            if meshy.isWorking {
                Button("Cancel Generation") { meshy.cancel() }
            }
            Spacer()
            Button(meshy.mode == .saved ? "Done" : "Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)

            if meshy.mode != .saved {
                if let file = meshy.modelFile, !meshy.isWorking {
                    Button {
                        meshy.generate { _ in }
                    } label: {
                        Label("Regenerate", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canGenerate)

                    Button {
                        model.importModel(file)
                        dismiss()
                    } label: {
                        Label("Add to Disc", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button {
                        meshy.generate { _ in }
                    } label: {
                        Label("Generate", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(meshy.isWorking || !canGenerate)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var canGenerate: Bool {
        switch model.meshy.mode {
        case .text: !model.meshy.prompt.trimmingCharacters(in: .whitespaces).isEmpty
        case .image: model.meshy.imageURL != nil
        case .saved: false
        }
    }

    private var imageDrop: some View {
        let meshy = model.meshy
        let hasImage = meshy.imageURL != nil
        return ZStack(alignment: .topTrailing) {
            Button {
                chooseImageFile()
            } label: {
                VStack(spacing: 10) {
                    if let url = meshy.imageURL, let image = pickedImagePreview {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 8) {
                            Text(url.lastPathComponent)
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("· Click, drop, or ⌘V to replace")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.textFaint)
                                .lineLimit(1)
                        }
                        if let pasteFeedback {
                            Text(pasteFeedback)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.warn)
                        }
                    } else {
                        Spacer(minLength: 0)
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(imageTargeted ? Theme.accent : .secondary)

                        VStack(spacing: 4) {
                            Text("Drop an image, paste (⌘V), or click to upload")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text("Single subject on a clean background produces the cleanest mesh")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let pasteFeedback {
                            Text(pasteFeedback)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.warn)
                                .padding(.top, 2)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(meshy.isWorking)

            HStack(spacing: 6) {
                if !hasImage {
                    Button {
                        pasteImageFromClipboard()
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(meshy.isWorking)
                } else {
                    Button {
                        pasteImageFromClipboard()
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(meshy.isWorking)

                    Button {
                        meshy.imageURL = nil
                        pasteFeedback = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(meshy.isWorking)
                    .accessibilityLabel("Remove image")
                }
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            imageTargeted ? Theme.accent.opacity(0.14) : Theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    imageTargeted ? Theme.accent : Theme.hairline,
                    style: StrokeStyle(lineWidth: imageTargeted ? 1.5 : 1, dash: [6, 4])
                )
        )
        .task(id: meshy.imageURL) {
            guard let url = meshy.imageURL else {
                pickedImagePreview = nil
                return
            }
            let decoded: NSImage? = await Task.detached(priority: .userInitiated) {
                guard let cg = DepthImageIO.cgImage(contentsOf: url, maxDimension: 1024) else {
                    return NSImage(contentsOf: url)
                }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            guard !Task.isCancelled else { return }
            pickedImagePreview = decoded
        }
    }

    private func chooseImageFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        if panel.runModal() == .OK, let url = panel.url {
            acceptImageURL(url)
        }
    }

    private func installPasteMonitor() {
        guard pasteEventMonitor == nil else { return }
        pasteEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  NSApp.keyWindow?.isSheet == true,
                  model.meshy.mode == .image,
                  !model.meshy.isWorking else {
                return event
            }
            if pasteImageFromClipboard() {
                return nil
            }
            return event
        }
    }

    private func removePasteMonitor() {
        if let monitor = pasteEventMonitor {
            NSEvent.removeMonitor(monitor)
            pasteEventMonitor = nil
        }
    }

    @discardableResult
    private func pasteImageFromClipboard() -> Bool {
        let pb = NSPasteboard.general
        // 1. Copied image file URL from Finder
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first(where: { ["png", "jpg", "jpeg", "heic", "webp", "tif", "tiff"].contains($0.pathExtension.lowercased()) }) {
            acceptImageURL(url)
            return true
        }
        // 2. Copied image bitmap (CleanShot, Screenshot, Safari Copy Image, Preview, ChatGPT)
        if let image = NSImage(pasteboard: pb), let saved = writeTemporaryPNG(from: image) {
            model.meshy.imageURL = saved
            pasteFeedback = nil
            HapticManager.shared.detent()
            return true
        }
        pasteFeedback = "No image found on clipboard"
        return false
    }

    private func acceptImageURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg"].contains(ext) {
            model.meshy.imageURL = url
            pasteFeedback = nil
            HapticManager.shared.detent()
            return
        }
        if let image = NSImage(contentsOf: url), let pngURL = writeTemporaryPNG(from: image, stem: url.deletingPathExtension().lastPathComponent) {
            model.meshy.imageURL = pngURL
            pasteFeedback = nil
            HapticManager.shared.detent()
        }
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !model.meshy.isWorking else { return false }
        Task { @MainActor in
            let urls = await StudioModel.urls(from: providers)
            if let url = urls.first(where: {
                ["png", "jpg", "jpeg", "heic", "webp", "tif", "tiff"].contains($0.pathExtension.lowercased())
            }) {
                acceptImageURL(url)
                return
            }
            // Fallback: dragged image bytes (e.g. dragged directly from Safari or Preview)
            for provider in providers {
                for typeID in [UTType.png.identifier, UTType.jpeg.identifier, UTType.tiff.identifier, UTType.image.identifier] {
                    if provider.hasItemConformingToTypeIdentifier(typeID) {
                        let data: Data? = await withCheckedContinuation { cont in
                            provider.loadDataRepresentation(forTypeIdentifier: typeID) { d, _ in cont.resume(returning: d) }
                        }
                        if let data, let image = NSImage(data: data), let saved = writeTemporaryPNG(from: image) {
                            model.meshy.imageURL = saved
                            pasteFeedback = nil
                            HapticManager.shared.detent()
                            return
                        }
                    }
                }
            }
        }
        return true
    }

    private func writeTemporaryPNG(from image: NSImage, stem: String = "Clipboard Image") -> URL? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holodisc-meshy-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeStem = stem.replacingOccurrences(of: "/", with: "-")
        let outURL = dir.appendingPathComponent("\(safeStem)-\(UUID().uuidString).png")
        do {
            try pngData.write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    @ViewBuilder private var result: some View {
        let meshy = model.meshy
        if meshy.phase != .idle || meshy.thumbnail != nil {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceSubtle)
                    if let thumb = meshy.thumbnail {
                        AsyncImage(url: thumb) { image in image.resizable().scaledToFit() } placeholder: { ProgressView() }
                    } else {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 26))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    if case .failed(let message) = meshy.phase {
                        Text(message)
                            .font(Theme.label)
                            .foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                        if meshy.credentialSource == .missing
                            || message.localizedCaseInsensitiveContains("API key")
                            || message.localizedCaseInsensitiveContains("Settings") {
                            Button {
                                model.settingsCategory = .aiServices
                                openSettings()
                            } label: {
                                Label("Open AI & APIs Settings", systemImage: "key")
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    } else {
                        Text(meshy.stage)
                            .font(Theme.labelMedium)
                            .foregroundStyle(.secondary)
                    }
                    if let p = meshy.progress {
                        ProgressView(value: p).tint(Theme.accent)
                        Text("\(Int(p * 100))%")
                            .font(Theme.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .studioGroupSurface(cornerRadius: 12)
        }
    }
}
