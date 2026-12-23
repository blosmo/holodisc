import AppKit
import HoloDiscCore
import SwiftUI

/// `HOLODISC_SUPPORT_DIR=<empty folder> HoloDiscMac --snapshot-disc-setup <output folder>`
///
/// Runs the whole setup flow in the real window with the simulated CD drive, from the burn sheet and
/// back to it: a full simulated burn and a full simulated measurement, which saves the pack. It saves
/// a PNG of each step and stops with exit code 1 when a step does not arrive. The app lists no
/// physical drive in this mode.
extension StudioSnapshotQA {
    static func captureDiscSetup(outputDir: URL) async -> Bool {
        // Without this folder the app would save the simulated pack in the person's own settings.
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
              let window = NSApp.windows.first(where: { $0.frame.width > 600 }) else {
            return fail("No main window")
        }
        // Only this process changes, never the person's own setting.
        let light = ProcessInfo.processInfo.environment["HOLODISC_SNAPSHOT_LIGHT"] == "1"
        NSApp.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        NSApp.windows.forEach { $0.appearance = NSApp.appearance }
        // Two burns at the same slow pace, so that their pictures show the same progress.
        StudioModel.simulatedPaceMBs = 30
        func save(_ name: String, of target: NSWindow? = nil) async {
            // A window in the background draws its main button grey.
            for _ in 0..<4 {
                NSApp.activate(ignoringOtherApps: true)
                (target ?? window.attachedSheet ?? window).makeKey()
                try? await Task.sleep(for: .milliseconds(600))
                if NSApp.isActive { break }
            }
            if !NSApp.isActive { fputs("[QA] \(name): another app is in front, so buttons look grey.\n", stderr) }
            await saveWindow(target ?? window, model: model, to: outputDir.appending(path: "\(name).png"), liveSheet: true)
        }

        window.setFrame(NSRect(x: 60, y: 60, width: 1264, height: 860), display: true)
        window.makeKeyAndOrderFront(nil)
        AppInstallCoordinator.shared.showInstallSheet = false
        model.showOnboardingSheet = false
        model.showHome = true
        model.showFirstDiscSheet = true
        await save("01-first-launch")
        model.showFirstDiscSheet = false

        model.newProject()
        model.setMediaPreset(.cdR700)
        await waitForCompose(model)
        model.status = nil
        model.selectDrive(.virtualDrive(for: .cdr700))
        guard await wait(10, { !model.isProbingDrive }), model.drives.allSatisfy(\.isVirtual) else {
            return fail("The simulated drive is not ready")
        }

        // The burn sheet offers setup first, and the burn stays possible.
        model.showBurnSheet = true
        guard await wait(10, { model.driveProbe != nil && !model.isProbingDrive }) else { return fail("No simulated disc") }
        // Let the sheet arrive first, as a person would.
        try? await Task.sleep(for: .seconds(1))
        await save("02-burn-sheet-without-a-pack")

        // The same disc in an ordinary burn, to compare with the test burn.
        let half = 0.45
        model.burnSpeed = .max
        model.startBurn()
        guard await wait(120, { (model.burnProgress?.fraction ?? 0) >= half || !model.isBurnActive }), model.isBurnActive else {
            return fail("The ordinary burn did not start")
        }
        await save("03-burning-a-picture")
        model.cancelBurn()
        await model.waitForBurnToFinish()
        model.clearBurnSession()
        guard await wait(10, { !model.isProbingDrive }) else { return fail("The simulated drive is not ready") }

        model.openDiscSetup(from: .burnSheet)
        guard let setup = model.discSetup, await wait(10, { setup.state == .blank }) else { return fail("Setup sees no blank disc") }
        await save("04-blank-cd")
        // A stray key must never start the test burn.
        for (keyCode, text) in [(UInt16(36), "\r"), (49, " "), (76, "\u{3}")] {
            guard let sheet = NSApp.windows.compactMap(\.attachedSheet).last(where: { $0.attachedSheet == nil }) else {
                return fail("The setup sheet is not open")
            }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: sheet.windowNumber, context: nil, characters: text,
                                                   charactersIgnoringModifiers: text, isARepeat: false, keyCode: keyCode) else { continue }
                if type == .keyUp || !sheet.performKeyEquivalent(with: event) { sheet.sendEvent(event) }
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !setup.isWorking, setup.step == .choose else { return fail("Key \(keyCode) pressed a button on the setup screen") }
            guard model.discSetup != nil else { return fail("Key \(keyCode) closed setup") }
        }
        for (name, state) in [("05-no-drive", DiscSetupState.noDrive), ("06-empty-drive", .empty), ("07-checking", .checking),
                              ("08-finished-cd", .finished), ("09-other-disc", .other)] {
            setup.showForSnapshot(.choose, state: state)
            await save(name)
        }
        setup.showForSnapshot(.choose)
        setup.showProducts()
        await save("10-products")
        setup.goBack()

