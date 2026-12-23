import AppKit
import HoloDiscCore
import Observation
import SwiftUI

// MARK: - Subscription Connections Controller (Antigravity, Codex, Claude)

@MainActor
@Observable
final class AgentSubscriptionsStudio {
    let manager: AgentSubscriptionManager
    private(set) var statuses: [AgentSubscriptionProvider: AgentSubscriptionStatus] = {
        var map: [AgentSubscriptionProvider: AgentSubscriptionStatus] = [:]
        for p in AgentSubscriptionProvider.allCases {
            map[p] = AgentSubscriptionStatus(provider: p, state: .checking)
        }
        return map
    }()
    var configs: [AgentSubscriptionProvider: AgentSubscriptionConfig]
    private(set) var refreshing = false
    var actionNotice: String?

    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(manager: AgentSubscriptionManager = AgentSubscriptionManager()) {
        self.manager = manager
        self.configs = manager.store.allConfigs()
    }

    func status(for provider: AgentSubscriptionProvider) -> AgentSubscriptionStatus {
        statuses[provider] ?? AgentSubscriptionStatus(provider: provider, state: .checking)
    }

    func config(for provider: AgentSubscriptionProvider) -> AgentSubscriptionConfig {
        configs[provider] ?? AgentSubscriptionConfig()
    }

    func isConnected(_ provider: AgentSubscriptionProvider) -> Bool {
        status(for: provider).isConnected
    }

    var connectedProviders: [AgentSubscriptionProvider] {
        AgentSubscriptionProvider.allCases.filter { isConnected($0) }
    }

    var enabledConnectedProviders: [AgentSubscriptionProvider] {
        AgentSubscriptionProvider.allCases.filter { isConnected($0) && config(for: $0).enabledForReview }
    }

    func setEnabledForReview(_ enabled: Bool, for provider: AgentSubscriptionProvider) {
        var cfg = config(for: provider)
        cfg.enabledForReview = enabled
        configs[provider] = cfg
        manager.store.save(cfg, for: provider)
    }

    func setModelOverride(_ model: String, for provider: AgentSubscriptionProvider) {
        var cfg = config(for: provider)
        cfg.modelOverride = model
        configs[provider] = cfg
        manager.store.save(cfg, for: provider)
    }

    func setCustomExecutablePath(_ path: String, for provider: AgentSubscriptionProvider) {
        var cfg = config(for: provider)
        cfg.customExecutablePath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        configs[provider] = cfg
        manager.store.save(cfg, for: provider)
        refresh(provider)
    }

    func refreshAll() {
        refreshTask?.cancel()
        refreshing = true
        let mgr = manager
        refreshTask = Task {
            let results = await mgr.checkAllStatuses()
            guard !Task.isCancelled else { return }
            for (provider, st) in results {
                statuses[provider] = st
            }
            refreshing = false
        }
    }

    func refresh(_ provider: AgentSubscriptionProvider) {
        statuses[provider] = AgentSubscriptionStatus(provider: provider, state: .checking,
                                                     executablePath: statuses[provider]?.executablePath)
        let mgr = manager
        Task {
            let st = await mgr.checkStatus(for: provider)
            statuses[provider] = st
        }
    }

