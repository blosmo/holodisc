import CoreGraphics
import Foundation

// MARK: - Physical Units & Print Constants

/// Exact physical conversion factors for 1:1 optical disc print & direct-to-disc export.
public enum ZoetropeUnits {
    /// PostScript / PDF points per millimetre (`72 pt / 25.4 mm`).
    public static let pointsPerMillimeter: Double = 72.0 / 25.4
    /// Standard direct-to-disc inkjet tray resolution (Canon / Epson CD/BD print trays).
    public static let directDiscDPI: Double = 600.0
    /// Standard 120 mm optical disc outer diameter in millimetres.
    public static let discOuterDiameterMm: Double = 120.0
    /// Standard 120 mm optical disc outer radius in millimetres.
    public static let discOuterRadiusMm: Double = 60.0
    /// Standard optical disc center spindle hole diameter in millimetres.
    public static let spindleHoleDiameterMm: Double = 15.0
    /// Standard optical disc center spindle hole radius in millimetres.
    public static let spindleHoleRadiusMm: Double = 7.5
    /// Exact pixel size of a 120 mm disc rendered at 600 DPI (`round(120 / 25.4 * 600) == 2835`).
    public static let directDiscPixelSize: Int = Int((discOuterDiameterMm / 25.4 * directDiscDPI).rounded())
    /// Physical calibration ruler length printed on 1:1 PDF sheets (mm).
    public static let calibrationRulerLengthMm: Double = 50.0
    /// Default diametral ink bleed expansion (1.0 mm diameter = 0.5 mm radial on inner & outer cut edges).
    public static let defaultBleedDiameterMm: Double = 1.0

    @inline(__always)
    public static func points(fromMillimeters mm: Double) -> CGFloat {
        CGFloat(mm * pointsPerMillimeter)
    }

    @inline(__always)
    public static func millimeters(fromPoints pt: Double) -> Double {
        pt / pointsPerMillimeter
    }

    @inline(__always)
    public static func pixels(fromMillimeters mm: Double, dpi: Double = directDiscDPI) -> Double {
        mm / 25.4 * dpi
    }
}

// MARK: - Disc Stock Geometry

/// Printable top-surface disc geometry presets (all diameters in millimetres).
public enum ZoetropeDiscStock: Sendable, Hashable, Codable, Identifiable {
    /// Verbatim wide inkjet-printable BD-R (`VBR130RP50SD1-B`): 22.0–118.0 mm printable annulus.
    case verbatimWidePrintable
    /// Standard hub printable optical disc: 40.0–118.0 mm printable annulus.
    case standardPrintable
    /// Full-face printable adhesive sticker sheet: 15.0–118.0 mm printable (14.0–119.0 mm with 1.0 mm bleed).
    case fullFaceSticker
    /// User-defined printable annulus safely clamped within `[15.0, 119.0]` mm.
    case custom(innerDiameterMm: Double, outerDiameterMm: Double)

    /// Standard built-in stocks shown in the picker.
    public static let presets: [ZoetropeDiscStock] = [
        .verbatimWidePrintable,
        .standardPrintable,
        .fullFaceSticker,
    ]

    public var id: String {
        switch self {
        case .verbatimWidePrintable: "verbatimWidePrintable"
        case .standardPrintable: "standardPrintable"
        case .fullFaceSticker: "fullFaceSticker"
        case .custom(let inner, let outer):
            String(format: "custom-%.2f-%.2f", inner, outer)
        }
    }

    public var label: String {
        switch self {
        case .verbatimWidePrintable: "Verbatim Wide (22–118 mm)"
        case .standardPrintable: "Standard Printable (40–118 mm)"
        case .fullFaceSticker: "Full-Face Sticker (15–118 mm)"
        case .custom: "Custom"
        }
    }

    public var shortLabel: String {
        switch self {
        case .verbatimWidePrintable: "Verbatim 22–118"
        case .standardPrintable: "Standard 40–118"
        case .fullFaceSticker: "Sticker 15–118"
        case .custom:
            String(format: "Custom %.0f–%.0f", printableInnerDiameterMm, printableOuterDiameterMm)
        }
    }

    public var subtitle: String {
        switch self {
        case .verbatimWidePrintable: "Verbatim VBR130RP50SD1-B hub-printable BD-R (120 mm disc, 15 mm hole)"
        case .standardPrintable: "Standard 40–118 mm white inkjet-printable ring"
        case .fullFaceSticker: "15–118 mm full-face sticker (14–119 mm with 1 mm bleed for craft cutting)"
        case .custom:
            String(format: "Custom %.1f–%.1f mm printable ring (clamped to 15–119 mm)",
                   printableInnerDiameterMm, printableOuterDiameterMm)
        }
    }

    /// Physical disc outer diameter (120.0 mm).
    public var outerDiscDiameterMm: Double { ZoetropeUnits.discOuterDiameterMm }
    /// Physical center spindle hole diameter (15.0 mm).
    public var spindleHoleDiameterMm: Double { ZoetropeUnits.spindleHoleDiameterMm }

