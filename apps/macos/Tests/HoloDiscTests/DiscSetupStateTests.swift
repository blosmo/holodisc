import Testing
@testable import HoloDiscCore

/// The same cases as "the next step" in `desktop/src/lib/discSetup.test.ts`.
@Suite("Disc setup: the next step")
struct DiscSetupStateTests {
    private func disc(_ profile: UInt16, blank: Bool = true, freeBlocks: UInt32? = nil) -> DiscProbe {
        DiscProbe(vendor: "HL-DT-ST", product: "BD-RE BP71N", profile: profile, profileName: MMCCDB.profileName(profile),
                  isBDRSRM: profile == 0x41, isBlank: blank, zeroSpareAreas: true, trackStartLBA: 0, nwaValid: blank,
                  nextWritableAddress: 0, freeBlocks: freeBlocks ?? (blank ? 359_000 : 0), supportsStreamingWrite: false)
    }

    private func now(_ probe: DiscProbe?, _ text: String? = nil, drive: Bool = true, checking: Bool = false,
                     ready: Set<DiscProfile.Format> = [.cd, .dvd, .bd]) -> DiscSetupState {
        DiscSetupState(hasDrive: drive, isChecking: checking, probe: probe, issue: DriveIssue(text), ready: ready)
    }

    @Test func followsTheDiscInTheDrive() {
        #expect(now(nil, drive: false) == .noDrive)
        #expect(now(nil, checking: true) == .checking)
        #expect(now(disc(0x09)) == .blank)
        #expect(now(disc(0x09, freeBlocks: 500_000)) == .problem)
        #expect(now(disc(0x11)) == .blank && now(disc(0x1B)) == .blank && now(disc(0x41)) == .blank)
        #expect(now(disc(0x11), ready: [.cd]) == .list && now(disc(0x41), ready: [.cd, .dvd]) == .list)
        // A rewritable Blu-ray, a DVD-RAM and a two-layer DVD.
        for profile: UInt16 in [0x43, 0x12, 0x2B] { #expect(now(disc(profile)) == .other) }
        #expect(now(disc(0)) == .empty)
    }

    @Test func measuresAFinishedDiscWhichIsNeverReadyToBurn() {
        #expect(now(disc(0x09, blank: false)) == .finished)
        #expect(now(disc(0x08, blank: false)) == .finished)
        for profile: UInt16 in [0x10, 0x11, 0x1B, 0x40, 0x41] {
            #expect(now(disc(profile, blank: false)) == .finished)
            #expect(now(disc(profile, blank: false), ready: [.cd]) == .list)
        }
        // macOS mounted it, so the drive gives no answer.
        #expect(now(nil, DriveIssue.finishedDiscText) == .finished)
    }

    @Test func tellsAnEmptyDriveFromABrokenOne() {
        for text in [nil, "", "Medium not present", DriveIssue.trayOpenText] { #expect(now(nil, text) == .empty) }
        #expect(now(nil, "Drive is becoming ready") == .checking)
        #expect(now(nil, "Access denied") == .problem)
        #expect(DiscSetupState.allCases.filter(\.waitsForDisc) == [.noDrive, .empty])
    }

    @Test func givesEveryPackItsOwnName() {
        #expect(DiscProfile.packName("CD-R pack", taken: []) == "CD-R pack")
        #expect(DiscProfile.packName("CD-R pack", taken: ["cd-r pack", "CD-R pack 2"]) == "CD-R pack 3")
    }

    /// People read "pack". Only the report about a drive keeps the technical word.
    @Test func messagesSayPack() throws {
        var pack = try #require(DiscProfile.library.first)
        let messages = [DiscProfile.Invalid.notAProfile.reason, DiscProfile.Invalid.unsupported.reason,
                        HybridISOError.profileMismatch("Blue box").errorDescription ?? ""]
        for text in messages { #expect(text.contains("pack") && !text.contains("profile"), "\(text)") }
        pack.name = " "
        #expect(throws: DiscProfile.Invalid(reason: "Give the pack a name.")) { try pack.checked() }
    }
}