        setup.burnTestDisc()
        guard await wait(120, { (setup.burnProgress?.fraction ?? 0) >= half || !setup.isWorking }), setup.isWorking else {
            return fail("The simulated burn did not start: \(setup.step)")
        }
        await save("11-burning-the-test-disc")
        guard await wait(300, { setup.step == .working(.measuring) || !setup.isWorking }) else { return fail("No measurement") }
        // Stop looks at the disc again before a button appears. The simulated disc is always blank.
        setup.stop()
        guard await wait(30, { !setup.isWorking }), setup.step == .choose, setup.state == .checking else {
            return fail("Stop did not look at the disc again: \(setup.step), \(setup.state)")
        }
        guard await wait(10, { setup.state == .blank }), model.discProfiles.profiles.isEmpty else { return fail("Stop left no usable screen") }

        StudioModel.simulatedPaceMBs = 400
        setup.burnTestDisc()
        guard await wait(300, { !setup.isWorking }), setup.step == .look else {
            return fail("Setup did not reach the Look step: \(setup.step)")
        }
        // Saved before anyone answers. Closing the app here keeps the pack.
        guard let measured = model.discProfiles.profiles.first, measured.source == .measured, !measured.ringsSeen,
              model.discProfile(for: .cdr700) == measured else { return fail("The measured pack was not saved at once") }
        await save("14-look")
        // The simulated measurement ends in about a second, too soon for a picture. Show the step again.
        setup.showForSnapshot(.working(.measuring), measured: half)
        await save("12-measuring-the-test-disc")
        setup.showForSnapshot(.working(.measuring), measured: half, knownDisc: false)
        await save("13-measuring-another-disc")
        setup.showForSnapshot(.reload)
        await save("18-load-the-disc-again")
        setup.showForSnapshot(.problem(DiscSetupCopy.cannotMeasure, useList: true))
        await save("17-cannot-measure")
        setup.showForSnapshot(.look)
        setup.answerRings(seen: false)
        await save("15-try-another-brand")
        setup.showForSnapshot(.look)
        setup.answerRings(seen: true)
        guard setup.step == .ready, model.discProfiles.profiles.count == 1, let saved = model.discProfiles.profiles.first,
              saved.ringsSeen, saved.id == measured.id else { return fail("“Yes” did not finish the pack: \(setup.step)") }
        await save("16-ready")
        setup.close()
        try? await Task.sleep(for: .milliseconds(600))
        guard model.discSetup == nil, model.showBurnSheet else { return fail("Setup did not go back to the burn sheet") }
        await save("19-back-on-the-burn-sheet")
        model.chooseDiscProfile(nil, for: .cd)
        await save("20-burn-sheet-none")
        model.chooseDiscProfile(saved.id, for: .cd)
        model.showBurnSheet = false
        try? await Task.sleep(for: .milliseconds(600))

        let settings = NSWindow(contentViewController: NSHostingController(
            rootView: ConnectionsSettingsView(model: model, initialCategory: .discProfiles, expandedDiscProfile: saved.id)))
        settings.title = DiscSetupCopy.packs
        settings.isReleasedWhenClosed = false
        settings.makeKeyAndOrderFront(nil)
        await save("21-settings-disc-packs", of: settings)
        settings.close()

        model.status = nil
        model.setMediaPreset(.dvdR47)
        await waitForCompose(model)
        model.selectDrive(.virtualDrive(for: .dvdr47))
        guard await wait(10, { model.driveProbe?.isDVDR == true && !model.isProbingDrive }) else {
            return fail("The simulated DVD drive is not ready")
        }
        model.showBurnSheet = true
        await save("22-burn-sheet-dvd-without-a-pack")
        model.showBurnSheet = false
        try? await Task.sleep(for: .milliseconds(600))
        model.openDiscSetup(from: .studio)
        guard let dvd = model.discSetup, await wait(10, { dvd.state == .dvd }) else { return fail("Setup sees no DVD") }
        await save("23-dvd")
        guard let product = dvd.products.first else { return fail("No DVD in the list") }
        dvd.showProducts()
        dvd.choose(product.profile)
        guard dvd.step == .ready, model.discProfile(for: .dvdr47)?.name == product.profile.name else { return fail("The DVD was not saved") }
        await save("24-dvd-ready")
        dvd.close()
        print("[QA] Disc setup finished: \(saved.name), ±\(saved.rmsDeg ?? 0)°")
        return true
    }
}
