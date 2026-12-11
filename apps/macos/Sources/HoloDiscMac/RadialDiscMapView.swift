import HoloDiscCore
import SwiftUI

/// Concentric physical map of the written BD-R band: metadata | media | hologram.
struct RadialDiscMapView: View {
    let map: DiscRadialMap
    var compact = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Canvas { ctx, size in
                let side = min(size.width, size.height)
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let scale = side / 2 / BD.rimMm
                func ring(_ r0: Double, _ r1: Double, _ color: Color) {
                    guard r1 > r0 else { return }
                    var p = Path()
                    p.addArc(center: c, radius: r1 * scale, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
                    p.addArc(center: c, radius: r0 * scale, startAngle: .degrees(360), endAngle: .zero, clockwise: true)
                    p.closeSubpath()
                    ctx.fill(p, with: .color(color), style: FillStyle(eoFill: true))
                }
                ring(BD.hubHoleRadiusMm, BD.rimMm, Color.white.opacity(0.08))
                ring(BD.innerRadiusMm, BD.outerRadiusMm, Theme.tir)
                func band(_ range: ClosedRange<Double>, _ color: Color) {
                    let r0 = min(max(range.lowerBound, BD.innerRadiusMm), BD.outerRadiusMm)
                    let r1 = min(max(range.upperBound, BD.innerRadiusMm), BD.outerRadiusMm)
                    guard r1 > r0 else { return }
                    ring(r0, max(r1, r0 + 1.0 / scale), color)
                }
                band(map.hologramRadiusMm, Theme.accent.opacity(0.85))
                if let m = map.mediaRadiusMm { band(m, Theme.media.opacity(0.9)) }
                band(map.metadataRadiusMm, Theme.metadata)
                var hole = Path()
                hole.addEllipse(in: CGRect(x: c.x - BD.hubHoleRadiusMm * scale, y: c.y - BD.hubHoleRadiusMm * scale,
                                           width: 2 * BD.hubHoleRadiusMm * scale, height: 2 * BD.hubHoleRadiusMm * scale))
                ctx.fill(hole, with: .color(Color.black.opacity(0.75)))
                var rim = Path()
                rim.addEllipse(in: CGRect(x: c.x - side / 2 + 0.5, y: c.y - side / 2 + 0.5, width: side - 1, height: side - 1))
                ctx.stroke(rim, with: .color(Color.white.opacity(0.18)), lineWidth: 1)
            }
            .frame(width: compact ? 68 : 102, height: compact ? 68 : 102)
            .accessibilityLabel("Radial disc map")

            VStack(alignment: .leading, spacing: 5) {
                legend("Metadata", Theme.metadata, map.metadataClusters)
                legend("Real Media", Theme.media, map.mediaClusters)
                legend("Hologram", Theme.accent, map.hologramClusters)
                Text(Self.subtitle(map))
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    static func widthText(_ mm: Double) -> String {
        mm >= 1 ? String(format: "%.1f mm wide", mm) : String(format: "%.2f mm wide", mm)
    }

    static func subtitle(_ map: DiscRadialMap) -> String {
        let bytes = formatBytes(Int64(map.totalClusters) * Int64(BD.payloadBytesPerCluster))
        return String(format: "%@ · r %.1f–%.1f mm · %@", bytes, map.coveredRadiusMm.lowerBound,
                      map.coveredRadiusMm.upperBound, widthText(map.coveredWidthMm))
    }

    private func legend(_ label: String, _ color: Color, _ clusters: Int) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(color).frame(width: 9, height: 9)
            Text(label).font(Theme.label).foregroundStyle(.primary).frame(width: 78, alignment: .leading)
            Text(clusters > 0 ? formatBytes(Int64(clusters) * Int64(BD.payloadBytesPerCluster)) : "—")
                .font(Theme.readout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
