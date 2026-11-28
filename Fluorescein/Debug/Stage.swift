#if DEBUG
    import AppKit
    import FluoresceinKit
    import Propofol
    import SwiftUI

    /// Shows the popover in plain windows and writes the status item to PNG files, for
    /// screenshots. Launch with `-FLUORESCEIN_STAGE <directory>`.
    enum Stage {
        private static var windows: [NSWindow] = []

        static func presentIfAsked(vitals: VitalsStore, services: SystemServices, updates: UpdateStore) {
            guard let directory = UserDefaults.standard.string(forKey: "FLUORESCEIN_STAGE") else { return }
            for dark in [false, true] {
                let window = PopoverStageWindow(title: dark ? "Fluorescein stage dark" : "Fluorescein stage light", dark: dark) {
                    PopoverView().environment(vitals).environment(services).environment(updates)
                }
                window.setFrameOrigin(NSPoint(x: dark ? 480 : 120, y: 160))
                window.orderFront(nil)
                windows.append(window)
            }
            let folder = URL(filePath: directory, directoryHint: .isDirectory)
            writeStatusItems(to: folder)
            writeHistory(to: folder, services: services)
            writeSetupOffer(to: folder, services: services, updates: UpdateStore(), name: "setup-offer")
            let staged = UpdateStore()
            staged.stage(availableVersion: "1.1.0")
            writeSetupOffer(to: folder, services: services, updates: staged, name: "update-offer")
        }

        /// The History window's content for the last day and week, drawn offscreen, light and
        /// dark. It needs no display, so it works while the screen sleeps.
        private static func writeHistory(to directory: URL, services: SystemServices) {
            for range in [HistoryBrowser.Range.day, .week] {
                let end = Date.now
                guard let report = try? HistoryDatabase.reading()?.report(from: end.addingTimeInterval(-range.seconds), to: end) else { continue }
                for dark in [false, true] {
                    let content = ReportView(report: report, range: range)
                        .environment(services)
                        .frame(width: 720)
                        .padding(24)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .environment(\.colorScheme, dark ? .dark : .light)
                    let renderer = ImageRenderer(content: content)
                    renderer.scale = 2
                    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                    else { continue }
                    try? png.write(to: directory.appending(path: "history-\(range.title.lowercased())-\(dark ? "dark" : "light").png"))
                }
            }
        }

        /// The popover's setup card, drawn offscreen. Glass draws nothing there; the layout
        /// and the words do.
        private static func writeSetupOffer(to directory: URL, services: SystemServices, updates: UpdateStore, name: String) {
            let renderer = ImageRenderer(
                content: SetupOffer().environment(services).environment(updates).frame(width: 288).padding(16).background(.white),
            )
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { return }
            try? png.write(to: directory.appending(path: "\(name).png"))
        }

        /// The status item in its quiet state and with readings past their limits, enlarged on
        /// light and dark menu-bar colors.
        private static func writeStatusItems(to directory: URL) {
            let samples: [(name: String, readings: [Reading])] = [
                ("quiet", []),
                ("one", [Reading(metric: .cpuTemperature, value: 91, limit: 85)]),
                ("many", [
                    Reading(metric: .cpuUsage, value: 96, limit: 80),
                    Reading(metric: .cpuTemperature, value: 91, limit: 85),
                    Reading(metric: .memoryUsage, value: 93, limit: 90),
                    Reading(metric: .diskFree, value: 14, limit: 20),
                ]),
            ]
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for sample in samples {
                for dark in [false, true] {
                    let image = MenuBarImage.image(for: sample.readings)
                    let url = directory.appending(path: "menubar-\(sample.name)-\(dark ? "dark" : "light").png")
                    try? png(of: image, dark: dark)?.write(to: url)
                }
            }
        }

        private static func png(of template: NSImage, dark: Bool) -> Data? {
            let scale: CGFloat = 4
            let padding: CGFloat = 6
            let size = NSSize(width: template.size.width + 2 * padding, height: template.size.height + 2 * padding)
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0,
            ) else { return nil }
            bitmap.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            let frame = NSRect(origin: .zero, size: size)
            let rect = NSRect(x: padding, y: padding, width: template.size.width, height: template.size.height)
            // Tint the way the menu bar does: the foreground color through the template's alpha.
            (dark ? NSColor.white : NSColor.black).setFill()
            frame.fill()
            template.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.9, alpha: 1)).setFill()
            frame.fill(using: .destinationOver)
            NSGraphicsContext.restoreGraphicsState()
            return bitmap.representation(using: .png, properties: [:])
        }
    }
#endif
