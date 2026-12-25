import Foundation
import HoloDiscCore

/// Every sentence a person reads about disc setup and disc packs. The words match
/// `setupCopy` in `desktop/src/lib/discSetup.ts`. People read "pack", never "profile".
enum DiscSetupCopy {
    // First launch
    static let welcomeTitle = "Welcome to HoloDisc"
    static let welcome = "Design a picture, then burn it onto a disc. HoloDisc helps you set up your discs when you burn."
    static let startDesigning = "Start designing"
    static let setUpMyDiscs = "Set up my discs"

    // The one setup screen
    static func title(_ state: DiscSetupState) -> String {
        switch state {
        case .noDrive: "Connect your disc burner"
        case .checking: "Checking the disc…"
        case .empty, .other: "Put in a blank disc"
        case .blank: "Burn a test disc"
        case .finished: "Measure this disc"
        case .list: "Choose your disc"
        case .problem: "HoloDisc can't use this disc"
        }
    }
    /// A problem has its own reason instead.
    static func text(_ state: DiscSetupState, _ format: DiscProfile.Format = .cd) -> String {
        switch state {
        case .noDrive: "HoloDisc finds it on its own."
        case .checking: "This takes a few seconds."
        case .empty: "Use one from the pack you want to print on."
        case .blank: "It shows HoloDisc how this pack is made, so your pictures come out straight. You do this once per pack. \(burnTime(format))"
        case .finished: "Use a full disc from the pack you want to print on. This takes 2 to 3 minutes and changes nothing on it."
        case .list: "HoloDisc can't measure this type of disc yet, so pick yours from the list."
        case .other: "Use a CD-R, DVD-R, DVD+R or BD-R. This disc is another type."
        case .problem: ""
        }
    }
    /// How long the test burn and the measurement take together.
    private static func burnTime(_ format: DiscProfile.Format) -> String {
        switch format {
        case .cd: "It takes about 10 minutes."
        case .dvd: "It takes about 15 minutes."
        case .bd: "It takes about 30 minutes."
        }
    }
    static let burnTest = "Burn test disc"
    static let measure = "Measure"
    static let checkAgain = "Check again"
    static let noSpareDisc = "No spare disc? Choose from the list"
    static let drive = "Drive"
    static func updates(_ name: String) -> String { "This updates “\(name)”." }

    // Product list
    static let listTitle = "Choose from the list"
    static let list = "Pick the exact same product. The code near the center hole tells you which one you have."
    static let search = "Brand or code"
    static let discType = "Disc type"
    static let allTypes = "All"
    static func type(_ format: DiscProfile.Format) -> String {
        switch format {
        case .cd: "CD"
        case .dvd: "DVD"
        case .bd: "Blu-ray"
        }
    }
    static let sameCode = "same maker's code as your disc"
    static let noMatch = "No match. Burn a test disc instead."

    // Burn and measure
    static let burning = "Burning the test disc"
    static let measuring = "Measuring the disc"
    static let keep = "Leave the drive connected. Leave the disc in."
    static let stop = "Stop"
    static let stopping = "Stopping…"
    static let reloadTitle = "Load the disc again"
    static let reload = "Open the tray, close it again, then measure. The drive needs to see the finished disc."
    static let openTray = "Open tray"

    // Look
    static let lookTitle = "Look at the disc"
    static let look = "Tilt the disc under one lamp. Do you see four bright rings?"
    static let ringsFaint = "No, or very faint"
    static let ringsSeen = "Yes, four rings"
    static let faintTitle = "Try another brand"
    static let faint = "HoloDisc measured this pack, but its discs don't show a clear picture in this drive. Try another brand."

    // Ready
    static func ready(_ format: DiscProfile.Format) -> String {
        switch format {
        case .cd: "Your CDs are ready"
        case .dvd: "Your DVDs are ready"
        case .bd: "Your Blu-rays are ready"
        }
    }
    static func saved(_ name: String) -> String { "HoloDisc saved this pack as “\(name)” and uses it when you burn." }

