import HoloDiscCore

/// Every sentence of the print check. The words match `printCheckCopy` and `explain` in
/// `desktop/src/lib/printCheck.ts`.
enum PrintCheckCopy {
    static let offer = "A photo of the disc shows HoloDisc what went wrong."
    static let open = "Find the cause"
    static let photoTitle = "Take a photo of the disc"
    static let photo = "Show the whole shiny side, straight on, under one lamp. Use the back camera."
    static let choose = "Choose photo"
    static let other = "Other photo"
    static let outlineTitle = "Fit the circles to the disc"
    static let outline = "Drag the circles onto the disc. The big one goes on the outer edge."
    static let outlineLabel = "Photo of the disc. Move the circles with the arrow keys."
    static let size = "Size"
    static let check = "Check my print"
    static func ask(_ agent: String) -> String { "Let \(agent) place the circles" }
    static func asking(_ agent: String) -> String { "\(agent) is looking at your photo…" }
    static func askNote(_ company: String) -> String { "This sends the photo to \(company)." }
    static let placed = "Circles placed. Adjust them if they are off."
    static let noEdge = "The agent couldn't find the edge. Fit the circles yourself."
    static let working = "Comparing your photo with the design…"
    static let workingText = "This takes about 15 seconds. The check runs on this computer."
    static let stop = "Stop"
    static let unsureTitle = "The photo doesn't show the cause"
    static let unsure = "HoloDisc won't guess. Try a sharper photo with less glare. Fit the circles closely. If it still can't tell, measure the disc again."
    static let fitAgain = "Fit the circles again"
    static let yourPhoto = "Your photo"
    static let straightened = "Your photo, straightened"
    static let yourDesign = "Your design"
    static let fix = "Fix this pack"
    static let notNow = "Not now"
    static let changed = "You changed this pack after the burn. HoloDisc will save the fix as a new pack."
    static let fixed = "Pack fixed"
    static func fixedText(_ name: String) -> String { "“\(name)” is ready for your next burn. This disc stays as it is." }
    static let notSaved = "HoloDisc couldn't save the pack. Try again."
    static let cancel = "Cancel"
    static let done = "Done"

    /// What went wrong, in words.
    static func explain(_ finding: PrintCheck.Finding, _ format: DiscProfile.Format) -> (title: String, text: String) {
        switch finding {
        case .straight: ("Your print is straight", "The photo matches your design. This pack is right.")
        case .delay(0): ("The drive delay is wrong", "This pack makes up for a delay your drive doesn't have. That swirled the picture.")
        case .delay(let blocks):
            ("Your drive answers late", "It runs \(blocks == 1 ? "one block" : "\(blocks) blocks") behind, so the picture swirled around the hub. The pack can make up for it.")
        case .twist(let degrees): ("Your print is twisted", "Changing Twist to \(degrees.formatted(.number.precision(.fractionLength(0...1))))° straightens it.")
        case .product(let name): ("This is a different disc", "Your \(discName(format)) has the track of “\(name)”, not the one in this pack.")
        }
    }

    private static func discName(_ format: DiscProfile.Format) -> String {
        switch format {
        case .cd: "CD"
        case .dvd: "DVD"
        case .bd: "Blu-ray"
        }
    }
}
