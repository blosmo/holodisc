import HoloDiscCore
import SwiftUI

// The parts of a burn that runs. The burn sheet and disc setup both show them, so a test burn
// looks the same as every other burn. They hold no state: each caller passes its own data.

/// Title, one line of detail and an optional button on the right.
struct BurnSessionHeader<Accessory: View>: View {
    let title: String
    let detail: String
    var help: String?
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                HStack(spacing: 5) {
                    Text(detail)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let help { HelpInfoIcon(help) }
                }
            }
            Spacer(minLength: 8)
            accessory
        }
    }
}

/// The dark chamber around the disc, with small readouts in the corners.
struct BurnChamber<Disc: View>: View {
    struct Laser {
        let text: String
        let light: Color

        init(format: DiscFormat, isVirtual: Bool, speed: String, light: Color) {
            text = "\(format.laserWavelengthNm) nm \(isVirtual ? "Dry-Run" : "Laser") · \(speed)"
            self.light = light
        }
    }

    /// Nil while the laser is off.
    var laser: Laser?
    /// The radius that the laser reached, and the outer edge.
    var radius: (now: Double, end: Double)?
    let status: String
    @ViewBuilder let disc: Disc

    var body: some View {
        ZStack {
            disc

            // Minimal corner optical readouts directly inside the dark chamber
            VStack {
                HStack(alignment: .top) {
                    if let laser {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(laser.light)
                                .frame(width: 7, height: 7)
                            Text(laser.text)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .modifier(ChamberReadout())
                    }

                    Spacer()

                    if let radius {
                        Text(String(format: "r %.1f / %.1f mm", radius.now, radius.end))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.88))
                            .modifier(ChamberReadout())
                    }
                }
                Spacer()
                HStack(alignment: .bottom) {
                    Text(status)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .contentTransition(.numericText())
                        .modifier(ChamberReadout())
                    Spacer()
                }
            }
            .padding(12)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.lineStrong.opacity(0.75), lineWidth: 0.9)
        )
    }
}

private struct ChamberReadout: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.48), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
    }
}

/// What the drive does, the bar, and the numbers below it.
struct StageProgressView<Notes: View>: View {
    let label: String
    let trailing: String
    let fraction: Double
    /// Nil when nothing is written.
    var speedMBs: Double?
    let elapsedSeconds: Double
    @ViewBuilder let notes: Notes

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(trailing)
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
            }
            ProgressView(value: fraction).tint(Theme.accent)
            HStack {
                if let speedMBs { Text(String(format: "%.1f MB/s", speedMBs)) }
                Spacer()
                Text("\(BurnETATracker.formatElapsed(elapsedSeconds)) elapsed")
            }
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            notes
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A burn that runs. The clock moves on between two reports of the drive.
struct BurnProgressView: View {
    let progress: BurnProgress
    let receivedAt: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let p = progress
            let frac = min(1, max(0, p.fraction))
            let elapsed: Double = {
                var e = p.elapsedSeconds
                if [.writing, .synchronizing, .closingTrack, .finalizing].contains(p.stage) {
                    e += max(0, context.date.timeIntervalSince(receivedAt))
                }
                return e
            }()
            StageProgressView(
                label: p.stage.title,
                trailing: BurnSheetView.etaText(p, receivedAt: receivedAt, now: context.date)
                    ?? "\(Int((frac * 100).rounded()))%",
                fraction: frac,
                speedMBs: p.stage == .writing && p.recentThroughputMBs > 0 ? p.recentThroughputMBs : p.throughputMBs,
                elapsedSeconds: elapsed
            ) {
                if let start = p.nominalStartKBs, let end = p.nominalEndKBs {
                    Text("Nominal write rates · \(start)–\(end) kB/s").font(Theme.caption)
                }
            }
        }
    }
}

struct CancelBurnButton: View {
    let isVirtual: Bool
    let isCancelling: Bool
    let action: @MainActor () -> Void

    var body: some View {
        Button(isCancelling ? "Cancelling…" : (isVirtual ? "Cancel Dry Run" : "Cancel Burn"), role: .destructive, action: action)
    }
}

extension BurnSpeed {
    /// "Max (48×)" when the drive reports its maximum for this kind of disc.
    func displayLabel(format: DiscFormat, probe: DiscProbe?) -> String {
        if self == .max, probe?.detectedDiscFormat == format, let maxX = probe?.maxWriteSpeedX { return "Max (\(maxX)×)" }
        return label
    }
}

extension Color {
    /// The light in the laser readout during a burn.
    static let laserActive = Color(red: 0.48, green: 0.56, blue: 1.0)
}