    // Problems
    static let problemTitle = "Setup didn't finish"
    static let cannotMeasure = "This drive couldn't measure the disc. Choose the product from the list."
    static let tooSlow = "This drive couldn't read the disc fast enough to measure it. Choose the product from the list."
    static let logHint = "Send us the timing log so we can find out why."
    static let saveLog = "Save timing log"
    static let tooShort = "This disc is only partly filled, so HoloDisc can't measure it. Use a full disc from the same pack, or put in a blank one to burn a test disc."
    static let burnStopped = "The burn stopped. This disc can't be used again."
    static let quitTitle = "HoloDisc is setting up a disc."
    static let quit = "Stop disc setup before you quit."

    // Shared buttons
    static let back = "Back"
    static let cancel = "Cancel"
    static let done = "Done"

    // Settings
    static let packs = "Disc packs"
    static let noPacks = "Set up a pack of discs once. HoloDisc remembers it."
    static let setUpPack = "Set up a pack"
    static let importPack = "Import…"
    static let exportPack = "Export…"
    static let measuredAndSeen = "Measured and seen"
    static let measured = "Measured"
    static let fromList = "From the list"
    static let name = "Name"
    static let adjust = "Adjust"
    static let twist = "Twist"
    static let twistHelp = "Straight lines still curve? Move Twist a few degrees and burn again."
    static let readAhead = "Drive delay"
    static func readAhead(_ blocks: Int) -> String {
        switch blocks {
        case 0: "Normal"
        case 1: "1 block"
        default: "\(blocks) blocks"
        }
    }
    static let readAheadHelp = "Is the whole picture swirled around the hub? Choose 1 block and burn again."
    static let plainRing = "Prevent disconnects"
    static let plainRingHelp = "Leaves a thin plain ring in the picture. Some CD drives disconnect without it."
    static let innerEdge = "Inner edge (mm)"
    static let outerEdge = "Outer edge (mm)"
    static func code(_ code: String) -> String { "Code \(code)" }
    static func source(_ pack: DiscProfile) -> String {
        guard pack.source == .measured else { return pack.pickedProduct.map { "\(fromList): \($0.name)" } ?? fromList }
        let date = pack.measuredAt.flatMap { try? Date($0, strategy: .iso8601) }
        return "Measured in \(pack.drive ?? "your drive")" + (date.map { " on \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")
    }
    static let saveChanges = "Save changes"
    static let measureAgain = "Measure again"
    static let delete = "Delete"
    static func deleteTitle(_ name: String) -> String { "Delete “\(name)”?" }
    static let deleteHelp = "You can't undo this. Export the pack first if you want to keep it."

    // Burn sheet
    static let setUpFirst = "Set up this pack first"
    static let setUpFirstText = "Without it, your picture can come out twisted."
    static let setUp = "Set up"
    static let pack = "Disc pack"
    static let change = "Change"
    static let none = "None"
    static let setUpPackMenu = "Set up a pack…"
    static let withoutPack = "Without a pack, your picture can come out twisted."
    static let otherDisc = "The pack you used last is a different disc. Pick the one that matches."
    static let packSetsTrack = "The disc pack sets the track. To change Twist, open Settings → Disc packs → Adjust."

    // A Blu-ray without a built-in track
    static let unknownDisc = "HoloDisc doesn't know this disc. Set up a pack so it can measure one."
    static let unknownDiscBurn = "HoloDisc doesn't know this disc. Without a pack, your picture will probably come out as thin rings."
    static let unknownDiscQueue = "HoloDisc doesn't know this disc. Set up a pack, or choose Print Next again to burn anyway."
    static let burnAnyway = "Burn anyway"
    static let queueAnyway = "Add anyway"

    static let parallels = "Parallels Desktop is open. Quit it before you burn. It can take over the drive."
}
