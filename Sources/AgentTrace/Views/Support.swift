import AppKit

enum Logo {
    /// Not `Bundle.module`: its accessor only checks the app root and `fatalError`s in a packaged app.
    private static let resources: Bundle? = {
        let name = "AgentTrace_AgentTrace.bundle"
        let candidates = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
        ].compactMap { $0?.appendingPathComponent(name) }
        return candidates.lazy.compactMap(Bundle.init(url:)).first
    }()

    @MainActor private static var loadedNS: [String: NSImage] = [:]

    /// Loads and rasterizes a provider logo once at 2x scale into a lightweight template bitmap.
    @MainActor static func nsImage(_ name: String, pointSize: CGFloat = 13) -> NSImage {
        let key = "\(name)@\(Int(pointSize))"
        if let cached = loadedNS[key] { return cached }
        let image: NSImage
        if let url = resources?.url(forResource: name, withExtension: "pdf"),
           let pdf = NSImage(contentsOf: url) {
            image = rasterizeTemplate(pdf, pointSize: pointSize)
        } else {
            let symbolName = name == "antigravity" ? "sparkles" : "app.dashed"
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) ?? NSImage(size: NSSize(width: pointSize, height: pointSize))
            sym.isTemplate = true
            image = sym
        }
        loadedNS[key] = image
        return image
    }

    private static func rasterizeTemplate(_ source: NSImage, pointSize: CGFloat) -> NSImage {
        let scale: CGFloat = 2
        let px = Int(ceil(pointSize * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            source.isTemplate = true
            source.size = NSSize(width: pointSize, height: pointSize)
            return source
        }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            source.draw(in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: pointSize, height: pointSize))
        out.addRepresentation(rep)
        out.isTemplate = true
        return out
    }
}

func resetCountdown(_ date: Date?, now: Date = Date()) -> String? {
    guard let date else { return nil }
    let seconds = Int(date.timeIntervalSince(now))
    guard seconds > 0 else { return "resets now" }
    let d = seconds / 86_400
    let h = (seconds % 86_400) / 3_600
    let m = (seconds % 3_600) / 60
    if d > 0 { return "resets in \(d)d \(h)h" }
    if h > 0 { return "resets in \(h)h \(m)m" }
    if m > 0 { return "resets in \(m)m" }
    return "resets in <1m"
}

enum ResetTimeStyle {
    case time
    case weekday
    case date
}

func resetClockTime(_ date: Date?, style: ResetTimeStyle) -> String? {
    guard let date else { return nil }
    let time = date.formatted(.dateTime.hour().minute())
    switch style {
    case .time: return time
    case .weekday: return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    // A combined date+time format ("Sep 15 at 3:45 PM") overruns the popover row.
    case .date: return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
    }
}
