import AppKit
import HoloDiscCore
import HoloDiscLiveActivityModel
import Observation
import os
import SwiftUI
@preconcurrency import UserNotifications
#if canImport(ActivityKit) && compiler(>=6.4.2)
@preconcurrency import ActivityKit
#endif

#if canImport(ActivityKit) && compiler(>=6.4.2)
@available(macOS 27.3, *)
private actor BurnActivityKitSession {
    private static let log = Logger(subsystem: "org.holodisc.studio", category: "LiveActivity")
    private var activeActivityID: String?

    func start(with snapshot: BurnLiveSnapshot) async -> (started: Bool, error: String?, needsForegroundRetry: Bool) {
        if let existingID = activeActivityID,
           let existing = Activity<BurnActivityAttributes>.activities.first(where: { $0.id == existingID }) {
            let finalState = BurnActivityAttributes.ContentState(from: snapshot)
            await existing.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
            activeActivityID = nil
        }
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        Self.log.notice("ActivityAuthorizationInfo areActivitiesEnabled=\(enabled, privacy: .public)")
        guard enabled else {
            let message = "ActivityKit Live Activities disabled or unauthorized for this bundle."
            Self.log.notice("\(message, privacy: .public)")
            return (false, message, false)
        }
        let attributes = BurnActivityAttributes(from: snapshot)
        let state = BurnActivityAttributes.ContentState(from: snapshot)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(180))
        do {
            let created = try Activity<BurnActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            activeActivityID = created.id
            Self.log.notice("Started macOS ActivityKit Live Activity: \(created.id, privacy: .public) (active count: \(Activity<BurnActivityAttributes>.activities.count, privacy: .public))")
            return (true, nil, false)
        } catch {
            let description = String(describing: error)
            let detail = "\(description) (\(error.localizedDescription))"
            Self.log.error("Failed to start ActivityKit Live Activity: \(detail, privacy: .public)")
            activeActivityID = nil
            let isVisibilityError = description.contains("visibility")
            return (false, detail, isVisibilityError)
        }
    }

    func update(with snapshot: BurnLiveSnapshot) async {
        guard let activeActivityID,
              let activity = Activity<BurnActivityAttributes>.activities.first(where: { $0.id == activeActivityID }) else { return }
        let state = BurnActivityAttributes.ContentState(from: snapshot)
        let staleDate = snapshot.isTerminal ? nil : Date().addingTimeInterval(180)
        await activity.update(ActivityContent(state: state, staleDate: staleDate))
    }

    func end(with snapshot: BurnLiveSnapshot) async {
        guard let activeActivityID else { return }
        self.activeActivityID = nil
        guard let activity = Activity<BurnActivityAttributes>.activities.first(where: { $0.id == activeActivityID }) else { return }
        let state = BurnActivityAttributes.ContentState(from: snapshot)
        let policy: ActivityUIDismissalPolicy = snapshot.isCompleted
            ? .after(Date().addingTimeInterval(45))
            : .immediate
        Self.log.notice("Ending macOS ActivityKit Live Activity: \(activeActivityID, privacy: .public) stage=\(snapshot.stageLabel, privacy: .public)")
        await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: policy)
    }

    func activeCount() -> Int {
        Activity<BurnActivityAttributes>.activities.count
    }
}
#endif

// MARK: - Native macOS Live Activity, Menu Bar Monitor, Dock Tile & Notifications

/// Coordinates native macOS burn progress surfaces:
/// 1. macOS 27.3+ ActivityKit Live Activities (Menu Bar + Notification Center Live Activity widget)
/// 2. Always-available macOS Menu Bar live status pill (`NSStatusItem`) with Liquid Glass popover
/// 3. Native macOS Dock tile progress bar & percentage badge (`NSApp.dockTile`)
/// 4. Native macOS `UserNotifications` with interactive Eject / Open actions
@MainActor
@Observable
final class BurnLiveActivityController {
    static let shared = BurnLiveActivityController()

    private static let liveActivityDefaultsKey = "HoloDisc.liveBurnActivityEnabled.v1"
    private static let notificationsDefaultsKey = "HoloDisc.burnNotificationsEnabled.v1"