    /// Safely clamped printable `(innerDiameterMm, outerDiameterMm)` in `[15.0, 119.0]`.
    public var clampedPrintableDiametersMm: (inner: Double, outer: Double) {
        switch self {
        case .verbatimWidePrintable:
            return (22.0, 118.0)
        case .standardPrintable:
            return (40.0, 118.0)
        case .fullFaceSticker:
            return (15.0, 118.0)
        case .custom(let rawInner, let rawOuter):
            let finiteInner = rawInner.isFinite ? rawInner : 22.0
            let finiteOuter = rawOuter.isFinite ? rawOuter : 118.0
            let a = min(119.0, max(15.0, finiteInner))
            let b = min(119.0, max(15.0, finiteOuter))
            var lo = min(a, b)
            var hi = max(a, b)
            // Maintain at least a 4 mm diameter printable band inside [15, 119].
            if hi - lo < 4.0 {
                if hi + (4.0 - (hi - lo)) <= 119.0 {
                    hi = lo + 4.0
                } else {
                    hi = 119.0
                    lo = 115.0
                }
            }
            return (lo, hi)
        }
    }

    public var printableInnerDiameterMm: Double { clampedPrintableDiametersMm.inner }
    public var printableOuterDiameterMm: Double { clampedPrintableDiametersMm.outer }
    public var printableInnerRadiusMm: Double { printableInnerDiameterMm * 0.5 }
    public var printableOuterRadiusMm: Double { printableOuterDiameterMm * 0.5 }

    /// Radial width of the printable annulus (mm).
    public var printableRadialWidthMm: Double {
        max(0.0, printableOuterRadiusMm - printableInnerRadiusMm)
    }

    /// Effective inner ink diameter (mm) when optional 1.0 mm bleed is enabled.
    /// For `.fullFaceSticker` (15–118 mm), bleed expands to `14.0–119.0 mm`.
    public func inkInnerDiameterMm(includeBleed: Bool, bleedDiameterMm: Double = ZoetropeUnits.defaultBleedDiameterMm) -> Double {
        let base = printableInnerDiameterMm
        guard includeBleed else { return base }
        let b = max(0.0, bleedDiameterMm)
        return max(12.0, base - b)
    }

    /// Effective outer ink diameter (mm) when optional 1.0 mm bleed is enabled.
    /// For `.fullFaceSticker` (15–118 mm), bleed expands to `14.0–119.0 mm`.
    public func inkOuterDiameterMm(includeBleed: Bool, bleedDiameterMm: Double = ZoetropeUnits.defaultBleedDiameterMm) -> Double {
        let base = printableOuterDiameterMm
        guard includeBleed else { return base }
        let b = max(0.0, bleedDiameterMm)
        return min(outerDiscDiameterMm, base + b)
    }

    public func inkInnerRadiusMm(includeBleed: Bool, bleedDiameterMm: Double = ZoetropeUnits.defaultBleedDiameterMm) -> Double {
        inkInnerDiameterMm(includeBleed: includeBleed, bleedDiameterMm: bleedDiameterMm) * 0.5
    }

    public func inkOuterRadiusMm(includeBleed: Bool, bleedDiameterMm: Double = ZoetropeUnits.defaultBleedDiameterMm) -> Double {
        inkOuterDiameterMm(includeBleed: includeBleed, bleedDiameterMm: bleedDiameterMm) * 0.5
    }
}

// MARK: - Spin Optics & Timing

/// Physical rotation direction of the disc when viewed from above the top label side.
public enum ZoetropeSpinDirection: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// Clockwise viewed from top (default for standard turntables & top-down viewers).
    case clockwise
    /// Counter-clockwise viewed from top.
    case counterClockwise

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .clockwise: "Clockwise (CW)"
        case .counterClockwise: "Counter-Clockwise (CCW)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .clockwise: "CW"
        case .counterClockwise: "CCW"
        }
    }

    public var symbol: String {
        switch self {
        case .clockwise: "arrow.clockwise"
        case .counterClockwise: "arrow.counterclockwise"
        }
    }

    public var toggled: ZoetropeSpinDirection {
        self == .clockwise ? .counterClockwise : .clockwise
    }
}

/// Stationary in-place strobe lock vs. phenakistoscope apparent rotation/precession.
public enum ZoetropeMotionMode: Sendable, Hashable, Codable {
    /// Exact harmonic lock (`N * rpm / 60 == fps`): each strobe/camera snap shows the next frame in place.
    case inPlace
    /// Phenakistoscope drift (`N ± stepOffset` slots relative to lock) causing apparent precession around the rim.
    case drifting(stepOffset: Int)

    public var isInPlace: Bool {
        if case .inPlace = self { return true }
        return false
    }

    public var stepOffset: Int {
        switch self {
        case .inPlace: 0
        case .drifting(let offset): min(4, max(-4, offset))
        }
    }

