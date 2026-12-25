import AppKit
import HoloDiscCore
import SwiftUI

/// `HOLODISC_SUPPORT_DIR=<empty folder> HoloDiscMac --snapshot-print-check <output folder>`
///
/// Burns to a simulated burner with a disc pack, checks that the picture was kept, and then runs a print
/// check on a simulated photo of a disc from a drive that answers one block late. It saves a PNG of each
/// step. No physical drive is listed or opened in this mode.
extension StudioSnapshotQA {
    static func capturePrintCheck(outputDir: URL) async -> Bool {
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
        guard await wait(10, { NSApp.windows.contains { $0.frame.width > 600 } }) else { return fail("No main window") }
        let light = ProcessInfo.processInfo.environment["HOLODISC_SNAPSHOT_LIGHT"] == "1"
        NSApp.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        /// One window for each view, so that a picture shows only that view.
        func show(_ view: some View) -> NSWindow {
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleMask = [.titled]
            window.titleVisibility = .hidden
            window.appearance = NSApp.appearance
            window.makeKeyAndOrderFront(nil)
            return window
        }
        func save(_ window: NSWindow, _ name: String) async {
            for _ in 0..<4 {
                NSApp.activate(ignoringOtherApps: true)
                (window.attachedSheet ?? window).makeKey()
                try? await Task.sleep(for: .milliseconds(500))
                if NSApp.isActive { break }
            }
            if !NSApp.isActive { fputs("[QA] \(name): another app is in front, so buttons look grey.\n", stderr) }
            await saveWindow(window, model: model, to: outputDir.appending(path: "\(name).png"), liveSheet: true)
        }

        AppInstallCoordinator.shared.showInstallSheet = false
        model.showOnboardingSheet = false
        model.showFirstDiscSheet = false
        model.autoEjectAfterBurn = false
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            guard var pack = DiscProfile.library.first(where: { $0.format == .bd }) else { return fail("No Blu-ray pack") }
            pack.id = UUID().uuidString
            pack.name = "My Blu-ray discs"
            pack.mediaId = "VERBAT IMe" // The code of the simulated disc.
            try model.saveDiscProfile(pack)
            model.chooseDiscProfile(pack.id, for: .bd)
            model.newProject()
            model.setDiscSpan(.track)
            await waitForCompose(model)

            // A short burn, from the burn button to the history.
            model.selectDrive(StudioModel.unknownDiscDrive)
            model.showBurnSheet = true
            guard await wait(20, { model.driveProbe?.ready == true && !model.isProbingDrive }) else { return fail("No simulated disc") }
            model.startBurn()
            guard await wait(10, { model.isBurnActive }), await wait(120, { !model.isBurnActive }), model.isBurnCompleted else {
                return fail("The simulated burn did not finish")
            }
            guard let burn = model.burnHistory.entries.first?.id,
                  await wait(10, { model.burnedPrints[burn] != nil }), model.burnedPrints[burn]?.pack == pack else {
                return fail("The burn kept no picture: \(model.burnHistory.entries.count) burns, \(model.burnedPrints.prints.count) pictures, " +
                    "\(String(describing: model.burnedMap?.hologramRadiusMm)) mm, pack in use: \(model.discProfile(for: .bdr25)?.name ?? "none")")
            }
            model.showBurnSheet = false

            // The same burn as a full disc, which would take too long to simulate.
            model.openTemplate(.celestialDragon)
            model.setDiscSpan(.full)
            await waitForCompose(model)
            await model.keepPrint(burn, of: try model.makeWriter())
            guard let print = model.burnedPrints[burn] else { return fail("The full disc kept no picture") }
            let photo = outputDir.appending(path: "simulated-photo.png")
            try await Task.detached { try PrintCheckPhoto.simulated(print).write(to: photo) }.value

            model.rateBurn(burn, .curved)
            let history = show(BurnHistoryView(model: model))
            await save(history, "01-history")
            // A real click on "Find the cause" opens the check above the history.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: 110, y: history.frame.height - 252), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: history.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                NSApp.postEvent(event, atStart: false)
            }
            guard await wait(5, { history.attachedSheet != nil }) else { return fail("“Find the cause” did not open the check") }
            history.close()

