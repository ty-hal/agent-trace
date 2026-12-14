import AppKit
import SwiftUI

enum Logo {
    /// Not `Bundle.module`: its accessor only checks the app root and `fatalError`s in a packaged app.
    private static let resources: Bundle? = {
        let name = "Runway_Runway.bundle"
        let candidates = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
        ].compactMap { $0?.appendingPathComponent(name) }
        return candidates.lazy.compactMap(Bundle.init(url:)).first
    }()

    @MainActor private static var loaded: [String: Image] = [:]
    @MainActor private static var loadedNS: [String: NSImage] = [:]

    @MainActor static func nsImage(_ name: String, pointSize: CGFloat = 13) -> NSImage {
        let key = "\(name)@\(Int(pointSize))"
        if let cached = loadedNS[key] { return cached }
        let image: NSImage
        if let url = resources?.url(forResource: name, withExtension: "pdf"),
           let pdf = NSImage(contentsOf: url) {
            pdf.isTemplate = true
            pdf.size = NSSize(width: pointSize, height: pointSize)
            image = pdf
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

    @MainActor static func image(_ name: String) -> Image {
        if let image = loaded[name] { return image }
        let image = Image(nsImage: nsImage(name, pointSize: 14))
        loaded[name] = image
        return image
    }
}

func resetCountdown(_ date: Date?) -> String? {
    guard let date else { return nil }
    let seconds = Int(date.timeIntervalSinceNow)
    guard seconds > 0 else { return "now" }
    let d = seconds / 86_400
    let h = (seconds % 86_400) / 3_600
    let m = (seconds % 3_600) / 60
    if d > 0 { return "\(d)d \(h)h" }
    if h > 0 { return "\(h)h \(m)m" }
    return "\(m)m"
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
