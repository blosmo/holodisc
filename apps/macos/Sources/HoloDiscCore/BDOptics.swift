import Foundation

/// Grating optics of the recorded mark pattern: vectorial order
/// classification at the cover-layer interface, the 2-D grating equation of
/// the spiral track lattice, the NRZI edge-phasor spectrum, CIE 1931 colour
/// synthesis and the Phase-1 grating solver. Mirrors `optics.ts` and
/// `gratingSolver.ts`.
public enum OrderClass: String, Sendable, Codable {
    case escaping
    case tirWaveguide = "tir_waveguide"
    case evanescent
}

/// |u∥| < 1 leaves into air; 1 ≤ |u∥| < n is trapped by total internal
/// reflection in the polycarbonate cover (dark field); ≥ n is evanescent.
public func classifyOrder(_ ux: Double, _ uy: Double, n: Double = BD.polycarbonateN) -> OrderClass {
    let u = hypot(ux, uy)
    if u < 1 { return .escaping }
    if u < n { return .tirWaveguide }
    return .evanescent
}

public struct DiffractedOrder: Sendable {
    public var mr: Int
    public var mt: Int
    public var fr: Double
    public var ft: Double
    public var u: SIMD2<Double>
    public var magnitude: Double
    public var orderClass: OrderClass
    public var polarDeg: Double?
    public var internalPolarDeg: Double?
    public var azimuthDeg: Double
}

/// u∥,d = u∥,i + λ0 (f_r, f_t) with f_r = m_r/Λr − m_t Δs/(Λr Λt), f_t = m_t/Λt.
public func diffractOrder(incident: SIMD2<Double>, lambdaUm: Double, radialPitchUm: Double,
                          tangentialPeriodUm: Double, interTrackSlipUm: Double, mr: Int, mt: Int,
                          n: Double = BD.polycarbonateN) -> DiffractedOrder {
    let fr = Double(mr) / radialPitchUm - Double(mt) * interTrackSlipUm / (radialPitchUm * tangentialPeriodUm)
    let ft = Double(mt) / tangentialPeriodUm
    let u = SIMD2(incident.x + lambdaUm * fr, incident.y + lambdaUm * ft)
    let magnitude = hypot(u.x, u.y)
    let deg = 180 / Double.pi
    return DiffractedOrder(
        mr: mr, mt: mt, fr: fr, ft: ft, u: u, magnitude: magnitude,
        orderClass: classifyOrder(u.x, u.y, n: n),
        polarDeg: magnitude < 1 ? asin(magnitude) * deg : nil,
        internalPolarDeg: magnitude < n ? asin(magnitude / n) * deg : nil,
        azimuthDeg: atan2(u.y, u.x) * deg
    )
}

public func transitionsToUm(_ transitions: [Int], channelBitNm: Double = BD.channelBitLengthNm) -> [Double] {
    transitions.map { Double($0) * channelBitNm / 1000 }
}

/// Edge-phasor spectrum of a binary mark track:
/// S(f) = |Σ_k (−1)^k e^{−2πi f x_k}|² / ((2πf)² L) · exp(−(2πf σ_edge)²).
public func computeEdgePhasorSpectrum(_ transitionsUm: [Double], totalLenUm: Double, edgeSigmaUm: Double,
                                      freqsPerUm: [Double]) -> [Double] {
    freqsPerUm.map { f in
        guard f > 0 else { return 0 }
        let w = 2 * Double.pi * f
        var re = 0.0
        var im = 0.0
        for (k, x) in transitionsUm.enumerated() {
            let sign: Double = k % 2 == 0 ? 1 : -1
            let phase = -w * x
            re += sign * cos(phase)
            im += sign * sin(phase)
        }
        let edge = w * edgeSigmaUm
        return (re * re + im * im) / (w * w * totalLenUm) * exp(-(edge * edge))
    }
}

public func linspace(_ start: Double, _ stop: Double, _ count: Int) -> [Double] {
    if count == 1 { return [start] }
    return (0..<count).map { start + (stop - start) * Double($0) / Double(count - 1) }
}

// MARK: - CIE 1931 colour

@inline(__always)
private func piecewiseGaussian(_ x: Double, _ mu: Double, _ s1: Double, _ s2: Double) -> Double {
    let t = (x - mu) / (x < mu ? s1 : s2)
    return exp(-0.5 * t * t)
}

