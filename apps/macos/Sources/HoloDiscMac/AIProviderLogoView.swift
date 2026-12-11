import AppKit
import HoloDiscCore
import SwiftUI

/// Official vector SVG brand logos for AI providers shown in the Designer pill and menus.
enum AIProviderLogoKind: String, Hashable, Sendable, CaseIterable {
    case antigravity
    case codex
    case claude
    case gemini
    case auto

    init?(backend: DiscDesignBackend) {
        switch backend {
        case .antigravity: self = .antigravity
        case .codex, .chatGPT: self = .codex
        case .claude: self = .claude
        case .gemini: self = .gemini
        case .auto: self = .auto
        }
    }

    init(subscription: AgentSubscriptionProvider) {
        switch subscription {
        case .antigravity: self = .antigravity
        case .codex: self = .codex
        case .claude: self = .claude
        }
    }

    /// Renders a crisp template `NSImage` for native macOS `Menu` rows.
    @MainActor
    func menuTemplateImage(pointSize: CGFloat = 13) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let img = NSImage(size: size, flipped: true) { rect in
            let inset = rect.insetBy(dx: 0.4, dy: 0.4)
            NSColor.labelColor.setFill()
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.addPath(Self.path(for: self, in: inset).cgPath)
                ctx.fillPath()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    @MainActor
    static func path(for kind: AIProviderLogoKind, in rect: CGRect) -> Path {
        let base: CGPath
        switch kind {
        case .codex: base = openAICGPath
        case .claude: base = claudeCGPath
        case .gemini: base = geminiCGPath
        case .antigravity: return antigravityArchPath(in: rect)
        case .auto: return autoSparklePath(in: rect)
        }
        let scaleX = rect.width / 24.0
        let scaleY = rect.height / 24.0
        let scale = min(scaleX, scaleY)
        let tx = rect.minX + (rect.width - 24.0 * scale) * 0.5
        let ty = rect.minY + (rect.height - 24.0 * scale) * 0.5
        var transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: scale, y: scale)
        if let scaled = base.copy(using: &transform) {
            return Path(scaled)
        }
        return Path(base)
    }

    // MARK: Official 24×24 SVG Brand Paths (parsed once and cached)

    /// Official OpenAI / Codex 6-knot hexagonal blossom (`viewBox="0 0 24 24"`).
    @MainActor
    private static let openAICGPath: CGPath = SVGPathParser.parse(
        "M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z"
    )

    /// Official Anthropic Claude asymmetric sunburst spark (`viewBox="0 0 24 24"`).
    @MainActor
    private static let claudeCGPath: CGPath = SVGPathParser.parse(
        "m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"
    )

    /// Official Google Gemini 4-point concave diamond star (`viewBox="0 0 24 24"`).
    @MainActor
    private static let geminiCGPath: CGPath = SVGPathParser.parse(
        "M12 0.5C12 6.851 6.851 12 0.5 12C6.851 12 12 17.149 12 23.5C12 17.149 17.149 12 23.5 12C17.149 12 12 6.851 12 0.5Z"
    )

    /// Google Antigravity stylized ascending delta arch mark.
    private static func antigravityArchPath(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        let x0 = r.minX, y0 = r.minY
        p.move(to: CGPoint(x: x0 + w * 0.12, y: y0 + h * 0.90))
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.50, y: y0 + h * 0.08),
            control1: CGPoint(x: x0 + w * 0.26, y: y0 + h * 0.48),
            control2: CGPoint(x: x0 + w * 0.36, y: y0 + h * 0.08)
        )
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.88, y: y0 + h * 0.90),
            control1: CGPoint(x: x0 + w * 0.64, y: y0 + h * 0.08),
            control2: CGPoint(x: x0 + w * 0.74, y: y0 + h * 0.48)
        )
        p.addQuadCurve(
            to: CGPoint(x: x0 + w * 0.68, y: y0 + h * 0.86),
            control: CGPoint(x: x0 + w * 0.82, y: y0 + h * 0.96)
        )
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.50, y: y0 + h * 0.44),
            control1: CGPoint(x: x0 + w * 0.62, y: y0 + h * 0.62),
            control2: CGPoint(x: x0 + w * 0.57, y: y0 + h * 0.44)
        )
        p.addCurve(
            to: CGPoint(x: x0 + w * 0.32, y: y0 + h * 0.86),
            control1: CGPoint(x: x0 + w * 0.43, y: y0 + h * 0.44),
            control2: CGPoint(x: x0 + w * 0.38, y: y0 + h * 0.62)
        )
        p.addQuadCurve(
            to: CGPoint(x: x0 + w * 0.12, y: y0 + h * 0.90),
            control: CGPoint(x: x0 + w * 0.18, y: y0 + h * 0.96)
        )
        p.closeSubpath()
        return p
    }

    @MainActor
    private static func autoSparklePath(in r: CGRect) -> Path {
        var p = path(for: .gemini, in: CGRect(x: r.minX, y: r.minY + r.height * 0.14, width: r.width * 0.72, height: r.height * 0.72))
        p.addPath(path(for: .gemini, in: CGRect(x: r.minX + r.width * 0.56, y: r.minY, width: r.width * 0.42, height: r.height * 0.42)))
        return p
    }
}

