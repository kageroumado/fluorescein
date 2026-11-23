import AppKit
import FluoresceinKit
import SwiftUI

/// The status item: the drop alone while every reading is within its limit, and the drop
/// followed by each reading that is past one.
struct MenuBarLabel: View {
    let store: VitalsStore

    var body: some View {
        // `MenuBarExtra` keeps only the label's resolved image, so the readings are drawn
        // into the image itself.
        Image(nsImage: MenuBarImage.image(for: store.pastLimit))
            .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let readings = store.pastLimit.map { "\($0.metric.title) \(Format.value($0.value, of: $0.metric))" }
        return (["Fluorescein"] + readings).joined(separator: ", ")
    }
}

/// Draws the status item as a template image, which the menu bar tints for its appearance
/// and for the highlighted state.
enum MenuBarImage {
    private enum Layout {
        static let height: CGFloat = 18
        static let glyphWidth: CGFloat = 18
        /// Space between the glyph and the first group, and between groups.
        static let groupGap: CGFloat = 7
        /// Space between a group's name and its values, and between two values.
        static let wordGap: CGFloat = 3
        static let nameFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
        static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    /// The readings about one part of the machine, drawn as a name and its values:
    /// `CPU 96% 91°`.
    private struct Group {
        var name: String
        var values: [String]
    }

    private static var cache: [[Reading]: NSImage] = [:]
    private static let plain = draw([])

    static func image(for readings: [Reading]) -> NSImage {
        guard !readings.isEmpty else { return plain }
        if let cached = cache[readings] { return cached }
        // Values wander, so the cache would grow without bound; a full reset every so often
        // costs one redraw.
        if cache.count > 64 { cache.removeAll() }
        let image = draw(groups(readings))
        cache[readings] = image
        return image
    }

    private static func groups(_ readings: [Reading]) -> [Group] {
        var groups: [Group] = []
        for reading in readings {
            let name = reading.metric.menuBarName
            // No room for a unit letter here; the degree sign sets a temperature apart.
            let value = reading.metric.unit == .celsius ? Format.degrees(reading.value) : Format.value(reading.value, of: reading.metric)
            if let index = groups.firstIndex(where: { $0.name == name }) {
                groups[index].values.append(value)
            } else {
                groups.append(Group(name: name, values: [value]))
            }
        }
        return groups
    }

    private static func draw(_ groups: [Group]) -> NSImage {
        let nameAttributes: [NSAttributedString.Key: Any] = [.font: Layout.nameFont, .foregroundColor: NSColor.black]
        let valueAttributes: [NSAttributedString.Key: Any] = [.font: Layout.valueFont, .foregroundColor: NSColor.black]

        // Lay the words out left to right, then size the image to fit them.
        var words: [(text: NSAttributedString, x: CGFloat)] = []
        var x = Layout.glyphWidth
        for group in groups {
            x += Layout.groupGap
            let name = NSAttributedString(string: group.name, attributes: nameAttributes)
            words.append((name, x))
            x += name.size().width
            for value in group.values {
                x += Layout.wordGap
                let text = NSAttributedString(string: value, attributes: valueAttributes)
                words.append((text, x))
                x += text.size().width
            }
        }

        let size = NSSize(width: ceil(x), height: Layout.height)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let glyphRect = CGRect(x: 0, y: 0, width: Layout.glyphWidth, height: Layout.height)
            context.setFillColor(.black)
            context.addPath(Glyph.drop(in: glyphRect))
            context.fillPath()
            context.setBlendMode(.clear)
            context.setLineWidth(Glyph.pulseWidth * Glyph.scale(in: glyphRect))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(Glyph.pulse(in: glyphRect))
            context.strokePath()
            context.setBlendMode(.normal)

            // Names and values share a baseline, set so the taller value text is centered.
            let baseline = (Layout.height + Layout.valueFont.capHeight) / 2
            for word in words {
                guard let font = word.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { continue }
                word.text.draw(at: CGPoint(x: word.x, y: baseline - font.ascender))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

private extension Metric {
    /// The part of the machine a metric is about, as the menu bar names it.
    var menuBarName: String {
        switch self {
        case .cpuUsage, .cpuTemperature: "CPU"
        case .gpuUsage, .gpuTemperature: "GPU"
        case .memoryUsage: "MEM"
        case .diskFree: "DISK"
        }
    }
}