/// CIE 1931 2° observer (Wyman–Sloan–Shirley 2013 multi-lobe fit).
public func cie1931(_ lambdaNm: Double) -> SIMD3<Double> {
    let x = 1.056 * piecewiseGaussian(lambdaNm, 599.8, 37.9, 31.0)
        + 0.362 * piecewiseGaussian(lambdaNm, 442.0, 16.0, 26.7)
        - 0.065 * piecewiseGaussian(lambdaNm, 501.1, 20.4, 26.2)
    let y = 0.821 * piecewiseGaussian(lambdaNm, 568.8, 46.9, 40.5)
        + 0.286 * piecewiseGaussian(lambdaNm, 530.9, 16.3, 31.1)
    let z = 1.217 * piecewiseGaussian(lambdaNm, 437.0, 11.8, 36.0)
        + 0.681 * piecewiseGaussian(lambdaNm, 459.0, 26.0, 13.8)
    return SIMD3(x, y, z)
}

public func xyzToLinearSrgb(_ c: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(
        3.2406 * c.x - 1.5372 * c.y - 0.4986 * c.z,
        -0.9689 * c.x + 1.8758 * c.y + 0.0415 * c.z,
        0.0557 * c.x - 0.204 * c.y + 1.057 * c.z
    )
}

public func encodeSrgb(_ c: Double) -> Double {
    let v = min(1, max(0, c))
    return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
}

public func linearToHex(_ rgb: SIMD3<Double>) -> String {
    "#" + [rgb.x, rgb.y, rgb.z].map { String(format: "%02X", Int((encodeSrgb($0) * 255).rounded())) }.joined()
}

/// Hex preview of a single spectral line, normalised to its brightest channel.
public func wavelengthToHex(_ lambdaNm: Double) -> String {
    let rgb = simd_max_d(xyzToLinearSrgb(cie1931(lambdaNm)), .zero)
    let m = max(rgb.x, rgb.y, rgb.z, 1e-9)
    return linearToHex(rgb / m)
}

@inline(__always)
func simd_max_d(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z))
}

public let visibleNm = linspace(400, 700, 61)

public struct SpectrumColor: Sendable {
    public var xyz: SIMD3<Double>
    public var linearRgb: SIMD3<Double>
    public var hex: String
    public var peakWavelengthNm: Double
    public var escapingFraction: Double
    public var tirFraction: Double
    public var evanescentFraction: Double
    public var spectralPower: [Double]
}

/// Colour of the tangential first order seen at |Δu∥| = deltaU plus the
/// escaping / TIR / evanescent energy split of the first-order spectrum.
public func spectrumToCieXyzSrgb(_ transitionsUm: [Double], totalLenUm: Double, deltaU: Double = 0.6,
                                 edgeSigmaUm: Double = 0.02, n: Double = BD.polycarbonateN,
                                 fractionSamples: Int = 48) -> SpectrumColor {
    let lambdasUm = visibleNm.map { $0 / 1000 }
    let power = computeEdgePhasorSpectrum(transitionsUm, totalLenUm: totalLenUm, edgeSigmaUm: edgeSigmaUm,
                                          freqsPerUm: lambdasUm.map { deltaU / $0 })
    var xyz = SIMD3<Double>.zero
    var peak = 0.0
    var peakNm = visibleNm[0]
    for i in visibleNm.indices {
        xyz += cie1931(visibleNm[i]) * power[i]
        if power[i] > peak {
            peak = power[i]
            peakNm = visibleNm[i]
        }
    }
    let xyzN = xyz / max(xyz.y, 1e-12)
    let linear = xyzToLinearSrgb(xyzN)
    let clipped = simd_max_d(linear, .zero)
    let display = clipped / max(clipped.x, clipped.y, clipped.z, 1e-9)

    var escaping = 0.0, trapped = 0.0, evanescent = 0.0
    for lambda in lambdasUm {
        let fMax = n * 1.35 / lambda
        let freqs = linspace(fMax / Double(fractionSamples), fMax, fractionSamples)
        let spec = computeEdgePhasorSpectrum(transitionsUm, totalLenUm: totalLenUm, edgeSigmaUm: edgeSigmaUm,
                                             freqsPerUm: freqs)
        for k in freqs.indices {
            let u = freqs[k] * lambda
            if u < 1 { escaping += spec[k] } else if u < n { trapped += spec[k] } else { evanescent += spec[k] }
        }
    }
    let total = max(escaping + trapped + evanescent, 1e-12)
    let peakPower = max(power.max() ?? 0, 1e-12)
    return SpectrumColor(
        xyz: xyzN, linearRgb: display, hex: linearToHex(display), peakWavelengthNm: peakNm,
        escapingFraction: escaping / total, tirFraction: trapped / total, evanescentFraction: evanescent / total,
        spectralPower: power.map { $0 / peakPower }
    )
}

public struct TrackOrderBudget: Sendable {
    public var pitchUm: Double
    public var escapingFraction: Double
    public var tirFraction: Double
    public var evanescentFraction: Double
    public var firstEscapeIncidenceDeg: Double?
}