    public var label: String {
        switch self {
        case .inPlace:
            return "In Place (Locked)"
        case .drifting(let offset):
            let clamped = min(4, max(-4, offset))
            let sign = clamped > 0 ? "+\(clamped)" : "\(clamped)"
            return "Drift (\(sign) slot)"
        }
    }
}

/// Curated turntable & optical-drive RPM presets.
public struct ZoetropeRPMPreset: Sendable, Hashable, Identifiable {
    public let id: String
    public let rpm: Double
    public let label: String
    public let detail: String
    public let suggestedFPS: Double
    public let suggestedFrames: Int

    public init(id: String, rpm: Double, label: String, detail: String, suggestedFPS: Double, suggestedFrames: Int) {
        self.id = id
        self.rpm = rpm
        self.label = label
        self.detail = detail
        self.suggestedFPS = suggestedFPS
        self.suggestedFrames = suggestedFrames
    }

    public static let all: [ZoetropeRPMPreset] = [
        .init(id: "33.33", rpm: 33.33, label: "33⅓", detail: "Turntable LP", suggestedFPS: 30, suggestedFrames: 27),
        .init(id: "45", rpm: 45, label: "45", detail: "Turntable 45", suggestedFPS: 30, suggestedFrames: 40),
        .init(id: "78", rpm: 78, label: "78", detail: "Shellac 78", suggestedFPS: 30, suggestedFrames: 23),
        .init(id: "100", rpm: 100, label: "100", detail: "30fps · 18f", suggestedFPS: 30, suggestedFrames: 18),
        .init(id: "120", rpm: 120, label: "120", detail: "30fps · 15f", suggestedFPS: 30, suggestedFrames: 15),
        .init(id: "150", rpm: 150, label: "150", detail: "30fps · 12f", suggestedFPS: 30, suggestedFrames: 12),
        .init(id: "200", rpm: 200, label: "200", detail: "60fps · 18f · ~1× CD", suggestedFPS: 60, suggestedFrames: 18),
        .init(id: "300", rpm: 300, label: "300", detail: "60fps · 12f · ~1× BD outer", suggestedFPS: 60, suggestedFrames: 12),
        .init(id: "450", rpm: 450, label: "450", detail: "60fps · 8f · ~1× BD inner", suggestedFPS: 60, suggestedFrames: 8),
        .init(id: "600", rpm: 600, label: "600", detail: "120fps · 12f", suggestedFPS: 120, suggestedFrames: 12),
    ]
}

/// Pure spinning-disc zoetrope / phenakistoscope physics & strobe synchronization math.
public enum ZoetropeTiming {
    public static let frameCountRange: ClosedRange<Int> = 4...48
    public static let rpmRange: ClosedRange<Double> = 15.0...1200.0
    public static let fpsPresets: [Double] = [24, 30, 60, 120, 240]

    /// Standard photographic shutter speed denominators used for motion-blur recommendations.
    public static let standardShutterDenominators: [Int] = [
        60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
    ]

    /// Revolutions per second (`rpm / 60.0`).
    @inline(__always)
    public static func rotationsPerSecond(rpm: Double) -> Double {
        max(0.0, rpm) / 60.0
    }

    /// Exact strobe / camera frequency (Hz) for 1-slot-per-flash lock (`N * rpm / 60`).
    @inline(__always)
    public static func syncStrobeHz(rpm: Double, frameCount: Int) -> Double {
        Double(max(1, frameCount)) * rotationsPerSecond(rpm: rpm)
    }

    /// Recommended animation frame count in `4...48` for `(rpm, targetFPS)`.
    /// Prefers exact integer ratios; when the 1:1 count exceeds 48 (e.g. 33.33 RPM at 30 fps),
    /// chooses the cleanest integer sub-harmonic divisor in `4...48`.
    public static func recommendedFrameCount(
        rpm: Double,
        targetFPS: Double,
        motionMode: ZoetropeMotionMode = .inPlace
    ) -> Int {
        let safeRPM = max(1e-6, rpm)
        let safeFPS = max(1e-6, targetFPS)
        let ideal = safeFPS * 60.0 / safeRPM

        let base: Int
        if ideal >= Double(frameCountRange.lowerBound) - 0.5 && ideal <= Double(frameCountRange.upperBound) + 0.5 {
            base = clampFrameCount(Int(ideal.rounded()))
        } else if ideal > Double(frameCountRange.upperBound) {
            // Find integer divisor d >= 2 placing ideal / d inside [4, 48] with smallest rounding error.
            var bestN = frameCountRange.upperBound
            var bestErr = Double.infinity
            let maxD = max(2, Int((ideal / Double(frameCountRange.lowerBound)).rounded(.up)))
            for d in 2...maxD {
                let candidate = ideal / Double(d)
                guard candidate >= Double(frameCountRange.lowerBound) - 1e-6,
                      candidate <= Double(frameCountRange.upperBound) + 1e-6 else { continue }
                let rounded = clampFrameCount(Int(candidate.rounded()))
                let err = abs(candidate - Double(rounded)) / max(1.0, candidate)
                if err < bestErr - 1e-6 || (abs(err - bestErr) <= 1e-6 && rounded > bestN) {
                    bestErr = err
                    bestN = rounded
                }
                if err < 1e-4 { break }
            }
            base = bestN
        } else {
            // ideal < 4: pick smallest harmonic multiple m >= 2 inside [4, 48] with tightest integer match.
            var bestN = frameCountRange.lowerBound
            var bestErr = Double.infinity
            let maxM = max(2, Int((Double(frameCountRange.upperBound) / max(ideal, 0.25)).rounded(.down)))
            for m in 2...min(maxM, 12) {
                let candidate = ideal * Double(m)
                guard candidate >= Double(frameCountRange.lowerBound) - 1e-6,
                      candidate <= Double(frameCountRange.upperBound) + 1e-6 else { continue }
                let rounded = clampFrameCount(Int(candidate.rounded()))
                let err = abs(candidate - Double(rounded)) / max(1.0, candidate)
                if err < bestErr - 1e-6 {
                    bestErr = err
                    bestN = rounded
                }
                if err < 1e-4 { break }
            }
            base = bestN
        }

        let offset = motionMode.stepOffset
        return clampFrameCount(base + offset)
    }

