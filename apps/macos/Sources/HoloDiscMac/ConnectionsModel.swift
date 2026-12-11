import AppKit
import HoloDiscCore
import Observation
import SwiftUI

// MARK: - ChatGPT account

@MainActor
@Observable
final class ChatGPTAccount {
    let session = ChatGPTPlanSession()
    private(set) var connected = false
    private(set) var busy = false
    var error: String?
    private var signInTask: Task<Void, Never>?

    var client: ChatGPTPlanClient { ChatGPTPlanClient(connection: session) }

    init() {
        Task { await refresh() }
    }

    func refresh() async {
        connected = await session.connected
    }

    func signIn() {
        guard !busy else { return }
        guard let flow = ChatGPTSignIn(window: NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible)) else {
            error = ChatGPTPlanError.signIn.errorDescription
            return
        }
        busy = true
        error = nil
        signInTask = Task {
            defer { busy = false }
            do {
                try await flow.run(session: session)
                await refresh()
            } catch is CancellationError {
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    func cancelSignIn() { signInTask?.cancel() }

    func signOut() {
        Task {
            _ = try? await session.disconnect()
            await refresh()
        }
    }

    func noteFailure(_ failure: Error) {
        if (failure as? ChatGPTPlanError) == .sessionEnded { connected = false }
        error = (failure as? LocalizedError)?.errorDescription ?? failure.localizedDescription
    }
}

// MARK: - Meshy

@MainActor
@Observable
final class MeshyStudio {
    enum Mode: String, CaseIterable, Identifiable {
        case text = "Text → 3D", image = "Image → 3D", saved = "Saved"
        var id: String { rawValue }
    }

    enum Phase: Equatable {
        case idle, creating, running(Int), downloading, done, failed(String)
    }

    var mode: Mode = .text
    var prompt = ""
    var modelType: MeshyModelType = .standard
    var refineWithPBR = false
    var imageURL: URL?
    var includeOnDisc = false
    private(set) var phase: Phase = .idle
    private(set) var stage = ""
    private(set) var thumbnail: URL?
    private(set) var modelFile: URL?
    private(set) var credentialSource: MeshyCredentialSource = MeshyCredentialStore.shared.cachedSource
    private var task: Task<Void, Never>?

    var isWorking: Bool {
        switch phase {
        case .creating, .running, .downloading: true
        default: false
        }
    }

    var progress: Double? {
        switch phase {
        case .creating: 0.02
        case .running(let p): Double(p) / 100
        case .downloading: 0.99
        case .done: 1
        default: nil
        }
    }

    /// Resolve the key off the main thread — never displays it.
    func checkCredential() {
        Task {
            let source = await Task.detached { (try? MeshyCredentialStore.shared.resolve())?.source ?? .missing }.value
            credentialSource = source
        }
    }

    func saveKey(_ key: String) {
        do {
            try MeshyCredentialStore.shared.save(key)
            credentialSource = .saved
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn’t save the key.")
        }
    }

    func forgetKey() {
        MeshyCredentialStore.shared.forget()
        credentialSource = .missing
    }

    func generate(onModel: @escaping @MainActor (URL) -> Void) {
        cancel()
        let mode = mode, prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines), modelType = modelType
        let refine = refineWithPBR, image = imageURL
        thumbnail = nil
        modelFile = nil
        phase = .creating
        stage = "Starting Meshy task…"
        task = Task {
            let client = MeshyClient(apiKey: {
                try await Task.detached { try MeshyCredentialStore.shared.key() }.value
            })
            do {
                let kind: MeshyTaskKind
                var id: String
                switch mode {
                case .text:
                    guard !prompt.isEmpty else { throw MeshyError.failed("enter a prompt") }
                    kind = .textTo3D
                    id = try await client.createTextTo3D(.preview(prompt: prompt, modelType: modelType))
                case .image:
                    guard let image else { throw MeshyError.failed("drop a PNG or JPEG first") }
                    let data = try await Task.detached { try Data(contentsOf: image) }.value
                    kind = .imageTo3D
                    id = try await client.createImageTo3D(MeshyImageTo3DRequest(
                        imageURL: MeshyImageTo3DRequest.dataURI(data, pathExtension: image.pathExtension),
                        targetFormats: MeshyClient.targetFormats, modelType: modelType.rawValue))
                case .saved:
                    throw MeshyError.failed("choose Text → 3D or Image → 3D to generate")
                }
                credentialSource = MeshyCredentialStore.shared.cachedSource
                stage = "Sculpting preview…"
                var result = try await client.waitForTask(kind, id: id) { update in
                    await MainActor.run {
                        self.phase = .running(update.progress)
                        if let thumb = update.thumbnailURL { self.thumbnail = thumb }
                    }
                }
                if kind == .textTo3D && refine {
                    stage = "Refining PBR textures…"
                    id = try await client.createTextTo3D(.refine(previewTaskID: id))
                    result = try await client.waitForTask(kind, id: id) { update in
                        await MainActor.run {
                            self.phase = .running(update.progress)
                            if let thumb = update.thumbnailURL { self.thumbnail = thumb }
                        }
                    }
                }
                phase = .downloading
                stage = "Downloading model…"
                let file = try await client.downloadModel(result)
                modelFile = file
                thumbnail = result.thumbnailURL ?? thumbnail
                phase = .done
                stage = "Ready · \(file.lastPathComponent)"
                onModel(file)
            } catch is CancellationError {
                phase = .idle
                stage = "Canceled"
            } catch {
                credentialSource = MeshyCredentialStore.shared.cachedSource
                phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isWorking { phase = .idle }
    }
}

// MARK: - Depth Pro 2 hologram

/// Prompt or photo → image → Apple Depth Pro 2 (on-device Core ML) → a
/// tunable hologram relief. Network, model and mesh work run off the main
/// actor; this object only holds what the sheet shows.
@MainActor
@Observable
final class DepthStudio {
    enum Source: String, CaseIterable, Identifiable {
        case prompt = "Prompt → 3D", photo = "Photo → 3D", saved = "Saved"
        var id: String { rawValue }
    }

    enum Phase: Equatable {
        case idle
        case generatingImage
        /// Reading a file, or download / compile / load of the Core ML model:
        /// fraction (nil = unknown) + status line.
        case preparing(Double?, String)
        case estimatingDepth
        case ready
        case failed(String)
    }

    var source: Source = .prompt
    var prompt = ""
    var imageModel: ImageGenModel = .default
    var framing: ImageFramingMode = .subject {
        didSet {
            guard framing != oldValue else { return }
            let wantAnnular = framing == .discMandala
            if settings.annularMask != wantAnnular {
                settings.annularMask = wantAnnular
            }
        }
    }
    var hologramFraming = true
    var depthBackend: DepthEstimationBackend = .depthPro2
    var variant: DepthPro2Variant = .small
    /// Relief tuning; every change re-renders the depth preview and the mesh.
    var settings = DepthReliefSettings() {
        didSet { if settings != oldValue { schedulePreview() } }
    }

    private(set) var phase: Phase = .idle
    private(set) var sourceImage: NSImage?
    private(set) var depthMap: DepthMap?
    private(set) var normalMap: NormalMap?
    private(set) var depthPreview: NSImage?
    private(set) var normalPreview: NSImage?
    /// Triangles of the relief at the current settings (nil while it rebuilds).
    private(set) var triangleCount: Int?
    /// Why the current settings give no relief (e.g. everything cut away).
    private(set) var reliefProblem: String?
    /// The cache entry of what is on screen (source image + depth map on disk).
    private(set) var savedAsset: SavedDepthAsset?
    /// Variant the depth map on screen was estimated with (nil for Nano Banana 3).
    private(set) var depthVariant: DepthPro2Variant?
    /// Which backend produced the depth map currently on screen.
    private(set) var estimatedBackend: DepthEstimationBackend?
    /// `Depth Pro 2 S · 112 ms · 512 × 512` after an inference.
    private(set) var inferenceNote: String?
    /// Why the hologram on screen is not in Saved 3D Assets (the cache could not be written).
    private(set) var cacheProblem: String?
    private(set) var readyVariants: Set<DepthPro2Variant> = []
    /// Download progress of a model fetched from the Lab popover.
    private(set) var modelDownloads: [DepthPro2Variant: Double] = [:]
    /// Last model download / removal problem (Lab popover).
    private(set) var labError: String?
    /// Why the Gemini key could not be saved (Lab popover).
    private(set) var keyError: String?
    private(set) var credentialSource: ImageGenCredentialSource = ImageGenCredentialStore.shared.cachedSource
    /// Why the Vercel AI Gateway key could not be saved (Lab popover).
    private(set) var gatewayKeyError: String?
    private(set) var gatewayCredentialSource: AIGatewayCredentialSource = AIGatewayCredentialStore.shared.cachedSource
    /// Prefer Vercel AI Gateway over direct Gemini when a Gateway key is available.
    var preferGateway: Bool = ImageGenPreferenceStore.preferGateway() {
        didSet {
            guard preferGateway != oldValue else { return }
            ImageGenPreferenceStore.setPreferGateway(preferGateway)
        }
    }

    @ObservationIgnored private var sourceCG: CGImage?
    @ObservationIgnored private var sourcePNG: Data?
    @ObservationIgnored private var sourceName: String?
    @ObservationIgnored private var sourcePrompt = ""
    @ObservationIgnored private var sourceImageModel: ImageGenModel?
    @ObservationIgnored private var builtMesh: (settings: DepthReliefSettings, mesh: TriangleMesh)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var modelTasks: [DepthPro2Variant: Task<Void, Never>] = [:]
    /// Bumped per run, so whatever a replaced run still delivers is ignored.
    @ObservationIgnored private var runID = 0

    init() {
        refreshModels()
    }

    var isWorking: Bool {
        switch phase {
        case .generatingImage, .preparing, .estimatingDepth: true
        default: false
        }
    }

    var hasDepth: Bool { depthMap != nil }

    var canGenerate: Bool {
        !isWorking && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the currently picked depth backend is available on this Mac.
    var isSelectedDepthBackendSupported: Bool {
        depthBackend == .nanoBanana3 || DepthPro2Engine.isSupported
    }

    /// The depth map on screen was made with another backend or Depth Pro 2 variant than picked.
    var canReestimate: Bool {
        guard !isWorking, sourceCG != nil, depthMap != nil else { return false }
        if let estimatedBackend, estimatedBackend != depthBackend { return true }
        return depthBackend == .depthPro2 && depthVariant != nil && depthVariant != variant
    }

    /// The image on screen has no depth map: its run failed or was cancelled after the image arrived.
    var canRetryDepth: Bool {
        !isWorking && sourceCG != nil && depthMap == nil
    }

    /// The prompt in the field is not the one that made the hologram on screen.
    var promptEdited: Bool {
        hasDepth && prompt.trimmingCharacters(in: .whitespacesAndNewlines) != sourcePrompt
    }

    /// Layer name for the disc: the prompt or the photo's name, kept short.
    var layerName: String {
        Self.layerName(sourcePrompt.isEmpty ? sourceName.map { ($0 as NSString).deletingPathExtension } ?? "" : sourcePrompt)
    }

    static func layerName(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(5).joined(separator: " ")
        guard !words.isEmpty else { return "Depth Hologram" }
        return words.count > 36 ? String(words.prefix(35)) + "…" : words
    }

    static func layerName(for asset: SavedDepthAsset) -> String {
        layerName(asset.prompt.isEmpty ? asset.sourceName.map { ($0 as NSString).deletingPathExtension } ?? "" : asset.prompt)
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// A dropped or chosen file that is not a picture ImageIO can decode.
    private struct UnreadablePhoto: LocalizedError {
        let name: String
        var errorDescription: String? {
            "“\(name)” is not a picture HoloDisc can read. Use a PNG, JPEG, HEIC, WebP or TIFF."
        }
    }

    private static func nsImage(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    // MARK: Generate

    var hasAnyImageCredential: Bool {
        gatewayCredentialSource != .missing || credentialSource != .missing
    }

    var activeImageProviderPillText: String {
        if preferGateway, gatewayCredentialSource != .missing {
            return "AI Gateway · \(gatewayCredentialSource.label)"
        }
        if credentialSource != .missing {
            return "Gemini · \(credentialSource.label)"
        }
        if gatewayCredentialSource != .missing {
            return "AI Gateway · \(gatewayCredentialSource.label)"
        }
        return "API key in Settings"
    }

    /// Prompt → Vercel AI Gateway / Gemini image → depth map.
    func generateFromPrompt() {
        guard !isWorking else { return }
        let raw = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            phase = .failed("Describe what to turn into a hologram first.")
            return
        }
        let model = imageModel, studioFraming = hologramFraming, framingMode = framing, variant = variant
        let preferGW = preferGateway
        if framingMode == .discMandala && !settings.annularMask {
            settings.annularMask = true
        }
        start(.generatingImage) { [self] in
            let client = ImageGenClient(
                apiKey: {
                    try await Task.detached { try ImageGenCredentialStore.shared.key() }.value
                },
                gatewayAPIKey: {
                    await Task.detached { AIGatewayCredentialStore.shared.optionalKey() }.value
                },
                preferGateway: preferGW
            )
            let builtPrompt = ImageGenClient.buildPrompt(raw, studioHologramFraming: studioFraming,
                                                         framing: framingMode)
            let generated = try await client.generate(prompt: builtPrompt, model: model, framing: framingMode)
            let decoded = try await Task.detached(priority: .userInitiated) { () throws -> (CGImage, Data) in
                guard let image = DepthImageIO.cgImage(from: generated.data),
                      let png = DepthImageIO.pngData(image) else { throw ImageGenError.undecodableImage }
                return (image, png)
            }.value
            try Task.checkCancellation()
            credentialSource = ImageGenCredentialStore.shared.cachedSource
            gatewayCredentialSource = AIGatewayCredentialStore.shared.cachedSource
            setSource(decoded.0, png: decoded.1, prompt: raw, imageModel: model, name: nil)
            try await estimate(variant: variant)
        }
    }

    /// A dropped or chosen photo → depth map.
    func usePhoto(_ url: URL) {
        let variant = variant
        start(.preparing(nil, "Reading \(url.lastPathComponent)…")) { [self] in
            let decoded = try await Task.detached(priority: .userInitiated) { () throws -> (CGImage, Data) in
                guard let image = DepthImageIO.cgImage(contentsOf: url),
                      let png = DepthImageIO.pngData(image) else { throw UnreadablePhoto(name: url.lastPathComponent) }
                return (image, png)
            }.value
            try Task.checkCancellation()
            setSource(decoded.0, png: decoded.1, prompt: "", imageModel: nil, name: url.lastPathComponent)
            try await estimate(variant: variant)
        }
    }

    /// Run the picked variant on the image already on screen. A depth map that is on screen
    /// stays until the new one is ready.
    func reestimate() {
        guard sourceCG != nil, !isWorking else { return }
        let variant = variant
        start(.estimatingDepth) { [self] in try await estimate(variant: variant) }
    }

    /// Re-open a saved generation for tuning: no image call, no inference.
    func load(_ asset: SavedDepthAsset) {
        source = asset.prompt.isEmpty ? .photo : .prompt
        start(.preparing(nil, "Opening \(asset.displayName)…")) { [self] in
            let loaded = try await Task.detached(priority: .userInitiated) { () throws -> (CGImage, Data, DepthMap, NormalMap?) in
                let cache = DepthCacheStore()
                let depth = try cache.loadDepth(asset)
                let normals = cache.loadNormalMap(asset)
                let png = try Data(contentsOf: asset.sourceImageURL)
                guard let image = DepthImageIO.cgImage(from: png) else { throw DepthPro2Error.badImage }
                return (image, png, depth, normals)
            }.value
            try Task.checkCancellation()
            let model = asset.imageModel.flatMap(ImageGenModel.init(rawValue:))
            setSource(loaded.0, png: loaded.1, prompt: asset.prompt, imageModel: model, name: asset.sourceName)
            if !asset.prompt.isEmpty { prompt = asset.prompt }
            if let model { imageModel = model }
            let isNB3 = asset.depthModel == DepthEstimationBackend.nanoBanana3DepthModelID
            let estimatedWith = asset.depthModel.flatMap(DepthPro2Variant.resolve)
            if isNB3 {
                depthBackend = .nanoBanana3
            } else if let estimatedWith {
                depthBackend = .depthPro2
                variant = estimatedWith
            }
            settings = asset.settings.clamped
            framing = settings.annularMask ? .discMandala : .subject
            showDepth(loaded.2, normalMap: loaded.3, normalPreviewData: nil,
                      backend: isNB3 ? .nanoBanana3 : .depthPro2, variant: estimatedWith, asset: asset, note: nil)
            phase = .ready
        }
    }

    /// Stop the run in progress. What was on screen before it stays.
    func cancel() {
        task?.cancel()
        task = nil
        if isWorking { phase = restingPhase }
    }

    /// The sheet closed: stop the run and forget a failure message nobody will read.
    func sheetClosed() {
        cancel()
        if case .failed = phase { phase = restingPhase }
    }

    private var restingPhase: Phase { hasDepth ? .ready : .idle }

    /// Start a run: stop the previous one, then do `work`. What is on screen stays until the run
    /// has its own picture (`setSource`), so a run that fails early — no key, a quota error, a
    /// file that is not a picture — leaves the last hologram and its tuning usable.
    private func start(_ first: Phase, _ work: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        runID &+= 1
        let run = runID
        phase = first
        task = Task {
            do {
                try await work()
            } catch {
                // A replaced run must not touch the phase of its successor.
                guard run == runID else { return }
                if error is CancellationError {
                    if isWorking { phase = restingPhase }
                } else {
                    credentialSource = ImageGenCredentialStore.shared.cachedSource
                    gatewayCredentialSource = AIGatewayCredentialStore.shared.cachedSource
                    phase = .failed(Self.describe(error))
                }
            }
        }
    }

    /// Clear the current photo and its estimated depth/relief state so the user can drop a fresh image.
    func clearPhoto() {
        task?.cancel()
        runID &+= 1
        showDepth(nil, normalMap: nil, normalPreviewData: nil, backend: nil, variant: nil, asset: nil, note: nil)
        sourceCG = nil
        sourcePNG = nil
        sourcePrompt = ""
        sourceImageModel = nil
        sourceName = nil
        sourceImage = nil
        phase = .idle
    }

    /// The run has its picture: it replaces whatever was on screen.
    private func setSource(_ image: CGImage, png: Data, prompt: String, imageModel: ImageGenModel?, name: String?) {
        showDepth(nil, normalMap: nil, normalPreviewData: nil, backend: nil, variant: nil, asset: nil, note: nil)
        sourceCG = image
        sourcePNG = png
        sourcePrompt = prompt
        sourceImageModel = imageModel
        sourceName = name
        sourceImage = Self.nsImage(image)
    }

    /// Put a depth map (and optional camera-space normal map) on screen and rebuild the preview and relief.
    private func showDepth(_ depth: DepthMap?, normalMap normals: NormalMap? = nil,
                           normalPreviewData: Data? = nil,
                           backend: DepthEstimationBackend? = nil,
                           variant: DepthPro2Variant?, asset: SavedDepthAsset?, note: String?) {
        previewTask?.cancel()
        depthMap = depth
        normalMap = normals
        estimatedBackend = backend
        depthVariant = variant
        savedAsset = asset
        inferenceNote = note
        cacheProblem = nil
        builtMesh = nil
        triangleCount = nil
        reliefProblem = nil
        if let normalPreviewData, let cg = DepthImageIO.cgImage(from: normalPreviewData, maxDimension: 512) {
            normalPreview = Self.nsImage(cg)
        } else {
            normalPreview = nil
        }
        if depth == nil { depthPreview = nil } else { schedulePreview(immediate: true) }
    }

    /// Make the model ready and estimate depth (via Nano Banana 3 cloud depth + normals or local Depth Pro 2).
    private func estimate(variant: DepthPro2Variant) async throws {
        guard let image = sourceCG, let png = sourcePNG else { throw DepthPro2Error.badImage }
        let backend = depthBackend
        if backend == .nanoBanana3 {
            phase = .estimatingDepth
            let preferGW = preferGateway
            let framingMode = framing
            let client = ImageGenClient(
                apiKey: {
                    try await Task.detached { try ImageGenCredentialStore.shared.key() }.value
                },
                gatewayAPIKey: {
                    await Task.detached { AIGatewayCredentialStore.shared.optionalKey() }.value
                },
                preferGateway: preferGW
            )
            let perception = NanoBananaPerceptionClient(imageClient: client)
            let result = try await perception.estimateDepthAndNormals(of: png, mimeType: "image/png", framing: framingMode)
            try Task.checkCancellation()
            credentialSource = ImageGenCredentialStore.shared.cachedSource
            gatewayCredentialSource = AIGatewayCredentialStore.shared.cachedSource
            let prompt = sourcePrompt, model = sourceImageModel?.rawValue, name = sourceName, tuned = settings.clamped
            let saved = await Task.detached(priority: .utility) {
                Result {
                    try DepthCacheStore().save(
                        sourcePNG: png, depth: result.depth, normalMap: result.normalMap,
                        prompt: prompt, settings: tuned, imageModel: model,
                        depthModel: DepthEstimationBackend.nanoBanana3DepthModelID, sourceName: name
                    )
                }
            }.value
            try Task.checkCancellation()
            let secText = String(format: "%.1f s", result.elapsedSeconds)
            showDepth(result.depth, normalMap: result.normalMap, normalPreviewData: result.normalImageData,
                      backend: .nanoBanana3, variant: nil, asset: try? saved.get(),
                      note: "Nano Banana 3 · Depth + Normals · \(secText) · \(result.depth.width) × \(result.depth.height)")
            if case .failure(let error) = saved {
                cacheProblem = "Not kept in Saved 3D Assets: \(Self.describe(error))"
            }
            phase = .ready
            return
        }

        let engine = DepthPro2Engine.shared, run = runID
        phase = .preparing(engine.isReady(variant) ? nil : 0, engine.isReady(variant)
            ? "Loading Depth Anything V2 \(variant.shortLabel)…" : "Downloading Depth Anything V2 \(variant.shortLabel)…")
        try await engine.prepare(variant) { [weak self] fraction, status in
            Task { @MainActor in
                guard let self, self.runID == run, case .preparing(let shown, _) = self.phase else { return }
                self.phase = .preparing(max(shown ?? 0, fraction), status)
            }
        }
        try Task.checkCancellation()
        readyVariants.insert(variant)
        phase = .estimatingDepth
        let depth = try await engine.estimateDepth(of: image, variant: variant)
        let report = await engine.lastInference
        try Task.checkCancellation()
        let prompt = sourcePrompt, model = sourceImageModel?.rawValue, name = sourceName, tuned = settings.clamped
        // Kept on disk so the hologram can be re-added or re-tuned later.
        let saved = await Task.detached(priority: .utility) {
            Result {
                try DepthCacheStore().save(sourcePNG: png, depth: depth, prompt: prompt, settings: tuned,
                                           imageModel: model, depthModel: variant.rawValue, sourceName: name)
            }
        }.value
        try Task.checkCancellation()
        showDepth(depth, normalMap: nil, normalPreviewData: nil, backend: .depthPro2, variant: variant,
                  asset: try? saved.get(), note: report.map {
            "Depth Anything V2 \(variant.shortLabel) · \(Int(($0.inferenceSeconds * 1000).rounded())) ms · "
                + "\($0.outputWidth) × \($0.outputHeight)"
        })
        if case .failure(let error) = saved {
            cacheProblem = "Not kept in Saved 3D Assets: \(Self.describe(error))"
        }
        phase = .ready
    }

    /// Decomposes the current source image into 3 complementary-color prism relief layers using Nano Banana 3.
    func decomposeIntoPrismLayers() async throws -> [DiscLayer] {
        guard let png = sourcePNG else { throw DepthPro2Error.badImage }
        let preferGW = preferGateway
        let framingMode = framing
        let tuned = settings.clamped
        let client = ImageGenClient(
            apiKey: { try await Task.detached { try ImageGenCredentialStore.shared.key() }.value },
            gatewayAPIKey: { await Task.detached { AIGatewayCredentialStore.shared.optionalKey() }.value },
            preferGateway: preferGW
        )
        let perception = NanoBananaPerceptionClient(imageClient: client)
        let layers = try await perception.decomposeToPrismLayers(
            from: png, mimeType: "image/png", framing: framingMode, reliefSettings: tuned
        )
        let fill: LayerFillMode = (framingMode == .discMandala || tuned.annularMask) ? .cover : .ring
        return layers.map { $0.discLayer(fillMode: fill) }
    }

    // MARK: Relief

    /// Depth preview first (fast), then the mesh for the triangle count.
    private func schedulePreview(immediate: Bool = false) {
        previewTask?.cancel()
        guard let depth = depthMap else { return }
        let tuned = settings.clamped
        triangleCount = nil
        previewTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(40)) }
            guard !Task.isCancelled else { return }
            let image = await Task.detached(priority: .userInitiated) {
                DepthReliefBuilder.renderPreviewCGImage(depth, settings: tuned)
            }.value
            guard !Task.isCancelled else { return }
            depthPreview = image.map(Self.nsImage)
            if !immediate { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            let normals = normalMap
            let built = await Self.build(depth, normals, tuned)
            guard !Task.isCancelled else { return }
            apply(built, settings: tuned)
        }
    }

    private static func build(_ depth: DepthMap, _ normals: NormalMap?,
                              _ settings: DepthReliefSettings) async -> Result<TriangleMesh, Error> {
        await Task.detached(priority: .userInitiated) {
            Result { try DepthReliefBuilder.buildMesh(depth, normalMap: normals, settings: settings) }
        }.value
    }

    private func apply(_ built: Result<TriangleMesh, Error>, settings tuned: DepthReliefSettings) {
        switch built {
        case .success(let mesh):
            builtMesh = (tuned, mesh)
            triangleCount = mesh.triangleCount
            reliefProblem = nil
        case .failure(let error):
            builtMesh = nil
            triangleCount = nil
            reliefProblem = Self.describe(error)
        }
    }

    /// The relief at the current settings, built now unless it is on hand.
    func currentMesh() async throws -> TriangleMesh {
        guard let depth = depthMap else { throw DepthReliefError.emptyDepthMap }
        let tuned = settings.clamped
        if let builtMesh, builtMesh.settings == tuned { return builtMesh.mesh }
        let built = await Self.build(depth, normalMap, tuned)
        if depth == depthMap, tuned == settings.clamped { apply(built, settings: tuned) }
        return try built.get()
    }

    /// Keep the tuning with the cached generation, so Saved rebuilds it as added.
    func rememberSettings() {
        guard let asset = savedAsset else { return }
        let tuned = settings.clamped
        Task {
            let updated = await Task.detached(priority: .utility) {
                try? DepthCacheStore().updateSettings(tuned, for: asset)
            }.value
            if let updated, savedAsset?.id == updated.id { savedAsset = updated }
        }
    }

    // MARK: Models and key

    func refreshModels() {
        let engine = DepthPro2Engine.shared
        readyVariants = Set(DepthPro2Variant.allCases.filter { engine.isReady($0) })
    }

    func isDownloading(_ variant: DepthPro2Variant) -> Bool { modelTasks[variant] != nil }

    /// Fetch and compile a model ahead of time (Lab popover).
    func downloadModel(_ variant: DepthPro2Variant) {
        guard modelTasks[variant] == nil else { return }
        labError = nil
        modelDownloads[variant] = 0
        modelTasks[variant] = Task {
            defer {
                modelTasks[variant] = nil
                modelDownloads[variant] = nil
                refreshModels()
            }
            do {
                try await DepthPro2Engine.shared.prepare(variant) { fraction, _ in
                    Task { @MainActor in
                        // Nothing to update once the download has ended.
                        guard let shown = self.modelDownloads[variant] else { return }
                        self.modelDownloads[variant] = max(shown, fraction)
                    }
                }
            } catch is CancellationError {
            } catch {
                labError = Self.describe(error)
            }
        }
    }

    func cancelDownload(_ variant: DepthPro2Variant) { modelTasks[variant]?.cancel() }

    func removeModel(_ variant: DepthPro2Variant) {
        labError = nil
        Task {
            do {
                try await DepthPro2Engine.shared.remove(variant)
            } catch {
                labError = Self.describe(error)
            }
            refreshModels()
        }
    }

    /// Resolve both Gemini and Vercel AI Gateway keys off the main thread — never displays them.
    func checkCredential() {
        Task {
            let (gemini, gateway) = await Task.detached {
                let g = (try? ImageGenCredentialStore.shared.resolve())?.source ?? .missing
                let gw = (try? AIGatewayCredentialStore.shared.resolve())?.source ?? .missing
                return (g, gw)
            }.value
            credentialSource = gemini
            gatewayCredentialSource = gateway
        }
    }

    /// Resolve only the Vercel AI Gateway key off the main thread.
    func checkGatewayCredential() {
        Task {
            let source = await Task.detached {
                (try? AIGatewayCredentialStore.shared.resolve())?.source ?? .missing
            }.value
            gatewayCredentialSource = source
        }
    }

    /// Saves the Vercel AI Gateway key locally (`0600`); false (with `gatewayKeyError`) when that did not work.
    @discardableResult
    func saveGatewayKey(_ key: String) -> Bool {
        do {
            try AIGatewayCredentialStore.shared.save(key)
            gatewayCredentialSource = .saved
            gatewayKeyError = nil
            return true
        } catch {
            gatewayKeyError = (error as? LocalizedError)?.errorDescription ?? "Couldn’t save the Vercel AI Gateway key."
            return false
        }
    }

    func forgetGatewayKey() {
        AIGatewayCredentialStore.shared.forget()
        gatewayCredentialSource = .missing
        gatewayKeyError = nil
    }

    /// Saves the Gemini key locally (`0600`); false (with `keyError`) when that did not work.
    @discardableResult
    func saveKey(_ key: String) -> Bool {
        do {
            try ImageGenCredentialStore.shared.save(key)
            credentialSource = .saved
            keyError = nil
            return true
        } catch {
            keyError = (error as? LocalizedError)?.errorDescription ?? "Couldn’t save the key."
            return false
        }
    }

    func forgetKey() {
        ImageGenCredentialStore.shared.forget()
        credentialSource = .missing
        keyError = nil
    }
}

// MARK: - Mixtape curator

@MainActor
@Observable
final class MixtapeStudio {
    var prompt = MixtapeCurator.starterThemes[0]
    private(set) var blueprint: MixtapeBlueprint?
    private(set) var streamedCharacters = 0
    private(set) var busy = false
    var error: String?
    private var task: Task<Void, Never>?

    func curate(account: ChatGPTAccount, subscriptions: AgentSubscriptionsStudio? = nil) {
        task?.cancel()
        busy = true
        error = nil
        streamedCharacters = 0
        let prompt = prompt
        let subProvider = subscriptions?.connectedProviders.first
        let subManager = subscriptions?.manager
        let useOAuth = account.connected
        let client = account.client
        task = Task {
            defer { busy = false }
            do {
                if let subProvider, let subManager {
                    blueprint = try await MixtapeCurator.curate(
                        prompt: prompt,
                        provider: subProvider,
                        subscriptions: subManager
                    )
                } else if useOAuth {
                    blueprint = try await MixtapeCurator.curate(prompt: prompt, client: client) { delta in
                        await MainActor.run { self.streamedCharacters += delta.count }
                    }
                } else {
                    throw ChatGPTPlanError.signIn
                }
            } catch is CancellationError {
            } catch {
                if useOAuth { account.noteFailure(error) }
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    func cancel() {
        task?.cancel()
        busy = false
    }
}