            let check = PrintCheckModel(print: print, studio: model), window = show(PrintCheckSheet(model: check))
            await save(window, "02-photo")
            check.open(photo)
            guard await wait(10, { check.photo != nil }) else { return fail("The photo did not open") }
            check.outline = PrintCheckPhoto.outline
            await save(window, "03-circles")

            check.run()
            await save(window, "04-working")
            check.fitAgain()
            // Stopped in the middle, it must start again at once.
            let clock = ContinuousClock(), start = clock.now
            check.run()
            guard await wait(100, { if case .working = check.step { false } else { true } }) else { return fail("The check did not finish") }
            Swift.print("[QA] The check took \(clock.now - start)")
            guard case .result(let cause) = check.step, cause.finding == .delay(1) else { return fail("Wrong cause: \(check.step)") }
            await save(window, "05-result")
            check.applyFix()
            guard case .fixed = check.step, model.discProfiles.profiles.first(where: { $0.id == pack.id })?.readAhead == 1 else {
                return fail("The pack was not fixed")
            }
            await save(window, "06-fixed")

            // The circles far off the disc: no cause, and no fix.
            check.fitAgain()
            check.outline = DiscOutline(x: 350, y: 1000, radius: 320)
            check.run()
            guard await wait(100, { if case .working = check.step { false } else { true } }) else { return fail("The second check did not finish") }
            guard case .unsure = check.step, check.fix == nil else { return fail("It guessed: \(check.step)") }
            await save(window, "07-unsure")
            window.close()

            model.clearBurnHistory()
            guard model.burnedPrints.prints.isEmpty else { return fail("Clearing the history left a picture") }
        } catch { return fail(error.localizedDescription) }
        print("[QA] Print check finished")
        return true
    }
}

/// A made-up photo: tilted, lit from one side, on a disc from a drive that answers one block late.
private enum PrintCheckPhoto {
    static let side = 1400
    static let outline = DiscOutline(x: 700, y: 700, radius: 640)

    static func simulated(_ print: BurnedPrint) throws -> Data {
        let burned = try FittedSpiral(print.pack.fit), late = try FittedSpiral(print.pack.withReadAhead(1).fit)
        // How far each ring turns.
        let turns = (0..<BurnedPrint.rings).map { ring in
            let mm = 24 + (Double(ring) + 0.5) * 34 / Double(BurnedPrint.rings)
            var low = 0.0, high = Double(print.pack.sectors)
            for _ in 0..<50 {
                let middle = (low + high) / 2
                if late.locate(sector: middle).radius < mm { low = middle } else { high = middle }
            }
            return burned.locate(sector: low).theta - late.locate(sector: low).theta
        }
        let picture = [UInt8](print.picture)
        var rgba = [UInt8](repeating: 255, count: 4 * side * side)
        for y in 0..<side { for x in 0..<side {
            let X = (Double(x) - 700) / 640 * 60, Y = (700 - Double(y)) / 640 * 60, mm = (X * X + Y * Y).squareRoot(), a = atan2(Y, X)
            var color = (0.13, 0.12, 0.11)
            if mm < 60, mm > 7.5 {
                let ring = Int(((mm - 24) / 34 * 100).rounded(.down)), sheen = 0.5 + 0.5 * cos(2 * a - 1)
                var light = 0.2 + 0.25 * sheen
                if turns.indices.contains(ring) {
                    let degrees = (a + 0.6 + turns[ring]) * 180 / Double.pi
                    let step = ((Int(degrees.rounded(.down)) % 360) + 360) % 360
                    let drawn = Double(picture[ring * 360 + step]) / 255
                    light += 0.45 * drawn * (0.35 + 0.65 * sheen)
                }
                let hue = mm / 9 + 2 * a
                color = (light * (0.8 + 0.2 * cos(hue)), light * (0.8 + 0.2 * cos(hue - 2.1)), light * (0.8 + 0.2 * cos(hue + 2.1)))
            }
            let i = 4 * (y * side + x), grain = Double((x * 7919 + y * 104_729) % 17) - 8
            rgba[i] = UInt8(max(0, min(255, color.0 * 255 + grain)))
            rgba[i + 1] = UInt8(max(0, min(255, color.1 * 255 + grain)))
            rgba[i + 2] = UInt8(max(0, min(255, color.2 * 255 + grain)))
        } }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * side, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }
}