    /// Exact RPM where `frameCount * rpm / 60 == targetFPS / harmonicDivisor`.
    /// When `motionMode` is `.drifting(stepOffset:)`, tunes RPM to lock `frameCount - stepOffset`
    /// so the `frameCount`-slot artwork precesses by `stepOffset` slots per cycle.
    public static func recommendedRPM(
        frameCount: Int,
        targetFPS: Double,
        harmonicDivisor: Int = 1,
        motionMode: ZoetropeMotionMode = .inPlace
    ) -> Double {
        let effectiveSlots = max(1, frameCount - motionMode.stepOffset)
        let divisor = max(1, harmonicDivisor)
        return (max(1e-6, targetFPS) * 60.0) / Double(effectiveSlots * divisor)
    }

    /// Fundamental (`1×`) and sub-harmonic (`1/2×`, `1/3×`, `1/4×`) exact lock RPMs in usable range.
    public static func harmonicRPMOptions(frameCount: Int, targetFPS: Double) -> [(divisor: Int, rpm: Double)] {
        (1...4).compactMap { divisor in
            let rpm = recommendedRPM(frameCount: frameCount, targetFPS: targetFPS, harmonicDivisor: divisor)
            guard rpmRange.contains(rpm) else { return nil }
            return (divisor, rpm)
        }
    }

    /// Angular spacing between adjacent frames on the disc in degrees (`360 / N`).
    @inline(__always)
    public static func slotAngleDegrees(frameCount: Int) -> Double {
        360.0 / Double(max(1, frameCount))
    }

    /// Number of frame slots the disc physically advances during one strobe/camera interval (`1 / fps`).
    @inline(__always)
    public static func slotsPerStrobeStep(rpm: Double, frameCount: Int, fps: Double) -> Double {
        syncStrobeHz(rpm: rpm, frameCount: frameCount) / max(1e-6, fps)
    }

    /// Signed angular drift (degrees) of the nearest frame relative to the viewing gate after each
    /// `1 / fps` strobe interval. Returns `0.0` when harmonically locked; positive means the disc
    /// overshoots in its spin direction, negative means it lags behind.
    public static func angularDriftDegPerStep(rpm: Double, frameCount: Int, fps: Double) -> Double {
        let n = max(1, frameCount)
        let safeFPS = max(1e-6, fps)
        let stepAngleDeg = 6.0 * max(0.0, rpm) / safeFPS
        let slotDeg = 360.0 / Double(n)
        let slotsPerStep = stepAngleDeg / slotDeg
        let nearestWholeSlots = slotsPerStep.rounded()
        let drift = stepAngleDeg - nearestWholeSlots * slotDeg
        return abs(drift) < 1e-9 ? 0.0 : drift
    }

    /// Recommended maximum camera exposure / strobe flash pulse width (seconds) to suppress
    /// tangential motion blur at the outer rim: `1 / max(1, 8 * syncStrobeHz)`.
    public static func recommendedMaxExposureSeconds(rpm: Double, frameCount: Int) -> Double {
        1.0 / max(1.0, 8.0 * syncStrobeHz(rpm: rpm, frameCount: frameCount))
    }

    /// Standard shutter speed denominator (`1/X s`) fast enough to meet `maxExposureSeconds`.
    public static func recommendedShutterDenominator(rpm: Double, frameCount: Int) -> Int {
        let maxExp = recommendedMaxExposureSeconds(rpm: rpm, frameCount: frameCount)
        let minDenom = Int((1.0 / max(1e-9, maxExp)).rounded(.up))
        if let standard = standardShutterDenominators.first(where: { $0 >= minDenom }) {
            return standard
        }
        return max(60, ((minDenom + 999) / 1000) * 1000)
    }

    /// Human-readable shutter speed label (e.g. `"1/500 s"`, `"1/1000 s"`, `"1/2000 s"`, `"1/4000 s"`).
    public static func formattedShutterSpeed(rpm: Double, frameCount: Int) -> String {
        "1/\(recommendedShutterDenominator(rpm: rpm, frameCount: frameCount)) s"
    }