    var liveActivityEnabled: Bool {
        didSet {
            UserDefaults.standard.set(liveActivityEnabled, forKey: Self.liveActivityDefaultsKey)
            if !liveActivityEnabled {
                teardownLiveSurfaces()
            } else if let snapshot = currentSnapshot, !snapshot.isTerminal {
                lastPublishedSnapshot = snapshot
                lastActivityUpdateAt = Date()
                startActivityKitIfAvailable(with: snapshot)
                syncLiveSurfaces(with: snapshot, forceActivityUpdate: false, publishActivityUpdate: false)
                startTickTimer()
            }
        }
    }

    var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Self.notificationsDefaultsKey)
            if notificationsEnabled {
                BurnNotificationManager.shared.requestAuthorizationIfNeeded()
            }
        }
    }

    private(set) var currentSnapshot: BurnLiveSnapshot?
    private(set) var isActivityKitActive = false
    private(set) var lastActivityKitError: String?
    private(set) var activeActivityKitCount = 0

    @ObservationIgnored private var burnStartedAt = Date()
    @ObservationIgnored private var initialEstimatedSeconds: Double?
    @ObservationIgnored private var lastPublishedSnapshot: BurnLiveSnapshot?
    @ObservationIgnored private var lastActivityUpdateAt: Date?
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var terminalCleanupTask: Task<Void, Never>?
    @ObservationIgnored private var activityKitQueue: Task<Void, Never>?
    @ObservationIgnored private var burnGeneration: UInt64 = 0
    @ObservationIgnored private var pendingForegroundActivityStart = false
    @ObservationIgnored private var foregroundActiveRetryCount = 0
    @ObservationIgnored private var foregroundRetryTask: Task<Void, Never>?
    @ObservationIgnored private var didBecomeActiveObserver: NSObjectProtocol?

    // Menu Bar live pill (`NSStatusItem`) + Liquid Glass popover
    @ObservationIgnored private var statusItem: NSStatusItem?
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored private var dockTileImageBase: NSImage?
    @ObservationIgnored private var lastDockBadgeKey: String?

    // Type-erased ActivityKit actor box so the file compiles cleanly across macOS 14–27.3+
    @ObservationIgnored private var activityKitActor: AnyObject?

    private init() {
        if UserDefaults.standard.object(forKey: Self.liveActivityDefaultsKey) == nil {
            self.liveActivityEnabled = true
        } else {
            self.liveActivityEnabled = UserDefaults.standard.bool(forKey: Self.liveActivityDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.notificationsDefaultsKey) == nil {
            self.notificationsEnabled = true
        } else {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: Self.notificationsDefaultsKey)
        }
        self.didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.retryActivityKitStartAfterForegroundActivation()
            }
        }
    }

    // MARK: - Burn Lifecycle Hooks

    /// Clears the cached base Dock icon so subsequent burn progress badges use
    /// the newly selected App Icon from Settings.
    func invalidateDockIconCache() {
        dockTileImageBase = nil
    }

    func beginBurn(
        projectTitle: String,
        driveName: String,
        isVirtual: Bool,
        speedLabel: String,
        initialEstimatedSeconds: Double?
    ) {
        terminalCleanupTask?.cancel()
        terminalCleanupTask = nil
        let now = Date()
        burnStartedAt = now
        self.initialEstimatedSeconds = initialEstimatedSeconds
        lastPublishedSnapshot = nil
        lastActivityUpdateAt = nil

        if notificationsEnabled {
            BurnNotificationManager.shared.requestAuthorizationIfNeeded()
        }

        let snapshot = BurnLiveSnapshot.from(
            progress: nil,
            projectTitle: projectTitle,
            driveName: driveName,
            isVirtual: isVirtual,
            speedLabel: speedLabel,
            isPreparing: true,
            startedAt: now,
            initialEstimatedSeconds: initialEstimatedSeconds,
            now: now
        )
        currentSnapshot = snapshot
        burnGeneration &+= 1
        pendingForegroundActivityStart = false
        foregroundActiveRetryCount = 0
        foregroundRetryTask?.cancel()
        foregroundRetryTask = nil
        lastActivityKitError = nil
        activeActivityKitCount = 0

        guard liveActivityEnabled else { return }
        lastPublishedSnapshot = snapshot
        lastActivityUpdateAt = now
        startActivityKitIfAvailable(with: snapshot)
        syncLiveSurfaces(with: snapshot, forceActivityUpdate: false, publishActivityUpdate: false)
        startTickTimer()
    }

    func updateBurn(
        progress: BurnProgress,
        projectTitle: String,
        driveName: String,
        isVirtual: Bool,
        speedLabel: String,
        isBurnSheetVisible: Bool
    ) {
        let now = Date()
        let snapshot = BurnLiveSnapshot.from(
            progress: progress,
            projectTitle: projectTitle,
            driveName: driveName,
            isVirtual: isVirtual,
            speedLabel: speedLabel,
            isPreparing: false,
            startedAt: burnStartedAt,
            initialEstimatedSeconds: initialEstimatedSeconds,
            now: now
        )
        currentSnapshot = snapshot

        if liveActivityEnabled {
            syncLiveSurfaces(with: snapshot, forceActivityUpdate: false, publishActivityUpdate: !snapshot.isTerminal)
        }

        if snapshot.isTerminal {
            stopTickTimer()
            if liveActivityEnabled {
                let hadActivityKit = isActivityKitActive
                endActivityKitIfAvailable(with: snapshot)
                updateDockTile(with: nil)
                if hadActivityKit {
                    // ActivityKit keeps the completed Live Activity visible for 45s; avoid showing a duplicate pill.
                    removeStatusItem()
                } else {
                    // Keep completed fallback pill visible briefly in Menu Bar so user can glance at final duration.
                    terminalCleanupTask?.cancel()
                    terminalCleanupTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(45))
                        guard !Task.isCancelled, self?.currentSnapshot?.isTerminal == true else { return }
                        self?.removeStatusItem()
                    }
                }
            }
            if notificationsEnabled, let payload = BurnLiveActivityFormatter.terminalNotification(for: snapshot) {
                BurnNotificationManager.shared.post(payload, suppressForegroundBanner: isBurnSheetVisible)
            }
        }
    }

    func clearSession() {
        terminalCleanupTask?.cancel()
        terminalCleanupTask = nil
        stopTickTimer()
        burnGeneration &+= 1
        pendingForegroundActivityStart = false
        foregroundActiveRetryCount = 0
        foregroundRetryTask?.cancel()
        foregroundRetryTask = nil
        if let snap = currentSnapshot, !snap.isTerminal {
            endActivityKitIfAvailable(with: snap)
        }
        currentSnapshot = nil
        lastPublishedSnapshot = nil
        lastActivityUpdateAt = nil
        lastActivityKitError = nil
        activeActivityKitCount = 0
        removeStatusItem()
        updateDockTile(with: nil)
    }

    // MARK: - 1-Second Live Tick (keeps duration & ETA crisp between cluster updates)

    private func startTickTimer() {
        stopTickTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleSecondTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handleSecondTick() {
        guard let snap = currentSnapshot, !snap.isTerminal, liveActivityEnabled else {
            stopTickTimer()
            return
        }
        let now = Date()
        var refreshed = snap
        refreshed.elapsedSeconds = max(snap.elapsedSeconds, now.timeIntervalSince(snap.startedAt))
        if let endDate = snap.estimatedEndDate {
            refreshed.estimatedRemainingSeconds = max(0, endDate.timeIntervalSince(now))
        }
        currentSnapshot = refreshed
        if !isActivityKitActive {
            updateStatusItem(with: refreshed)
        }
    }

    // MARK: - Live Surface Synchronization

    private func syncLiveSurfaces(
        with snapshot: BurnLiveSnapshot,
        forceActivityUpdate: Bool,
        publishActivityUpdate: Bool = true
    ) {
        let now = Date()
        if publishActivityUpdate && (forceActivityUpdate || BurnLiveActivityFormatter.shouldPublishActivityUpdate(
            previous: lastPublishedSnapshot,
            next: snapshot,
            lastPublishedAt: lastActivityUpdateAt,
            now: now
        )) {
            updateActivityKitIfAvailable(with: snapshot)
            lastPublishedSnapshot = snapshot
            lastActivityUpdateAt = now
        }
        if isActivityKitActive {
            removeStatusItem()
        } else {
            updateStatusItem(with: snapshot)
        }
        updateDockTile(with: snapshot.isTerminal ? nil : snapshot)
    }

    private func teardownLiveSurfaces() {
        stopTickTimer()
        terminalCleanupTask?.cancel()
        terminalCleanupTask = nil
        burnGeneration &+= 1
        pendingForegroundActivityStart = false
        foregroundActiveRetryCount = 0
        foregroundRetryTask?.cancel()
        foregroundRetryTask = nil
        if let snap = currentSnapshot {
            endActivityKitIfAvailable(with: snap)
        }
        removeStatusItem()
        updateDockTile(with: nil)
    }

    private func retryActivityKitStartAfterForegroundActivation() {
        guard pendingForegroundActivityStart,
              liveActivityEnabled,
              !isActivityKitActive,
              let snap = currentSnapshot,
              !snap.isTerminal else { return }
        pendingForegroundActivityStart = false
        foregroundRetryTask?.cancel()
        foregroundRetryTask = nil
        startActivityKitIfAvailable(with: snap)
    }

    // MARK: - Native macOS 27.3+ ActivityKit

    private func enqueueActivityKitWork(_ work: @escaping @Sendable () async -> Void) {
        let previous = activityKitQueue
        activityKitQueue = Task {
            await previous?.value
            await work()
        }
    }

    #if canImport(ActivityKit) && compiler(>=6.4.2)
    @available(macOS 27.3, *)
    private func getActivitySession() -> BurnActivityKitSession {
        if let existing = activityKitActor as? BurnActivityKitSession { return existing }
        let created = BurnActivityKitSession()
        activityKitActor = created
        return created
    }
    #endif

    private func startActivityKitIfAvailable(with snapshot: BurnLiveSnapshot) {
        #if canImport(ActivityKit) && compiler(>=6.4.2)
        if #available(macOS 27.3, *) {
            let session = getActivitySession()
            let gen = burnGeneration
            enqueueActivityKitWork { [weak self] in
                let result = await session.start(with: snapshot)
                let count = await session.activeCount()
                await MainActor.run { [weak self] in
                    guard let self, self.burnGeneration == gen else { return }
                    self.isActivityKitActive = result.started
                    self.lastActivityKitError = result.error
                    self.activeActivityKitCount = count
                    if result.started {
                        self.pendingForegroundActivityStart = false
                        self.foregroundActiveRetryCount = 0
                        self.foregroundRetryTask?.cancel()
                        self.foregroundRetryTask = nil
                        self.removeStatusItem()
                    } else if result.needsForegroundRetry,
                              self.liveActivityEnabled,
                              self.currentSnapshot?.isTerminal != true {
                        self.pendingForegroundActivityStart = true
                        if NSApp?.isActive == true, self.foregroundActiveRetryCount < 3 {
                            self.foregroundActiveRetryCount += 1
                            self.foregroundRetryTask?.cancel()
                            self.foregroundRetryTask = Task { @MainActor [weak self] in
                                try? await Task.sleep(for: .milliseconds(350))
                                guard let self,
                                      !Task.isCancelled,
                                      self.burnGeneration == gen,
                                      self.pendingForegroundActivityStart,
                                      self.liveActivityEnabled,
                                      !self.isActivityKitActive,
                                      let snap = self.currentSnapshot,
                                      !snap.isTerminal else { return }
                                self.pendingForegroundActivityStart = false
                                self.startActivityKitIfAvailable(with: snap)
                            }
                        }
                    } else {
                        self.pendingForegroundActivityStart = false
                    }
                }
            }
        }
        #endif
    }

    private func updateActivityKitIfAvailable(with snapshot: BurnLiveSnapshot) {
        #if canImport(ActivityKit) && compiler(>=6.4.2)
        if #available(macOS 27.3, *), let session = activityKitActor as? BurnActivityKitSession {
            enqueueActivityKitWork {
                await session.update(with: snapshot)
            }
        }
        #endif
    }

    private func endActivityKitIfAvailable(with snapshot: BurnLiveSnapshot) {
        #if canImport(ActivityKit) && compiler(>=6.4.2)
        if #available(macOS 27.3, *), let session = activityKitActor as? BurnActivityKitSession {
            isActivityKitActive = false
            activeActivityKitCount = 0
            enqueueActivityKitWork {
                await session.end(with: snapshot)
            }
        }
        #endif
    }

    // MARK: - Native macOS Menu Bar Live Status Item

    private func updateStatusItem(with snapshot: BurnLiveSnapshot) {
        guard NSApp != nil else { return }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.isVisible = true
            if let button = item.button {
                button.imagePosition = .imageLeading
                button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                button.target = self
                button.action = #selector(toggleStatusPopover(_:))
            }
            statusItem = item
        }
        guard let button = statusItem?.button else { return }
        let symbolName: String
        if snapshot.isCompleted {
            symbolName = "checkmark.circle.fill"
        } else if snapshot.isFailed {
            symbolName = "exclamationmark.triangle.fill"
        } else {
            symbolName = "opticaldisc.fill"
        }
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "HoloDisc Burn")
        img?.isTemplate = true
        button.image = img
        button.title = " " + BurnLiveActivityFormatter.menuBarLabel(for: snapshot)
        button.setAccessibilityLabel("\(snapshot.projectTitle) — \(snapshot.stageLabel)")
    }

    private func removeStatusItem() {
        popover?.performClose(nil)
        popover = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func toggleStatusPopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if let popover, popover.isShown {
            popover.performClose(sender)
            return
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentSize = NSSize(width: 320, height: 224)
        pop.contentViewController = NSHostingController(
            rootView: BurnMenuBarPopoverView(
                controller: self,
                onOpenMonitor: { [weak self] in
                    self?.popover?.performClose(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    StudioModel.shared.showBurnSheet = true
                },
                onCancelBurn: { [weak self] in
                    StudioModel.shared.cancelBurn()
                    self?.popover?.performClose(nil)
                },
                onDismiss: { [weak self] in
                    self?.removeStatusItem()
                }
            )
        )
        popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    // MARK: - Native macOS Dock Tile Progress Overlay & Badge

    private func updateDockTile(with snapshot: BurnLiveSnapshot?) {
        guard let app = NSApp else { return }
        let tile = app.dockTile
        guard let snapshot else {
            if lastDockBadgeKey != nil || tile.contentView != nil || tile.badgeLabel != nil {
                lastDockBadgeKey = nil
                tile.badgeLabel = nil
                tile.contentView = nil
                tile.display()
            }
            return
        }
        let key = "\(snapshot.isPreparing)-\(snapshot.percent)"
        guard key != lastDockBadgeKey else { return }
        lastDockBadgeKey = key
        if dockTileImageBase == nil {
            dockTileImageBase = app.applicationIconImage?.copy() as? NSImage
        }
        tile.badgeLabel = snapshot.isPreparing ? nil : "\(snapshot.percent)%"
        let size = tile.size
        let view = DockBurnProgressView(
            frame: NSRect(origin: .zero, size: size),
            icon: dockTileImageBase ?? app.applicationIconImage,
            progress: snapshot.fraction
        )
        tile.contentView = view
        tile.display()
    }
}

// MARK: - Dock Tile Progress Drawing

private final class DockBurnProgressView: NSView {
    private let icon: NSImage?
    private let progress: Double

    init(frame: NSRect, icon: NSImage?, progress: Double) {
        self.icon = icon
        self.progress = min(1, max(0, progress))
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        icon?.draw(in: bounds)

        let barHeight = max(12, bounds.height * 0.115)
        let insetX = bounds.width * 0.10
        let barRect = NSRect(
            x: insetX,
            y: bounds.height * 0.08,
            width: bounds.width - insetX * 2,
            height: barHeight
        )
        let radius = barHeight * 0.5

        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: barRect, xRadius: radius, yRadius: radius).fill()

        NSColor.white.withAlphaComponent(0.28).setStroke()
        let border = NSBezierPath(roundedRect: barRect.insetBy(dx: 0.75, dy: 0.75), xRadius: radius, yRadius: radius)
        border.lineWidth = 1.5
        border.stroke()

        let fillInset: CGFloat = 2.5
        let maxFillWidth = barRect.width - fillInset * 2
        let fillWidth = max(barHeight - fillInset * 2, maxFillWidth * CGFloat(progress))
        let fillRect = NSRect(
            x: barRect.minX + fillInset,
            y: barRect.minY + fillInset,
            width: min(maxFillWidth, fillWidth),
            height: barRect.height - fillInset * 2
        )
        let fillRadius = fillRect.height * 0.5
        NSColor(calibratedRed: 0.18, green: 0.78, blue: 0.98, alpha: 0.98).setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: fillRadius, yRadius: fillRadius).fill()
    }
}

