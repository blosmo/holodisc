import AppKit
import Foundation

@MainActor
final class InstallerDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var titleLabel: NSTextField!
    private var statusLabel: NSTextField!
    private var progressBar: NSProgressIndicator!
    private var actionButton: NSButton!
    private var cancelled = false
    private var finished = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildWindow()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startInstall()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func windowWillClose(_ notification: Notification) {
        cancelled = true
    }

    private func buildWindow() {
        let rect = NSRect(x: 0, y: 0, width: 460, height: 248)
        let style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        window = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.delegate = self
        window.title = "Install HoloDisc"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.055, green: 0.063, blue: 0.086, alpha: 1.0)
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        let content = NSView(frame: rect)
        content.wantsLayer = true
        window.contentView = content

        let iconView = NSImageView(frame: NSRect(x: 194, y: 150, width: 72, height: 72))
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        content.addSubview(iconView)

        titleLabel = NSTextField(labelWithString: "Installing HoloDisc")
        titleLabel.frame = NSRect(x: 28, y: 112, width: 404, height: 28)
        titleLabel.alignment = .center
        titleLabel.font = NSFont.systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = .white
        content.addSubview(titleLabel)

        statusLabel = NSTextField(labelWithString: "Preparing application bundle...")
        statusLabel.frame = NSRect(x: 28, y: 84, width: 404, height: 22)
        statusLabel.alignment = .center
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        statusLabel.textColor = NSColor(srgbRed: 0.65, green: 0.70, blue: 0.79, alpha: 1.0)
        statusLabel.lineBreakMode = .byTruncatingMiddle
        content.addSubview(statusLabel)

        progressBar = NSProgressIndicator(frame: NSRect(x: 44, y: 58, width: 372, height: 12))
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 10
        content.addSubview(progressBar)

        actionButton = NSButton(title: "Cancel", target: self, action: #selector(handleAction))
        actionButton.frame = NSRect(x: 344, y: 16, width: 88, height: 28)
        actionButton.bezelStyle = .rounded
        content.addSubview(actionButton)
    }

    @objc private func handleAction() {
        cancelled = true
        NSApp.terminate(nil)
    }

    private func updateUI(title: String? = nil, status: String, progress: Double, indeterminate: Bool = false) {
        if let title { titleLabel.stringValue = title }
        statusLabel.stringValue = status
        progressBar.isIndeterminate = indeterminate
        if indeterminate {
            progressBar.startAnimation(nil)
        } else {
            progressBar.stopAnimation(nil)
            progressBar.doubleValue = progress
        }
    }

    private func startInstall() {
        guard let sourceApp = Bundle.main.url(forResource: "HoloDisc", withExtension: "app"),
              FileManager.default.fileExists(atPath: sourceApp.path) else {
            showFailure("Bundled HoloDisc.app was not found inside this installer.")
            return
        }

        let sourcePath = sourceApp.path
        let installerVolume = detectMountedDMGVolume()

        Task.detached(priority: .userInitiated) {
            do {
                await MainActor.run {
                    self.updateUI(status: "Closing any running copy of HoloDisc...", progress: 20)
                }
                await self.terminateRunningHoloDisc()

                if await MainActor.run(body: { self.cancelled }) { return }

                await MainActor.run {
                    self.updateUI(status: "Copying HoloDisc to Applications...", progress: 45, indeterminate: true)
                }
                let installedURL = try Self.installApp(from: sourcePath)

                if await MainActor.run(body: { self.cancelled }) { return }

                await MainActor.run {
                    self.updateUI(title: "Opening HoloDisc", status: "Installed in \(installedURL.deletingLastPathComponent().path)", progress: 92)
                }

                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.createsNewApplicationInstance = false
                try await NSWorkspace.shared.openApplication(at: installedURL, configuration: config)

                await MainActor.run {
                    self.finished = true
                    self.updateUI(title: "HoloDisc Installed", status: "Ready in Applications.", progress: 100)
                    self.actionButton.title = "Done"
                }

                if let vol = installerVolume {
                    Self.scheduleVolumeDetach(vol)
                }

                try? await Task.sleep(nanoseconds: 900_000_000)
                await MainActor.run {
                    NSApp.terminate(nil)
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    self.showFailure(message)
                }
            }
        }
    }

    private func showFailure(_ message: String) {
        updateUI(title: "Installation Failed", status: message, progress: 0)
        actionButton.title = "Close"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Install HoloDisc"
        alert.informativeText = message
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) { _ in
            NSApp.terminate(nil)
        }
    }

    private func terminateRunningHoloDisc() async {
        let running = await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: "org.holodisc.studio")
        }
        guard !running.isEmpty else { return }
        await MainActor.run {
            for app in running { app.terminate() }
        }
        for _ in 0..<25 {
            let alive = await MainActor.run {
                !NSRunningApplication.runningApplications(withBundleIdentifier: "org.holodisc.studio").isEmpty
            }
            if !alive { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await MainActor.run {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "org.holodisc.studio") {
                app.forceTerminate()
            }
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
    }

    nonisolated private static func installApp(from sourcePath: String) throws -> URL {
        let fm = FileManager.default
        let systemApps = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let targetApp = systemApps.appendingPathComponent("HoloDisc.app", isDirectory: true)

        if fm.isWritableFile(atPath: systemApps.path) {
            try atomicCopy(from: sourcePath, into: systemApps, finalName: "HoloDisc.app")
            return targetApp
        }

        // Standard non-admin user: request native macOS administrator approval to install to /Applications.
        if try installWithAdminPrivileges(from: sourcePath, targetPath: targetApp.path) {
            return targetApp
        }

        // Fallback to ~/Applications if admin authorization was cancelled.
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: userApps, withIntermediateDirectories: true)
        try atomicCopy(from: sourcePath, into: userApps, finalName: "HoloDisc.app")
        return userApps.appendingPathComponent("HoloDisc.app", isDirectory: true)
    }

    nonisolated private static func atomicCopy(from sourcePath: String, into appsDir: URL, finalName: String) throws {
        let fm = FileManager.default
        let staging = appsDir.appendingPathComponent(".HoloDisc.installing.\(ProcessInfo.processInfo.processIdentifier).app")
        let finalURL = appsDir.appendingPathComponent(finalName)
        let backup = appsDir.appendingPathComponent(".HoloDisc.backup.\(ProcessInfo.processInfo.processIdentifier).app")

        try? fm.removeItem(at: staging)
        try? fm.removeItem(at: backup)

        try runProcess("/usr/bin/ditto", arguments: [sourcePath, staging.path])
        _ = try? runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", staging.path])

        if fm.fileExists(atPath: finalURL.path) {
            try fm.moveItem(at: finalURL, to: backup)
        }
        do {
            try fm.moveItem(at: staging, to: finalURL)
            try? fm.removeItem(at: backup)
        } catch {
            if fm.fileExists(atPath: backup.path) && !fm.fileExists(atPath: finalURL.path) {
                try? fm.moveItem(at: backup, to: finalURL)
            }
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    nonisolated private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func installWithAdminPrivileges(from sourcePath: String, targetPath: String) throws -> Bool {
        let staging = "/Applications/.HoloDisc.installing.\(ProcessInfo.processInfo.processIdentifier).app"
        let cmd = [
            "/bin/rm -rf \(shellQuote(staging))",
            "/usr/bin/ditto \(shellQuote(sourcePath)) \(shellQuote(staging))",
            "/usr/bin/xattr -dr com.apple.quarantine \(shellQuote(staging)) 2>/dev/null || true",
            "/bin/rm -rf \(shellQuote(targetPath))",
            "/bin/mv \(shellQuote(staging)) \(shellQuote(targetPath))",
        ].joined(separator: " && ")

        let escaped = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges with prompt \"HoloDisc needs permission to install into Applications.\""

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus == 0
    }

    nonisolated private static func runProcess(_ path: String, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw NSError(
                domain: "org.holodisc.installer",
                code: Int(proc.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: errText.isEmpty
                        ? "\(URL(fileURLWithPath: path).lastPathComponent) exited with status \(proc.terminationStatus)."
                        : errText,
                ]
            )
        }
    }

    private func detectMountedDMGVolume() -> String? {
        let bundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        if bundlePath.hasPrefix("/Volumes/") {
            let parts = bundlePath.split(separator: "/")
            if parts.count >= 2 {
                return "/Volumes/\(parts[1])"
            }
        }
        // Under Gatekeeper App Translocation, check if a mounted "Install HoloDisc" DMG volume exists.
        if let volumes = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
            if let match = volumes.first(where: { $0.hasPrefix("Install HoloDisc") }) {
                return "/Volumes/\(match)"
            }
        }
        return nil
    }

    nonisolated private static func scheduleVolumeDetach(_ volumePath: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 2 && /usr/bin/hdiutil detach -quiet \(shellQuote(volumePath)) >/dev/null 2>&1 || true"]
        try? proc.run()
    }
}

let app = NSApplication.shared
let delegate = InstallerDelegate()
app.delegate = delegate
app.run()