    /// Tangential linear velocity (m/s) at the given radius (`mm`) while spinning at `rpm`.
    public static func rimTangentialSpeedMetersPerSecond(rpm: Double, outerRadiusMm: Double) -> Double {
        let radiusMeters = max(0.0, outerRadiusMm) / 1000.0
        return 2.0 * .pi * radiusMeters * rotationsPerSecond(rpm: rpm)
    }

    /// Placed angular bearing (radians, clockwise-positive from 12 o'clock) of sequential frame `index`.
    ///
    /// Critical physical invariant:
    /// - When the disc spins **clockwise** (viewed from top), sequential frames `0, 1, ..., N-1`
    ///   must be laid out **counter-clockwise** (`-Double(index) * 2π / Double(N)`) so that
    ///   frame `k+1` (sitting CCW of 12 o'clock) rotates clockwise INTO the 12 o'clock viewing window after frame `k`.
    /// - When the disc spins **counter-clockwise**, sequential frames must be laid out
    ///   **clockwise** (`+Double(index) * 2π / Double(N)`).
    public static func frameAngleRadians(
        index: Int,
        frameCount: Int,
        spinDirection: ZoetropeSpinDirection
    ) -> Double {
        let step = 2.0 * .pi / Double(max(1, frameCount))
        switch spinDirection {
        case .clockwise:
            return index == 0 ? 0.0 : -Double(index) * step
        case .counterClockwise:
            return Double(index) * step
        }
    }

    /// Cumulative clockwise-positive disc rotation angle (radians) after `seconds` at `rpm`.
    public static func discRotationRadians(
        atTime seconds: Double,
        rpm: Double,
        spinDirection: ZoetropeSpinDirection
    ) -> Double {
        let delta = 2.0 * .pi * rotationsPerSecond(rpm: rpm) * seconds
        switch spinDirection {
        case .clockwise:
            return delta
        case .counterClockwise:
            return -delta
        }
    }

    /// Effective clockwise-positive bearing (radians from 12 o'clock) of frame `index` at time `seconds`.
    /// At exact strobe instant `t_k = Double(k) / syncStrobeHz`, frame `k` lands at `0.0` (mod `2π`),
    /// i.e. dead-center at the 12 o'clock viewing gate for both CW and CCW spin!
    public static func frameWorldBearingRadians(
        index: Int,
        frameCount: Int,
        spinDirection: ZoetropeSpinDirection,
        atTime seconds: Double,
        rpm: Double
    ) -> Double {
        let raw = frameAngleRadians(index: index, frameCount: frameCount, spinDirection: spinDirection)
            + discRotationRadians(atTime: seconds, rpm: rpm, spinDirection: spinDirection)
        return wrapRadiansCentered(raw)
    }

    /// Frame index currently closest to the 12 o'clock viewing gate at elapsed time `seconds`.
    public static func activeFrameIndexAtViewingGate(
        atTime seconds: Double,
        rpm: Double,
        frameCount: Int,
        spinDirection: ZoetropeSpinDirection
    ) -> Int {
        let n = max(1, frameCount)
        let rot = discRotationRadians(atTime: seconds, rpm: rpm, spinDirection: spinDirection)
        let step = 2.0 * .pi / Double(n)
        // Bearing_k + rot == 0  =>  CW: -k*step + rot == 0 => k = rot/step; CCW: +k*step + rot == 0 => k = -rot/step.
        let rawIdx = (spinDirection == .clockwise ? rot / step : -rot / step).rounded()
        var mod = Int(rawIdx) % n
        if mod < 0 { mod += n }
        return mod
    }

    /// Discrete strobe-locked sample time (`floor(elapsed * fps) / fps`) for live camera/strobe preview.
    public static func strobeSampleTime(elapsedSeconds: Double, targetFPS: Double) -> Double {
        let fps = max(1.0, targetFPS)
        let step = floor(max(0.0, elapsedSeconds) * fps)
        return step / fps
    }

    /// Wrap angle to `(-π, π]`.
    public static func wrapRadiansCentered(_ rad: Double) -> Double {
        let twoPi = 2.0 * .pi
        var a = rad.truncatingRemainder(dividingBy: twoPi)
        if a > .pi { a -= twoPi }
        if a <= -.pi { a += twoPi }
        return abs(a) < 1e-12 ? 0.0 : a
    }

    @inline(__always)
    public static func clampFrameCount(_ count: Int) -> Int {
        min(frameCountRange.upperBound, max(frameCountRange.lowerBound, count))
    }
}

// MARK: - Art Sources, Palettes & Print Layouts