// MARK: - Menu Bar Live Popover View

private struct BurnMenuBarPopoverView: View {
    @Bindable var controller: BurnLiveActivityController
    let onOpenMonitor: () -> Void
    let onCancelBurn: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        if let snap = controller.currentSnapshot {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(accentColor(for: snap).opacity(0.16))
                            .frame(width: 32, height: 32)
                        Image(systemName: symbolName(for: snap))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(accentColor(for: snap))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snap.projectTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text("\(snap.stageLabel) · \(snap.driveName) · \(snap.speedLabel)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text("\(snap.percent)%")
                        .font(.system(size: 16, weight: .bold).monospacedDigit())
                        .foregroundStyle(accentColor(for: snap))
                }

                ProgressView(value: snap.fraction)
                    .tint(accentColor(for: snap))

                HStack(spacing: 0) {
                    metricBlock(
                        label: "Duration",
                        value: BurnETATracker.formatElapsed(snap.elapsedSeconds)
                    )
                    Spacer()
                    metricBlock(
                        label: "Remaining",
                        value: remainingLabel(for: snap)
                    )
                    Spacer()
                    if let clock = BurnLiveActivityFormatter.finishClockLabel(for: snap.estimatedEndDate), !snap.isTerminal {
                        metricBlock(label: "Finish", value: clock.replacingOccurrences(of: "ETA ", with: ""))
                    } else if snap.throughputMBs > 0 {
                        metricBlock(label: "Speed", value: String(format: "%.1f MB/s", snap.throughputMBs))
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if !snap.isTerminal && snap.clustersWritten > 0 {
                    HStack {
                        Text(String(format: "Laser r = %.2f mm", snap.radiusMm))
                        Spacer()
                        Text(String(format: "%.2f MB/s", snap.throughputMBs))
                    }
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button(action: onOpenMonitor) {
                        Text("Open Burn Monitor")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.regular)

                    if snap.isTerminal {
                        Button("Dismiss", action: onDismiss)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    } else {
                        Button("Cancel", role: .destructive, action: onCancelBurn)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    }
                }
            }
            .padding(14)
            .frame(width: 320)
        } else {
            Text("No active burn")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(16)
        }
    }

