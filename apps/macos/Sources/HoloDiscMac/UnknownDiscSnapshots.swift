import AppKit
import HoloDiscCore
import SwiftUI

/// `HOLODISC_SUPPORT_DIR=<empty folder> HoloDiscMac --snapshot-unknown-disc <output folder>`
///
/// Opens the burn window with a simulated burner that holds a `VERBAT IMe` Blu-ray, presses the real
/// buttons and saves a PNG of each step. It stops with exit code 1 when a burn or a queued print starts
/// before the person answers. No physical drive is listed or opened in this mode.
extension StudioSnapshotQA {
    static func captureUnknownDisc(outputDir: URL) async -> Bool {
        guard HoloDiscPaths.isOverridden else {
            fputs("[QA] Set HOLODISC_SUPPORT_DIR to an empty folder first.\n", stderr)
            return false
        }
        let model = StudioModel.shared
        func fail(_ text: String) -> Bool { fputs("[QA] \(text)\n", stderr); return false }
        func wait(_ seconds: Double, _ ready: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !ready() {
                guard Date() < end else { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        do { try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true) }
        catch { return fail(error.localizedDescription) }
        guard await wait(10, { NSApp.windows.contains { $0.frame.width > 600 } }),
              let window = NSApp.windows.first(where: { $0.frame.width > 600 }) else { return fail("No main window") }
        let light = ProcessInfo.processInfo.environment["HOLODISC_SNAPSHOT_LIGHT"] == "1"
        NSApp.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        NSApp.windows.forEach { $0.appearance = NSApp.appearance }
        func save(_ name: String) async {
            for _ in 0..<4 {
                NSApp.activate(ignoringOtherApps: true)
                (window.attachedSheet ?? window).makeKey()
                try? await Task.sleep(for: .milliseconds(600))
                if NSApp.isActive { break }
            }
            if !NSApp.isActive { fputs("[QA] \(name): another app is in front, so buttons look grey.\n", stderr) }
            await saveWindow(window, model: model, to: outputDir.appending(path: "\(name).png"), liveSheet: true)
        }
        /// A real mouse click in the burn window, in points from its bottom left corner.
        func click(_ x: CGFloat, _ y: CGFloat) async {
            guard let sheet = window.attachedSheet else { return }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                NSApp.postEvent(event, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
        /// The blue button on the right, and the grey button next to it.
        func clickMain() async { await click(530, 27) }
        func clickSecond() async { await click(410, 27) }
        let startTest = CGPoint(x: 165, y: 163)
        var untouched: Bool { !model.hasBurnSession && !model.isBurnActive && model.printQueue.isEmpty }

        window.setFrame(NSRect(x: 60, y: 60, width: 1264, height: 860), display: true)
        window.makeKeyAndOrderFront(nil)
        AppInstallCoordinator.shared.showInstallSheet = false
        model.showOnboardingSheet = false
        model.showFirstDiscSheet = false
        model.newProject()
        await waitForCompose(model)
        model.status = nil
        model.autoEjectAfterBurn = false
        model.selectDrive(StudioModel.unknownDiscDrive)
        model.showBurnSheet = true
        guard await wait(20, { model.driveProbe?.ready == true && !model.isProbingDrive }),
              model.driveProbe?.mediaID == "VERBAT IMe", !model.selectedDrive.isVirtual else { return fail("No simulated disc") }
        try? await Task.sleep(for: .seconds(1))
        await save("01-unknown-disc")

        await clickMain()
        guard untouched else { return fail("Burn did not ask first") }
        await save("02-burn-asks-first")
        await clickMain()
        guard untouched, model.discSetup?.host == .burnSheet else { return fail("“Set up a pack” did not open setup") }
        _ = await wait(15) { model.discSetup?.state == .blank }
        await save("03-set-up-a-pack")
        model.closeDiscSetup()
        guard await wait(20, { model.driveProbe?.ready == true && !model.isProbingDrive }) else { return fail("The disc did not come back") }
        try? await Task.sleep(for: .seconds(1))

        await clickSecond()
        guard untouched else { return fail("Add to Queue did not ask first") }
        await save("04-queue-asks-first")
        await clickSecond()
        guard model.printQueue.count == 1, !model.hasBurnSession else { return fail("“Add anyway” did not add one design") }
        model.printQueue.forEach { model.removePrint($0.id) }

        // "Add Current Design" does not ask, so the first Print Next does.
        try? await Task.sleep(for: .milliseconds(700))
        model.setDiscSpan(.track)
        await waitForCompose(model)
        BurnQueueDrawer.startsExpanded = true
        model.enqueuePrint()
        model.printQueueVisible = true
        guard await wait(10, { model.canStartNextPrint }) else { return fail("Print Next is not ready: \(model.printQueueStatus)") }
        await save("08-queue-ready")
        model.startNextPrint()
        guard await wait(10, { model.canStartNextPrint }), !model.hasBurnSession, model.printQueue.count == 1,
              model.printQueueStatus == DiscSetupCopy.unknownDiscQueue else {
            return fail("The first Print Next did not ask: \(model.printQueueStatus)")
        }
        await save("09-queue-asks-first")
        guard await wait(10, { model.canStartNextPrint }) else { return fail("Print Next is not ready again") }
        model.startNextPrint()
        guard await wait(10, { model.isBurnActive }), await wait(120, { !model.isBurnActive }), model.isBurnCompleted else {
            return fail("The second Print Next did not burn")
        }
        model.clearBurnSession()
        model.printQueueVisible = false
        model.setDiscSpan(.full)
        await waitForCompose(model)

        // The five-ring test needs a built-in track.
        model.showBurnSheet = true
        guard await wait(20, { window.attachedSheet != nil && model.driveProbe?.ready == true && !model.isProbingDrive }) else {
            return fail("The burn window did not open again")
        }
        model.showingDriveCalibration = true
        try? await Task.sleep(for: .milliseconds(700))
        await save("05-calibration-start")
        await click(startTest.x, startTest.y)
        await save("05-five-ring-guide")
        await click(300, 85)
        guard untouched, model.discSetup?.host == .burnSheet else { return fail("The five-ring guide does not offer a pack") }
        model.closeDiscSetup()
        guard await wait(20, { model.driveProbe?.ready == true && !model.isProbingDrive }) else { return fail("The disc did not come back") }
        model.showingDriveCalibration = false
        try? await Task.sleep(for: .milliseconds(500))

        // A chosen track is an answer: no question. The person's own project is not open in this mode.
        let project = model.project
        model.project.mediaPreset = .verbatIMeBX6A031
        await waitForCompose(model)
        try? await Task.sleep(for: .milliseconds(500))
        await save("06-chosen-track")
        model.project = project
        await waitForCompose(model)

        model.setDiscSpan(.track)
        await waitForCompose(model)
        await clickMain()
        guard untouched else { return fail("The second burn did not ask first") }
        await clickSecond()
        guard model.hasBurnSession else { return fail("“Burn anyway” did not start") }
        guard await wait(120, { !model.isBurnActive }), model.isBurnCompleted else {
            return fail("The simulated burn did not finish: \(String(describing: model.burnProgress?.stage))")
        }
        await save("07-burned-anyway")
        guard let report = model.burnHistory.entries.first?.report, report.contains("\nPack: none\n") else {
            return fail("The report has no pack line")
        }
        print("[QA] Unknown disc finished\n\(report)")
        return true
    }
}