/// Built-in procedural & 3D mesh zoetrope artwork generators.
public enum ZoetropeArtPreset: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case cosmicOrbit
    case sacredMandala
    case sculpted3DSpin
    case wavePulse

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .cosmicOrbit: "Cosmic Orbit"
        case .sacredMandala: "Sacred Mandala"
        case .sculpted3DSpin: "3D Sculpted Spin"
        case .wavePulse: "Wave Pulse"
        }
    }

    public var symbol: String {
        switch self {
        case .cosmicOrbit: "sparkles"
        case .sacredMandala: "snowflake"
        case .sculpted3DSpin: "cube.transparent"
        case .wavePulse: "waveform.path.ecg"
        }
    }

    public var subtitle: String {
        switch self {
        case .cosmicOrbit: "Counter-rotating crescents, twin stars & pulsing orbital halos"
        case .sacredMandala: "Blooming geometric kaleidoscope across outer & middle tracks"
        case .sculpted3DSpin: "Lit faceted 3D HoloDisc ParametricShape rotating cleanly in place"
        case .wavePulse: "Radial harmonic equalizer bars & orbiting lissajous sparks"
        }
    }
}

/// Primary artwork feed for the zoetrope decal.
public enum ZoetropeSourceKind: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case preset
    case activeProject
    case importedSequence

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .preset: "Presets"
        case .activeProject: "Current Project"
        case .importedSequence: "GIF / Sequence"
        }
    }

    public var symbol: String {
        switch self {
        case .preset: "wand.and.stars"
        case .activeProject: "opticaldisc"
        case .importedSequence: "photo.stack"
        }
    }
}

/// Orientation of frame artwork relative to the disc center.
public enum ZoetropeFrameOrientation: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// Top of each frame points radially outward toward the disc rim (reads upright at 12 o'clock).
    case radialOutward
    /// Top of each frame points radially inward toward the hub (reads upright at 6 o'clock).
    case uprightInward

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .radialOutward: "Radial Outward (12h)"
        case .uprightInward: "Inward (6h)"
        }
    }
}

/// Print-calibrated color themes tailored for matte inkjet BD-Rs & glossy sticker sheets.
public enum ZoetropePrintPalette: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case obsidianGold
    case holographicPrism
    case highContrastInk
    case neonCyber
    case inkSaverMinimal

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .obsidianGold: "Obsidian Gold"
        case .holographicPrism: "Holographic Prism"
        case .highContrastInk: "High-Contrast Ink"
        case .neonCyber: "Neon Cyber"
        case .inkSaverMinimal: "Ink-Saver Minimal"
        }
    }

    public var subtitle: String {
        switch self {
        case .obsidianGold: "Deep obsidian ground with warm gold & ivory accents"
        case .holographicPrism: "Spectral cyan-magenta-gold rainbow cycling on dark ground"
        case .highContrastInk: "Ultra-crisp monochrome + vermilion accents for fast cameras"
        case .neonCyber: "Midnight navy with electric cyan, hot pink & lime accents"
        case .inkSaverMinimal: "White paper ground + crisp dark ink — zero inkjet soaking"
        }
    }

    public var isLightBackground: Bool { self == .inkSaverMinimal }
}

/// Standard 1:1 physical print paper sheets.
public enum ZoetropePaperSize: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case usLetter
    case a4

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .usLetter: "US Letter"
        case .a4: "A4"
        }
    }

    /// Physical sheet size in millimetres.
    public var sizeMillimeters: CGSize {
        switch self {
        case .usLetter: CGSize(width: 215.9, height: 279.4)
        case .a4: CGSize(width: 210.0, height: 297.0)
        }
    }

    /// Exact PDF media box size in points (`72 pt / 25.4 mm`: US Letter `612×792 pt`, A4 `595.28×841.89 pt`).
    public var sizePoints: CGSize {
        switch self {
        case .usLetter:
            return CGSize(width: 612.0, height: 792.0)
        case .a4:
            return CGSize(
                width: ZoetropeUnits.points(fromMillimeters: 210.0),
                height: ZoetropeUnits.points(fromMillimeters: 297.0)
            )
        }
    }
}

/// Number of 1:1 discs placed on one printed sheet.
public enum ZoetropeSheetLayout: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    case oneUp
    case twoUp

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .oneUp: "1-Up Centered"
        case .twoUp: "2-Up Stacked"
        }
    }

    public var discCount: Int { self == .twoUp ? 2 : 1 }
}

// MARK: - Radial Track Allocation

/// Non-overlapping concentric radial tracks (all radii in millimetres) computed from stock & ring options.
public struct ZoetropeTrackBands: Sendable, Hashable {
    public let printableInnerMm: Double
    public let printableOuterMm: Double
    public let strobeRimMm: ClosedRange<Double>?
    public let outerTrackMm: ClosedRange<Double>
    public let middleTrackMm: ClosedRange<Double>?
    public let hubBadgeMm: ClosedRange<Double>?

