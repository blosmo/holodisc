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
        // Without a disc the list holds every type, so it has a filter.
        DiscSetupModel.hasDrive = false
        guard setup.canFilterProducts else { return fail("The product list has no filter") }
        setup.type = .dvd
        guard !setup.products.isEmpty, setup.products.allSatisfy({ $0.profile.format == .dvd }) else { return fail("The filter shows another type") }
        await save("10b-products-dvd-filter")
        DiscSetupModel.hasDrive = true
        setup.type = nil
        guard !setup.canFilterProducts else { return fail("A known disc still has a filter") }
        let slow = DiscTimingLog(
            disc: .init(format: .cd, kind: "CD-R", mediaId: nil, drive: "HOLODISC Simulated CD", readable: 350_000, capacity: 359_844),
            steps: [.speed(kBps: 2822)], error: DiscTimingError.failed(code: "slow", message: ""))
        setup.showForSnapshot(.problem(DiscSetupCopy.tooSlow, useList: true), log: slow)
        await save("10c-drive-too-slow")
        setup.goBack()
        guard await wait(10, { setup.state == .blank }) else { return fail("Back left no usable screen") }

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

        func saveSettings(_ name: String, _ pack: DiscProfile) async {
            let settings = NSWindow(contentViewController: NSHostingController(
                rootView: ConnectionsSettingsView(model: model, initialCategory: .discProfiles, expandedDiscProfile: pack.id)))
            settings.title = DiscSetupCopy.packs
            settings.isReleasedWhenClosed = false
            settings.makeKeyAndOrderFront(nil)
            await save(name, of: settings)
            settings.close()
        }
        await saveSettings("21-settings-disc-packs", saved)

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
        /// The same flow as for a CD, with a simulated DVD or Blu-ray. First the list, then a test burn and a measurement.
        func setUp(_ format: DiscProfile.Format, _ drive: OpticalDrive, from number: Int, pack: DiscProfile) async -> Bool {
            let name = format == .dvd ? "dvd" : "blu-ray"
            func shot(_ offset: Int, _ step: String) async { await save(String(format: "%02d-%@-%@", number + offset, name, step)) }
            // A simulated drive holds a blank of the project's own type.
            model.setMediaPreset(format.blankPreset)
            await waitForCompose(model)
            model.selectDrive(drive)
            DiscSetupModel.measured = [.cd]
            defer { DiscSetupModel.measured = DiscProfile.Format.measurementReady }
            model.openDiscSetup(from: .studio)
            guard let setup = model.discSetup, await wait(10, { setup.state == .list }) else { return fail("Setup does not offer the \(name) list") }
            await shot(0, "list-only")
            setup.showProducts()
            guard let product = setup.products.first, product.profile.format == format else { return fail("No \(name) in the list") }
            await shot(1, "products")
            setup.goBack()

            DiscSetupModel.measured = Set(DiscProfile.Format.allCases)
            guard await wait(10, { setup.state == .blank }) else { return fail("Setup sees no blank \(name)") }
            await shot(2, "blank")
            setup.showForSnapshot(.choose, state: .finished)
            await shot(3, "finished")
            setup.showForSnapshot(.choose)
            StudioModel.simulatedPaceMBs = 60
            setup.burnTestDisc()
            guard await wait(60, { (setup.burnProgress?.fraction ?? 0) >= 0.02 || !setup.isWorking }), setup.isWorking else {
                return fail("The simulated \(name) burn did not start: \(setup.step)")
            }
            await shot(4, "burning")
            setup.stop()
            guard await wait(30, { !setup.isWorking }) else { return fail("The \(name) burn did not stop") }
            // Data reached the disc, so setup says that it is used. Go back and take a new one.
            await shot(5, "burn-stopped")
            setup.goBack()
            guard await wait(10, { setup.state == .blank }) else { return fail("Stop left no usable \(name) screen") }

            StudioModel.simulatedPaceMBs = nil
            setup.burnTestDisc()
            guard await wait(600, { !setup.isWorking }), setup.step == .look else {
                return fail("\(name) setup did not reach the Look step: \(setup.step)")
            }
            guard let measured = model.discProfile(for: format.discFormat), measured.format == format, measured.source == .measured,
                  measured.id != pack.id else { return fail("The measured \(name) pack was not saved") }
            setup.showForSnapshot(.working(.measuring), measured: 0.5)
            await shot(6, "measuring")
            setup.showForSnapshot(.look)
            await shot(7, "look")
            setup.answerRings(seen: true)
            guard setup.step == .ready else { return fail("“Yes” did not finish the \(name) pack: \(setup.step)") }
            await save(String(format: "%02d-%@-ready", number + 8, name))
            setup.close()
            try? await Task.sleep(for: .milliseconds(600))
            DiscProfileEditor.startsAdjusting = true
            await saveSettings(String(format: "%02d-%@-adjust", number + 9, name), measured)
            DiscProfileEditor.startsAdjusting = false
            print("[QA] \(name) setup finished: \(measured.name), code \(measured.mediaId), ±\(measured.rmsDeg ?? 0)°")
            return true
        }
        for (number, format, drive) in [(23, DiscProfile.Format.dvd, OpticalDrive.virtualDVDDryRun), (41, .bd, .virtualDryRun)] {
            guard await setUp(format, drive, from: number, pack: saved) else { return false }
        }
        guard var picked = DiscProfile.library.first(where: { $0.id == "library:verbatim-dvd-r-azo-43533" }) else {
            return fail("The list has no Verbatim DVD-R")
        }
        picked.id = "picked"
        do { try model.saveDiscProfile(picked) } catch { return fail(error.localizedDescription) }
        await saveSettings("60-settings-picked-pack", picked)
        print("[QA] Disc setup finished: \(saved.name), ±\(saved.rmsDeg ?? 0)°")
        return true
    }
}