/// Radial first-order budget of the track lattice over the visible band and a
/// cone of illumination angles (0–80°, radial plane, both signs).
public func trackOrderBudget(pitchUm: Double, n: Double = BD.polycarbonateN) -> TrackOrderBudget {
    var escaping = 0.0, trapped = 0.0, evanescent = 0.0
    var firstEscape: Double?
    for deg in stride(from: 0, through: 80, by: 2) {
        let rad = Double(deg) * .pi / 180
        let ui = sin(rad)
        for sign in [-1.0, 1.0] {
            for nm in visibleNm {
                let order = diffractOrder(incident: SIMD2(sign * ui, 0), lambdaUm: nm / 1000, radialPitchUm: pitchUm,
                                          tangentialPeriodUm: 1, interTrackSlipUm: 0, mr: 1, mt: 0, n: n)
                let weight = cos(rad) * cie1931(nm).y
                switch order.orderClass {
                case .escaping:
                    escaping += weight
                    if firstEscape == nil { firstEscape = Double(deg) }
                case .tirWaveguide: trapped += weight
                case .evanescent: evanescent += weight
                }
            }
        }
    }
    let total = escaping + trapped + evanescent
    return TrackOrderBudget(pitchUm: pitchUm, escapingFraction: escaping / total, tirFraction: trapped / total,
                            evanescentFraction: evanescent / total, firstEscapeIncidenceDeg: firstEscape)
}

public struct BdDvdComparison: Sendable {
    public var bd: TrackOrderBudget
    public var dvd: TrackOrderBudget
    /// DVD escaping energy divided by BD escaping energy (glare ratio).
    public var glareRatio: Double
}

public func compareBdVsDvdTir() -> BdDvdComparison {
    let bd = trackOrderBudget(pitchUm: BD.trackPitchUm)
    let dvd = trackOrderBudget(pitchUm: BD.dvdTrackPitchUm)
    return BdDvdComparison(bd: bd, dvd: dvd, glareRatio: dvd.escapingFraction / max(bd.escapingFraction, 1e-9))
}

// MARK: - Grating solver

public struct CarrierProfile: Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String
    public var bytes: [UInt8]
    public var periodUm: Double
    public var dominantRun: Int
    public var purity: Double
    public var transitionDensity: Double
    public var escapingFraction: Double
    public var tirFraction: Double
    public var hex: String
    public var preset: Bool
}

private func carrierProfile(id: String, label: String, bytes: [UInt8], preset: Bool,
                            withSpectrum: Bool) -> CarrierProfile {
    let waveform = analyzeBytePattern(bytes, frames: 1, dcControl: false).waveform
    let counts = waveform.histogram.counts
    let purity = waveform.histogram.total > 0 ? Double(counts[waveform.dominantRun]) / Double(waveform.histogram.total) : 0
    let periodUm = 2 * waveform.meanRunT * BD.channelBitLengthNm / 1000
    let escapeEstimate = min(1, max(0, (periodUm * 1000 - 400) / 300))
    let spectrum = withSpectrum
        ? spectrumToCieXyzSrgb(transitionsToUm(waveform.transitions),
                               totalLenUm: Double(waveform.channelBits.count) * BD.channelBitLengthNm / 1000,
                               fractionSamples: 24)
        : nil
    return CarrierProfile(
        id: id, label: label, bytes: bytes, periodUm: periodUm, dominantRun: waveform.dominantRun, purity: purity,
        transitionDensity: waveform.transitionDensity,
        escapingFraction: spectrum?.escapingFraction ?? escapeEstimate,
        tirFraction: spectrum?.tirFraction ?? 1 - escapeEstimate,
        hex: spectrum?.hex ?? "#000000", preset: preset
    )
}

public enum CarrierLibrary {
    /// Verified presets with full spectra.
    public static let presets: [CarrierProfile] = presetBytePatterns.map {
        carrierProfile(id: $0.id, label: $0.label, bytes: $0.bytes, preset: true, withSpectrum: true)
    }

    /// Presets plus every repeated single byte whose 17PP stream is a clean grating.
    public static let all: [CarrierProfile] = presets + (0..<256).compactMap { b -> CarrierProfile? in
        let p = carrierProfile(id: String(format: "b%02x", b), label: String(format: "0x%02X", b), bytes: [UInt8(b)],
                               preset: false, withSpectrum: false)
        return p.purity >= 0.95 ? p : nil
    }

    /// The carrier with the least escaping first-order energy (TIR black).
    public static let darkField: CarrierProfile = presets.min { $0.escapingFraction < $1.escapingFraction }!