    /// Launches Terminal cleanly via an executable `.command` helper script (no Apple Events prompt)
    /// so the user can complete OAuth sign-in for Antigravity, Codex, or Claude in one click.
    func launchSignIn(for provider: AgentSubscriptionProvider) {
        actionNotice = nil
        let escapedPathPrefix = manager.searchDirectories
            .joined(separator: ":")
            .replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/zsh
        rm -f -- "$0"
        export PATH='\(escapedPathPrefix)':"$PATH"
        clear
        echo "HoloDisc — Connect \(provider.displayName) (\(provider.subscriptionLabel))"
        echo "Running: \(provider.loginCommand)"
        echo ""
        \(provider.loginCommand)
        echo ""
        echo "Done. Return to HoloDisc Settings and click Refresh."
        """
        let helperDir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-signin", directoryHint: .isDirectory)
        let url = helperDir.appending(path: "holodisc-connect-\(provider.rawValue)-\(UUID().uuidString).command")
        do {
            try FileManager.default.createDirectory(at: helperDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
            actionNotice = "Opened Terminal for \(provider.displayName) sign-in. Click Refresh once authenticated."
        } catch {
            actionNotice = "Run `\(provider.loginCommand)` in Terminal, then click Refresh."
        }
    }

    func openInstallPage(for provider: AgentSubscriptionProvider) {
        NSWorkspace.shared.open(provider.installURL)
    }
}

// MARK: - Multi-Agent Review Controller

@MainActor
@Observable
final class MultiAgentReviewStudio {
    enum AgentRunState: Equatable {
        case idle
        case running
        case completed(AgentReviewVerdict)
        case failed(String)
    }

    var selectedReviewers: Set<ReviewAgentKind> = []
    var focusNote = ""
    private(set) var isRenderingPack = false
    private(set) var isRunning = false
    private(set) var reviewPack: HologramReviewPack?
    private(set) var opticalPreviewImage: NSImage?
    private(set) var anaglyphPreviewImage: NSImage?
    private(set) var agentStates: [ReviewAgentKind: AgentRunState] = [:]
    private(set) var consensus: CouncilConsensus?
    private(set) var lastRunProject: DiscProject?
    var error: String?

    @ObservationIgnored private var reviewTask: Task<Void, Never>?
    @ObservationIgnored private var didAutoSelect = false

    var orderedSelectedReviewers: [ReviewAgentKind] {
        ReviewAgentKind.uiOrdered.filter { selectedReviewers.contains($0) }
    }

    var completedVerdicts: [AgentReviewVerdict] {
        ReviewAgentKind.allOrdered.compactMap { kind in
            if case .completed(let verdict) = agentStates[kind] { return verdict }
            return nil
        }
    }

    func isAvailable(_ kind: ReviewAgentKind, model: StudioModel) -> Bool {
        switch kind {
        case .subscription(.codex):
            model.subscriptions.isConnected(.codex) || model.account.connected
        case .subscription(let p):
            model.subscriptions.isConnected(p)
        case .chatGPT:
            model.account.connected
        case .gemini:
            model.designAgent.geminiSource != .missing
        }
    }

    func availableReviewers(model: StudioModel) -> [ReviewAgentKind] {
        ReviewAgentKind.uiOrdered.filter { isAvailable($0, model: model) }
    }

    func syncSelectionWithAvailable(model: StudioModel) {
        let available = Set(availableReviewers(model: model))
        // Drop any reviewer that is no longer available.
        selectedReviewers = selectedReviewers.intersection(available)
        guard !didAutoSelect || selectedReviewers.isEmpty else { return }
        var picks = Set<ReviewAgentKind>()
        for p in model.subscriptions.enabledConnectedProviders {
            picks.insert(.subscription(p))
        }
        if model.account.connected && model.subscriptions.config(for: .codex).enabledForReview {
            picks.insert(.subscription(.codex))
        }
        if picks.isEmpty {
            if available.contains(.gemini) { picks.insert(.gemini) }
        }
        if !picks.isEmpty {
            selectedReviewers = picks
            didAutoSelect = true
        }
    }

    func toggleReviewer(_ kind: ReviewAgentKind, model: StudioModel) {
        guard isAvailable(kind, model: model) else { return }
        didAutoSelect = true
        if selectedReviewers.contains(kind) {
            selectedReviewers.remove(kind)
        } else {
            selectedReviewers.insert(kind)
        }
    }

    func runReview(model: StudioModel) {
        cancel()
        error = nil
        syncSelectionWithAvailable(model: model)
        let reviewers = orderedSelectedReviewers
        guard !reviewers.isEmpty else {
            error = "Connect Antigravity, Codex, Claude, or Gemini to run a review."
            return
        }

        let reviewingPrint = model.reviewPrintProject != nil
        let projectSnapshot = model.reviewPrintProject ?? model.project
        let fieldSnapshot = model.field
        let focus = focusNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let priorDir = reviewPack?.directoryURL
        let subscriptions = model.subscriptions.manager
        let chatGPT = model.account.connected ? model.account.client : nil
        let geminiKey: (@Sendable () async throws -> String)? = model.designAgent.geminiSource != .missing
            ? { @Sendable () async throws -> String in
                try await Task.detached { try GeminiCredentialStore.shared.key() }.value
            }
            : nil

        isRenderingPack = true
        isRunning = true
        consensus = nil
        lastRunProject = projectSnapshot
        agentStates = [:]
        for r in reviewers { agentStates[r] = .running }

        reviewTask = Task {
            defer {
                isRenderingPack = false
                isRunning = false
                reviewTask = nil
            }
            do {
                // Recompute full-resolution field if the canvas currently only holds a draft.
                let pack = try await Task.detached(priority: .userInitiated) { () throws -> HologramReviewPack in
                    if let priorDir { try? FileManager.default.removeItem(at: priorDir) }
                    let highResField: HologramField
                    if reviewingPrint {
                        highResField = AnimationComposer.compose(projectSnapshot, options: .burn(projectSnapshot.discFormat))
                    } else if fieldSnapshot.radialBins >= 160 && fieldSnapshot.angularBins >= 768 {
                        highResField = fieldSnapshot
                    } else {
                        highResField = MultiviewProjector.project(
                            projectSnapshot,
                            options: MultiviewProjector.Options(radialBins: 200, angularBins: 960, rasterSize: 512)
                        )
                    }
                    return try HologramReviewRenderer.renderReviewPack(
                        project: projectSnapshot,
                        field: highResField,
                        panelSize: 420
                    )
                }.value
                try Task.checkCancellation()

                reviewPack = pack
                opticalPreviewImage = NSImage(data: pack.opticalMultiAnglePNG)
                anaglyphPreviewImage = NSImage(data: pack.anaglyphDepthPNG)
                isRenderingPack = false

                let engine = MultiAgentReviewer(
                    subscriptions: subscriptions,
                    chatGPT: chatGPT,
                    geminiAPIKey: geminiKey
                )

                _ = await engine.review(pack: pack, reviewers: reviewers, focusNote: focus) { kind, result in
                    await MainActor.run {
                        switch result {
                        case .success(let verdict):
                            self.agentStates[kind] = .completed(verdict)
                        case .failure(let err):
                            let msg = (err as? LocalizedError)?.errorDescription ?? err.localizedDescription
                            self.agentStates[kind] = .failed(msg)
                        }
                        let verdicts = self.completedVerdicts
                        self.consensus = verdicts.isEmpty ? nil : CouncilConsensus.synthesize(from: verdicts)
                    }
                }
            } catch is CancellationError {
                for r in reviewers where agentStates[r] == .running {
                    agentStates[r] = .failed("Canceled")
                }
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                for r in reviewers where agentStates[r] == .running {
                    agentStates[r] = .idle
                }
            }
        }
    }

    func cancel() {
        reviewTask?.cancel()
        reviewTask = nil
        isRenderingPack = false
        isRunning = false
    }

    func clearResults() {
        cancel()
        lastRunProject = nil
        if let dir = reviewPack?.directoryURL {
            try? FileManager.default.removeItem(at: dir)
        }
        reviewPack = nil
        opticalPreviewImage = nil
        anaglyphPreviewImage = nil
        agentStates.removeAll()
        consensus = nil
        error = nil
    }

    func applyFixesInDesigner(model: StudioModel) {
        guard let prompt = consensus?.suggestedFixPrompt, !prompt.isEmpty else { return }
        model.inspectorTab = .agent
        if model.designAgent.isConfigured(account: model.account, subscriptions: model.subscriptions) {
            model.designAgent.send(prompt, model: model)
        } else {
            model.designAgent.prompt = prompt
            model.focusAgentInputToken &+= 1
        }
    }
}