    public static func compute(
        stock: ZoetropeDiscStock,
        includeOuterStrobeRim: Bool,
        includeMiddleRing: Bool,
        includeHubBadge: Bool
    ) -> ZoetropeTrackBands {
        let rIn = stock.printableInnerRadiusMm
        let rOut = stock.printableOuterRadiusMm
        let totalWidth = max(2.0, rOut - rIn)

        var workOuter = rOut - min(0.4, totalWidth * 0.04)
        var workInner = rIn + min(0.4, totalWidth * 0.04)

        let strobeRim: ClosedRange<Double>?
        if includeOuterStrobeRim && totalWidth >= 14.0 {
            let rimWidth = min(3.0, max(2.0, totalWidth * 0.062))
            let lo = workOuter - rimWidth
            strobeRim = lo...workOuter
            workOuter = lo - 0.8
        } else {
            strobeRim = nil
        }

        let hubBadge: ClosedRange<Double>?
        if includeHubBadge && (workOuter - workInner) >= 14.0 {
            let hubWidth = min(6.2, max(4.2, totalWidth * 0.13))
            let hi = workInner + hubWidth
            hubBadge = workInner...hi
            workInner = hi + 0.8
        } else {
            hubBadge = nil
        }

        let remaining = max(2.0, workOuter - workInner)
        let middleTrack: ClosedRange<Double>?
        let outerTrack: ClosedRange<Double>
        if includeMiddleRing && remaining >= 19.0 {
            let gap = 1.0
            let midWidth = (remaining - gap) * 0.35
            let midHi = workInner + midWidth
            middleTrack = workInner...midHi
            outerTrack = (midHi + gap)...workOuter
        } else {
            middleTrack = nil
            outerTrack = workInner...workOuter
        }

        return ZoetropeTrackBands(
            printableInnerMm: rIn,
            printableOuterMm: rOut,
            strobeRimMm: strobeRim,
            outerTrackMm: outerTrack,
            middleTrackMm: middleTrack,
            hubBadgeMm: hubBadge
        )
    }
}

// MARK: - Complete Decal Configuration & Validation

public struct ZoetropeDecalConfig: Sendable, Hashable, Codable {
    public var title: String = "HOLODISC"
    public var stock: ZoetropeDiscStock = .verbatimWidePrintable
    public var spinDirection: ZoetropeSpinDirection = .clockwise
    public var motionMode: ZoetropeMotionMode = .inPlace

    /// Spin speed in revolutions per minute (default `150 RPM` = exact 30 fps · 12 frames).
    public var rpm: Double = 150.0
    /// Target camera or strobe light frequency in Hz / FPS (default `30 fps`).
    public var targetFPS: Double = 30.0
    /// Number of sequential animation frames arranged around the disc (`4...48`).
    public var frameCount: Int = 12

    /// Source artwork selection.
    public var sourceKind: ZoetropeSourceKind = .preset
    public var artPreset: ZoetropeArtPreset = .sculpted3DSpin
    public var sculptedShape: ParametricShape = .crystal
    public var frameOrientation: ZoetropeFrameOrientation = .radialOutward
    public var palette: ZoetropePrintPalette = .obsidianGold

    /// Ring composition options.
    public var includeOuterStrobeRim: Bool = true
    public var includeMiddleRing: Bool = true
    public var includeHubBadge: Bool = true

    /// 1:1 Print & export sheet options.
    public var paperSize: ZoetropePaperSize = .usLetter
    public var sheetLayout: ZoetropeSheetLayout = .oneUp
    public var includeCutGuides: Bool = true
    public var includeBleed: Bool = false
    public var includeCalibrationRuler: Bool = true
    public var includeTechnicalCaption: Bool = true

    public init() {}

    public var clampedFrameCount: Int {
        ZoetropeTiming.clampFrameCount(frameCount)
    }

    public var rotationsPerSecond: Double {
        ZoetropeTiming.rotationsPerSecond(rpm: rpm)
    }

    public var syncStrobeHz: Double {
        ZoetropeTiming.syncStrobeHz(rpm: rpm, frameCount: clampedFrameCount)
    }

    public var angularDriftDegPerStep: Double {
        ZoetropeTiming.angularDriftDegPerStep(rpm: rpm, frameCount: clampedFrameCount, fps: targetFPS)
    }

    public var isHarmonicallyLocked: Bool {
        abs(angularDriftDegPerStep) < 0.05 && Int(ZoetropeTiming.slotsPerStrobeStep(rpm: rpm, frameCount: clampedFrameCount, fps: targetFPS).rounded()) == 1
    }

    public var recommendedMaxExposureSeconds: Double {
        ZoetropeTiming.recommendedMaxExposureSeconds(rpm: rpm, frameCount: clampedFrameCount)
    }

    public var formattedShutterSpeed: String {
        ZoetropeTiming.formattedShutterSpeed(rpm: rpm, frameCount: clampedFrameCount)
    }

    public var rimTangentialSpeedMetersPerSecond: Double {
        ZoetropeTiming.rimTangentialSpeedMetersPerSecond(rpm: rpm, outerRadiusMm: stock.printableOuterRadiusMm)
    }

    public var trackBands: ZoetropeTrackBands {
        ZoetropeTrackBands.compute(
            stock: stock,
            includeOuterStrobeRim: includeOuterStrobeRim,
            includeMiddleRing: includeMiddleRing,
            includeHubBadge: includeHubBadge
        )
    }