    private func metricBlock(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
    }

    private func remainingLabel(for snap: BurnLiveSnapshot) -> String {
        if snap.isCompleted { return "Done" }
        if snap.isFailed { return "Failed" }
        if snap.isCancelled { return "Stopped" }
        guard let rem = snap.estimatedRemainingSeconds else { return "Calculating…" }
        return BurnETATracker.formatRemaining(rem).replacingOccurrences(of: " left", with: "")
    }

    private func symbolName(for snap: BurnLiveSnapshot) -> String {
        if snap.isCompleted { return "checkmark.circle.fill" }
        if snap.isFailed { return "exclamationmark.triangle.fill" }
        if snap.isCancelled { return "xmark.circle.fill" }
        return "opticaldisc.fill"
    }

    private func accentColor(for snap: BurnLiveSnapshot) -> Color {
        if snap.isCompleted { return .green }
        if snap.isFailed { return .red }
        if snap.isCancelled { return .orange }
        return Theme.accent
    }
}

// MARK: - Native macOS UserNotifications Manager

@MainActor
final class BurnNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BurnNotificationManager()

    private var configured = false
    private var suppressForegroundNextBanner = false

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app" && Bundle.main.bundleIdentifier != nil
    }

    func configureIfBundled() {
        guard !configured, isBundledApp else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let ejectAction = UNNotificationAction(
            identifier: BurnLiveActivityFormatter.ejectActionID,
            title: "Eject Disc",
            options: []
        )
        let openAction = UNNotificationAction(
            identifier: BurnLiveActivityFormatter.openMonitorActionID,
            title: "Open Burn Monitor",
            options: [.foreground]
        )
        let completeCategory = UNNotificationCategory(
            identifier: BurnLiveActivityFormatter.burnCompleteCategoryID,
            actions: [ejectAction, openAction],
            intentIdentifiers: [],
            options: []
        )
        let alertCategory = UNNotificationCategory(
            identifier: BurnLiveActivityFormatter.burnAlertCategoryID,
            actions: [openAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([completeCategory, alertCategory])
    }

    func requestAuthorizationIfNeeded() {
        guard isBundledApp else { return }
        configureIfBundled()
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    func post(_ payload: BurnNotificationPayload, suppressForegroundBanner: Bool) {
        guard isBundledApp else { return }
        configureIfBundled()
        suppressForegroundNextBanner = suppressForegroundBanner

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.subtitle = payload.subtitle
        content.body = payload.body
        content.sound = .default
        content.categoryIdentifier = payload.categoryIdentifier
        content.interruptionLevel = payload.isSuccess ? .timeSensitive : .active

        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let suppress = await MainActor.run { self.suppressForegroundNextBanner }
        if suppress {
            return [.list]
        }
        return [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionID = response.actionIdentifier
        await MainActor.run {
            switch actionID {
            case BurnLiveActivityFormatter.ejectActionID:
                StudioModel.shared.ejectDisc()
            default:
                NSApp.activate(ignoringOtherApps: true)
                StudioModel.shared.showBurnSheet = true
            }
        }
    }
}
