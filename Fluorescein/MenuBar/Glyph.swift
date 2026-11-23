import SwiftUI

/// The app's mark: a drop of dye with a pulse trace running through it. Drawn on a 24-unit
/// grid, y downward, and scaled to whatever rect it is given.
enum Glyph {
    static let grid: CGFloat = 24
    /// The pulse trace's stroke width on the grid.
    static let pulseWidth: CGFloat = 1.8

    private enum Geometry {
        static let tip = CGPoint(x: 12, y: 1.4)
        static let bulbCenter = CGPoint(x: 12, y: 14.2)
        static let bulbRadius: CGFloat = 8
        /// Where the drop's flanks meet the bulb, as angles on the bulb's circle.
        static let leftShoulder: CGFloat = 219 * .pi / 180
        static let rightShoulder: CGFloat = -39 * .pi / 180
        /// Pulls the flanks slightly toward the axis, so the drop tapers instead of
        /// running straight to its tip.
        static let flankInset: CGFloat = 1.1
        static let pulse: [CGPoint] = [
            CGPoint(x: 7.0, y: 14.6),
            CGPoint(x: 9.7, y: 14.6),
            CGPoint(x: 11.0, y: 11.0),
            CGPoint(x: 13.1, y: 18.4),
            CGPoint(x: 14.5, y: 14.6),
            CGPoint(x: 17.0, y: 14.6),
        ]
    }

    static func drop(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let center = Geometry.bulbCenter
        let radius = Geometry.bulbRadius
        func shoulder(_ angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        func flankControl(_ shoulder: CGPoint) -> CGPoint {
            let middle = CGPoint(x: (Geometry.tip.x + shoulder.x) / 2, y: (Geometry.tip.y + shoulder.y) / 2)
            return CGPoint(x: middle.x + (shoulder.x < center.x ? Geometry.flankInset : -Geometry.flankInset), y: middle.y)
        }
        let left = shoulder(Geometry.leftShoulder)
        let right = shoulder(Geometry.rightShoulder)
        path.move(to: Geometry.tip)
        path.addQuadCurve(to: left, control: flankControl(left))
        path.addArc(center: center, radius: radius, startAngle: Geometry.leftShoulder, endAngle: Geometry.rightShoulder, clockwise: true)
        path.addQuadCurve(to: Geometry.tip, control: flankControl(right))
        path.closeSubpath()
        return path.copy(using: [transform(to: rect)]) ?? path
    }

    static func pulse(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: Geometry.pulse)
        return path.copy(using: [transform(to: rect)]) ?? path
    }

    /// Fits the grid into `rect`, centered, keeping it square.
    static func scale(in rect: CGRect) -> CGFloat {
        min(rect.width, rect.height) / grid
    }

    private static func transform(to rect: CGRect) -> CGAffineTransform {
        let scale = scale(in: rect)
        return CGAffineTransform(
            translationX: rect.midX - grid * scale / 2,
            y: rect.midY - grid * scale / 2,
        )
        .scaledBy(x: scale, y: scale)
    }
}

/// The mark as a view: the drop in `tint`, with the pulse cut out of it.
struct GlyphView: View {
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(Glyph.drop(in: rect)), with: .color(tint))
            context.blendMode = .destinationOut
            context.stroke(
                Path(Glyph.pulse(in: rect)),
                with: .color(.black),
                style: StrokeStyle(lineWidth: Glyph.pulseWidth * Glyph.scale(in: rect), lineCap: .round, lineJoin: .round),
            )
        }
        .accessibilityHidden(true)
    }
}