/// Vector SwiftUI view for rendering official AI provider brand logos at any size.
struct AIProviderLogoView: View {
    let kind: AIProviderLogoKind
    var size: CGFloat = 12.5

    var body: some View {
        Canvas { ctx, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 0.4, dy: 0.4)
            let path = AIProviderLogoKind.path(for: kind, in: rect)
            ctx.fill(path, with: .foreground)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Lightweight SVG Path Data (`d="..."`) Parser

private enum SVGPathParser {
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let chars = Array(d.unicodeScalars)
        let count = chars.count
        var index = 0

        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: UnicodeScalar = " "

        func skipSeparators() {
            while index < count {
                let c = chars[index]
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," {
                    index += 1
                } else {
                    break
                }
            }
        }

        func isCommand(_ c: UnicodeScalar) -> Bool {
            ("A"..."Z").contains(c) || ("a"..."z").contains(c)
        }

        func readNumber() -> CGFloat? {
            skipSeparators()
            guard index < count else { return nil }
            let start = index
            if chars[index] == "+" || chars[index] == "-" { index += 1 }
            var sawDigit = false
            while index < count, ("0"..."9").contains(chars[index]) {
                sawDigit = true
                index += 1
            }
            if index < count, chars[index] == "." {
                index += 1
                while index < count, ("0"..."9").contains(chars[index]) {
                    sawDigit = true
                    index += 1
                }
            }
            guard sawDigit else {
                index = start
                return nil
            }
            if index < count, chars[index] == "e" || chars[index] == "E" {
                let expStart = index
                index += 1
                if index < count, chars[index] == "+" || chars[index] == "-" { index += 1 }
                var sawExpDigit = false
                while index < count, ("0"..."9").contains(chars[index]) {
                    sawExpDigit = true
                    index += 1
                }
                if !sawExpDigit { index = expStart }
            }
            let str = String(String.UnicodeScalarView(chars[start..<index]))
            return Double(str).map { CGFloat($0) }
        }

        func readFlag() -> Bool? {
            skipSeparators()
            guard index < count else { return nil }
            if chars[index] == "0" { index += 1; return false }
            if chars[index] == "1" { index += 1; return true }
            return nil
        }

        func hasMoreNumbers() -> Bool {
            skipSeparators()
            guard index < count else { return false }
            let c = chars[index]
            return c == "+" || c == "-" || c == "." || ("0"..."9").contains(c)
        }

        while index < count {
            skipSeparators()
            guard index < count else { break }

            let cmd: UnicodeScalar
            if isCommand(chars[index]) {
                cmd = chars[index]
                index += 1
            } else if lastCommand != " " {
                cmd = lastCommand == "M" ? "L" : (lastCommand == "m" ? "l" : lastCommand)
            } else {
                break
            }

            switch cmd {
            case "M", "m":
                guard let x = readNumber(), let y = readNumber() else { break }
                let pt = cmd == "m" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: pt)
                current = pt
                subpathStart = pt
                lastControl = nil
                lastCommand = cmd
                while hasMoreNumbers() {
                    guard let lx = readNumber(), let ly = readNumber() else { break }
                    let next = cmd == "m" ? CGPoint(x: current.x + lx, y: current.y + ly) : CGPoint(x: lx, y: ly)
                    path.addLine(to: next)
                    current = next
                }

            case "L", "l":
                while hasMoreNumbers() {
                    guard let x = readNumber(), let y = readNumber() else { break }
                    let next = cmd == "l" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addLine(to: next)
                    current = next
                }
                lastControl = nil
                lastCommand = cmd

            case "H", "h":
                while hasMoreNumbers() {
                    guard let x = readNumber() else { break }
                    let next = CGPoint(x: cmd == "h" ? current.x + x : x, y: current.y)
                    path.addLine(to: next)
                    current = next
                }
                lastControl = nil
                lastCommand = cmd

            case "V", "v":
                while hasMoreNumbers() {
                    guard let y = readNumber() else { break }
                    let next = CGPoint(x: current.x, y: cmd == "v" ? current.y + y : y)
                    path.addLine(to: next)
                    current = next
                }
                lastControl = nil
                lastCommand = cmd

            case "C", "c":
                while hasMoreNumbers() {
                    guard let x1 = readNumber(), let y1 = readNumber(),
                          let x2 = readNumber(), let y2 = readNumber(),
                          let x = readNumber(), let y = readNumber() else { break }
                    let c1 = cmd == "c" ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                    let c2 = cmd == "c" ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                    let pt = cmd == "c" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addCurve(to: pt, control1: c1, control2: c2)
                    current = pt
                    lastControl = c2
                }
                lastCommand = cmd

            case "S", "s":
                while hasMoreNumbers() {
                    guard let x2 = readNumber(), let y2 = readNumber(),
                          let x = readNumber(), let y = readNumber() else { break }
                    let c1: CGPoint
                    if let lc = lastControl, lastCommand == "C" || lastCommand == "c" || lastCommand == "S" || lastCommand == "s" {
                        c1 = CGPoint(x: 2 * current.x - lc.x, y: 2 * current.y - lc.y)
                    } else {
                        c1 = current
                    }
                    let c2 = cmd == "s" ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                    let pt = cmd == "s" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addCurve(to: pt, control1: c1, control2: c2)
                    current = pt
                    lastControl = c2
                }
                lastCommand = cmd

            case "Q", "q":
                while hasMoreNumbers() {
                    guard let x1 = readNumber(), let y1 = readNumber(),
                          let x = readNumber(), let y = readNumber() else { break }
                    let c1 = cmd == "q" ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                    let pt = cmd == "q" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addQuadCurve(to: pt, control: c1)
                    current = pt
                    lastControl = c1
                }
                lastCommand = cmd

            case "A", "a":
                while hasMoreNumbers() {
                    guard let rxIn = readNumber(), let ryIn = readNumber(),
                          let xAxisRotation = readNumber(),
                          let largeArc = readFlag(), let sweep = readFlag(),
                          let x = readNumber(), let y = readNumber() else { break }
                    let end = cmd == "a" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    addSVGArc(
                        to: path,
                        from: current,
                        to: end,
                        rx: rxIn,
                        ry: ryIn,
                        rotationDeg: xAxisRotation,
                        largeArc: largeArc,
                        sweep: sweep
                    )
                    current = end
                }
                lastControl = nil
                lastCommand = cmd

            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                lastControl = nil
                lastCommand = cmd

            default:
                break
            }
        }
        return path
    }

    /// W3C SVG 1.1 F.6.5 endpoint-to-center elliptical arc conversion into cubic Beziers.
    private static func addSVGArc(
        to path: CGMutablePath,
        from p0: CGPoint,
        to p1: CGPoint,
        rx rxIn: CGFloat,
        ry ryIn: CGFloat,
        rotationDeg: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        if hypot(p1.x - p0.x, p1.y - p0.y) < 1e-6 { return }
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx < 1e-6 || ry < 1e-6 {
            path.addLine(to: p1)
            return
        }

        let phi = Double(rotationDeg) * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = Double(p0.x - p1.x) * 0.5
        let dy2 = Double(p0.y - p1.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rxD = Double(rx)
        var ryD = Double(ry)
        let lambda = (x1p * x1p) / (rxD * rxD) + (y1p * y1p) / (ryD * ryD)
        if lambda > 1.0 {
            let s = sqrt(lambda)
            rxD *= s
            ryD *= s
            rx = CGFloat(rxD)
            ry = CGFloat(ryD)
        }

        let rxSq = rxD * rxD
        let rySq = ryD * ryD
        let x1pSq = x1p * x1p
        let y1pSq = y1p * y1p
        let num = max(0.0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let den = rxSq * y1pSq + rySq * x1pSq
        let coef = (largeArc == sweep ? -1.0 : 1.0) * (den > 1e-12 ? sqrt(num / den) : 0.0)
        let cxp = coef * (rxD * y1p / ryD)
        let cyp = coef * (-ryD * x1p / rxD)

        let cx = cosPhi * cxp - sinPhi * cyp + Double(p0.x + p1.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + Double(p0.y + p1.y) * 0.5

        func vecAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let len = max(1e-12, hypot(ux, uy) * hypot(vx, vy))
            let a = acos(min(1.0, max(-1.0, dot / len)))
            return (ux * vy - uy * vx < 0) ? -a : a
        }

        let ux = (x1p - cxp) / rxD
        let uy = (y1p - cyp) / ryD
        let vx = (-x1p - cxp) / rxD
        let vy = (-y1p - cyp) / ryD

        let startAngle = vecAngle(1, 0, ux, uy)
        var deltaAngle = vecAngle(ux, uy, vx, vy)
        if !sweep && deltaAngle > 0 { deltaAngle -= 2.0 * .pi }
        if sweep && deltaAngle < 0 { deltaAngle += 2.0 * .pi }

        let segments = max(1, Int(ceil(abs(deltaAngle) / (.pi / 2.0))))
        let step = deltaAngle / Double(segments)
        let alpha = (4.0 / 3.0) * tan(step / 4.0)

        func mapPoint(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(
                x: CGFloat(cx + cosPhi * rxD * x - sinPhi * ryD * y),
                y: CGFloat(cy + sinPhi * rxD * x + cosPhi * ryD * y)
            )
        }

        var t0 = startAngle
        for _ in 0..<segments {
            let t1 = t0 + step
            let c0 = cos(t0), s0 = sin(t0)
            let c1 = cos(t1), s1 = sin(t1)
            let cp1 = mapPoint(c0 - alpha * s0, s0 + alpha * c0)
            let cp2 = mapPoint(c1 + alpha * s1, s1 - alpha * c1)
            let endPt = mapPoint(c1, s1)
            path.addCurve(to: endPt, control1: cp1, control2: cp2)
            t0 = t1
        }
    }
}