    /// Compact technical caption printed on 1:1 PDFs and shown in status readouts.
    public var technicalCaption: String {
        let rpmText = abs(rpm - rpm.rounded()) < 0.05
            ? String(format: "%.0f RPM", rpm)
            : String(format: "%.2f RPM", rpm)
        let fpsText = abs(targetFPS - targetFPS.rounded()) < 0.05
            ? String(format: "%.0f fps", targetFPS)
            : String(format: "%.1f fps", targetFPS)
        return "\(rpmText) · \(clampedFrameCount) frames · \(fpsText) · Shutter ≤ \(formattedShutterSpeed) · \(spinDirection.shortLabel) · \(stock.shortLabel)"
    }

    /// Short hub arc caption printed around the bottom hub ring on the disc itself.
    public var hubSpecsText: String {
        let rpmText = abs(rpm - rpm.rounded()) < 0.05
            ? String(format: "%.0f RPM", rpm)
            : String(format: "%.2f RPM", rpm)
        let fpsText = String(format: "%.0f FPS", targetFPS)
        return "\(rpmText) · \(clampedFrameCount)F · \(fpsText) · \(spinDirection.shortLabel)"
    }

    /// Snap RPM to exact sync for the current frame count, target FPS, and motion mode.
    public mutating func syncRPMToFrames(harmonicDivisor: Int = 1) {
        let exact = ZoetropeTiming.recommendedRPM(
            frameCount: clampedFrameCount,
            targetFPS: targetFPS,
            harmonicDivisor: harmonicDivisor,
            motionMode: motionMode
        )
        rpm = min(ZoetropeTiming.rpmRange.upperBound, max(ZoetropeTiming.rpmRange.lowerBound, exact))
    }

    /// Snap frame count to exact sync for the current RPM, target FPS, and motion mode.
    public mutating func syncFramesToRPM() {
        frameCount = ZoetropeTiming.recommendedFrameCount(
            rpm: rpm,
            targetFPS: targetFPS,
            motionMode: motionMode
        )
    }
}

/// Non-fatal optical / physical validation advisories for the current decal setup.
public struct ZoetropeWarning: Sendable, Hashable, Identifiable {
    public enum Severity: String, Sendable, Hashable {
        case info, caution
    }

    public let id: String
    public let severity: Severity
    public let message: String

    public init(id: String, severity: Severity, message: String) {
        self.id = id
        self.severity = severity
        self.message = message
    }
}

public enum ZoetropeValidation {
    public static func warnings(
        for config: ZoetropeDecalConfig,
        importedFrameCount: Int = 0
    ) -> [ZoetropeWarning] {
        var out: [ZoetropeWarning] = []
        let n = config.clampedFrameCount
        let drift = config.angularDriftDegPerStep
        let stride = ZoetropeTiming.slotsPerStrobeStep(rpm: config.rpm, frameCount: n, fps: config.targetFPS)
        let nearestStride = Int(stride.rounded())

        if config.motionMode.isInPlace && abs(drift) > 0.25 {
            out.append(ZoetropeWarning(
                id: "drift",
                severity: .caution,
                message: String(
                    format: "Unlocked strobe timing (drift %+.1f°/step). Click Sync RPM or Sync Frames for stationary in-place motion.",
                    drift
                )
            ))
        }

        if nearestStride == 0 {
            out.append(ZoetropeWarning(
                id: "slow-stride",
                severity: .info,
                message: String(
                    format: "Spin speed is below 1:1 lock for %.0f fps (%.2f slots/frame). Use a %.1f Hz strobe or raise RPM/frames.",
                    config.targetFPS, stride, config.syncStrobeHz
                )
            ))
        } else if nearestStride >= 2 {
            out.append(ZoetropeWarning(
                id: "multi-stride",
                severity: .info,
                message: "Disc advances \(nearestStride) slots per \(Int(config.targetFPS.rounded())) fps snap (sub-harmonic playback)."
            ))
        }

        if config.stock.printableRadialWidthMm < 12.0 {
            out.append(ZoetropeWarning(
                id: "narrow-ring",
                severity: .caution,
                message: String(format: "Narrow printable band (%.1f mm). Frame detail will be small.", config.stock.printableRadialWidthMm)
            ))
        }

        if ZoetropeTiming.recommendedShutterDenominator(rpm: config.rpm, frameCount: n) >= 2000 {
            out.append(ZoetropeWarning(
                id: "fast-shutter",
                severity: .info,
                message: "High rim speed (\(String(format: "%.2f", config.rimTangentialSpeedMetersPerSecond)) m/s): use bright direct light & shutter ≤ \(config.formattedShutterSpeed)."
            ))
        }

        if config.sourceKind == .importedSequence && importedFrameCount == 0 {
            out.append(ZoetropeWarning(
                id: "missing-import",
                severity: .caution,
                message: "Import an animated GIF/APNG or a multi-image PNG/JPEG sequence to populate the zoetrope ring."
            ))
        }

        return out
    }
}
