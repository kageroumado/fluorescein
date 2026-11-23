import SwiftUI

/// A reading's last two minutes as a filled line, newest at the trailing edge.
struct Sparkline: View {
    let history: History
    /// The values at the bottom and top edges.
    let range: ClosedRange<Double>
    let tint: Color

    private enum Layout {
        static let lineWidth: CGFloat = 1.5
        static let fillOpacity = 0.18
    }

    var body: some View {
        Canvas { context, size in
            guard let newest = history.points.last, history.points.count > 1 else { return }
            let span = range.upperBound - range.lowerBound
            // Inset by half the stroke, so a line at either extreme stays inside the view.
            let inset = Layout.lineWidth / 2
            let points = history.points.map { point in
                let age = newest.time - point.time
                let level = min(max((point.value - range.lowerBound) / span, 0), 1)
                return CGPoint(
                    x: max(0, size.width * (1 - age / History.window)),
                    y: inset + (size.height - 2 * inset) * (1 - level),
                )
            }
            var line = Path()
            line.addLines(points)

            var area = line
            area.addLine(to: CGPoint(x: points[points.count - 1].x, y: size.height))
            area.addLine(to: CGPoint(x: points[0].x, y: size.height))
            area.closeSubpath()

            context.fill(area, with: .color(tint.opacity(Layout.fillOpacity)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: Layout.lineWidth, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