    /// The longest clean period: brightest, widest escaping +1 order.
    public static let bright: CarrierProfile = all.max { $0.periodUm * $0.purity < $1.periodUm * $1.purity }!
}

public struct GratingCell: Sendable, Hashable {
    public var carrier: CarrierProfile
    public var filler: CarrierProfile
    public var duty: Double
    public var periodErrorUm: Double
    public var plusOneAngleDeg: Double?
}

public func solveGratingCell(targetPeriodUm: Double, brilliance: Double, dark: Bool = false) -> GratingCell {
    let filler = CarrierLibrary.darkField
    if dark || brilliance <= 0 {
        return GratingCell(carrier: filler, filler: filler, duty: 0, periodErrorUm: 0, plusOneAngleDeg: nil)
    }
    var best = CarrierLibrary.all[0]
    var bestScore = Double.infinity
    for c in CarrierLibrary.all {
        let score = abs(c.periodUm - targetPeriodUm) / targetPeriodUm + (1 - c.purity) * 0.5 - (c.preset ? 0.02 : 0)
        if score < bestScore {
            bestScore = score
            best = c
        }
    }
    let order = diffractOrder(incident: .zero, lambdaUm: 0.55, radialPitchUm: BD.trackPitchUm,
                              tangentialPeriodUm: best.periodUm, interTrackSlipUm: 0, mr: 0, mt: 1)
    return GratingCell(carrier: best, filler: filler, duty: min(1, max(0, brilliance)),
                       periodErrorUm: best.periodUm - targetPeriodUm, plusOneAngleDeg: order.polarDeg)
}

public struct LobeGeometry: Sendable, Hashable {
    public var plusOneDeg: Double?
    public var minusOneDeg: Double?
    public var plusOneClass: OrderClass
    public var minusOneClass: OrderClass
    public var plusOneDispersionDeg: Double
    public var twinSeparationDeg: Double?
}

/// +1 / −1 lobe geometry for a tangential carrier lit from `lightElevationDeg`.
///
/// Both orders are diffracted from the *same* incident ray: u_d = u_i ± λ/Λ.
/// (Mirroring the incident ray for the −1 order would only mirror the +1
/// lobe, making the twin separation zero for every carrier.) The twin
/// separation is the angle between the two lobes, measured through the disc
/// normal; it is nil when either order does not escape the disc.
public func lobeGeometry(lightElevationDeg: Double, periodUm: Double, lambdaNm: Double = 550) -> LobeGeometry {
    let ui = -cos(lightElevationDeg * .pi / 180)
    func at(_ lambda: Double, order: Int) -> DiffractedOrder {
        diffractOrder(incident: SIMD2(0, ui), lambdaUm: lambda / 1000, radialPitchUm: BD.trackPitchUm,
                      tangentialPeriodUm: periodUm, interTrackSlipUm: 0, mr: 0, mt: order)
    }
    /// Polar angle signed by the side of the normal the lobe leaves on.
    func signed(_ o: DiffractedOrder) -> Double? {
        o.polarDeg.map { o.u.y < 0 ? -$0 : $0 }
    }
    let plus = at(lambdaNm, order: 1)
    let minus = at(lambdaNm, order: -1)
    var dispersion = 0.0
    if let blue = signed(at(400, order: 1)), let red = signed(at(700, order: 1)) { dispersion = abs(red - blue) }
    var twin: Double?
    if let p = signed(plus), let m = signed(minus) { twin = abs(p - m) }
    return LobeGeometry(plusOneDeg: plus.polarDeg, minusOneDeg: minus.polarDeg, plusOneClass: plus.orderClass,
                        minusOneClass: minus.orderClass, plusOneDispersionDeg: dispersion, twinSeparationDeg: twin)
}

// MARK: - Real-disc carriers

/// Single-byte carriers that survive real burners: a repeated single byte
/// leaves the DC-control bits nothing to rebalance (0 RMTR substitutions),
/// so the recorded run lengths match the design instead of collapsing to
/// 2T noise the way long multi-byte patterns can.
public enum RealDiscCarriers {
    /// Max 3T — TIR waveguide dark field.
    public static let darkBytes: [UInt8] = [0xAA]
    /// Max 6T — 0.894 µm escaping +1 rainbow grating.
    public static let bright6T: [UInt8] = [0x44]
    /// All 6T — clean single-period grating.
    public static let pure6T: [UInt8] = [0x11]
    /// Lowest single-byte transition density.
    public static let lowDensity: [UInt8] = [0x09]

    /// Nearest DC-control-immune single-byte carrier for a design period.
    public static func carrierBytes(forTargetPeriodUm period: Double) -> [UInt8] {
        if period >= 0.85 { return bright6T }
        if period >= 0.70 { return pure6T }
        return lowDensity
    }
}
