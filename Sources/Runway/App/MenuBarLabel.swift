import AppKit

/// One template image: `MenuBarExtra` labels silently drop anything beyond an `Image` + one `Text`.
enum MenuBarLabel {
    struct Token: Equatable {
        let logoResource: String
        let text: String
        let locked: Bool

        init(logoResource: String = "", text: String, locked: Bool) {
            self.logoResource = logoResource
            self.text = text
            self.locked = locked
        }
    }

    private enum Piece {
        case image(NSImage)
        case text(NSAttributedString)

        var size: NSSize {
            switch self {
            case let .image(image): return image.size
            case let .text(string): return string.size()
            }
        }
    }

    static func tokenText(shortCode: String, usage: ProviderUsage?) -> String {
        guard let usage else { return "\(shortCode)–" }
        if usage.isBlocked { return shortCode }
        guard let window = usage.fiveHour ?? usage.weekly ?? usage.monthly else {
            return "\(shortCode)–"
        }
        return "\(shortCode)\(Int(window.usedPercent.rounded()))"
    }

    static func percentText(usage: ProviderUsage?) -> String {
        guard let usage else { return "–" }
        if usage.isBlocked { return "" }
        guard let window = usage.fiveHour ?? usage.weekly ?? usage.monthly else {
            return "–"
        }
        return "\(Int(window.usedPercent.rounded()))%"
    }

    @MainActor private static var lastRendered: (tokens: [Token], fontSize: CGFloat, image: NSImage)?

    @MainActor static func image(tokens: [Token]) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize - 1, weight: .medium)
        if let lastRendered, lastRendered.tokens == tokens, lastRendered.fontSize == font.pointSize {
            return lastRendered.image
        }
        let image = render(tokens: tokens, font: font)
        lastRendered = (tokens, font.pointSize, image)
        return image
    }

    @MainActor private static func render(tokens: [Token], font: NSFont) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: font.pointSize - 1, weight: .medium)

        func symbol(_ name: String) -> NSImage? {
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            image?.isTemplate = true
            return image
        }

        var laidOut: [(piece: Piece, gap: CGFloat)] = []
        if tokens.isEmpty, let fallback = symbol("sparkles") {
            laidOut.append((.image(fallback), 0))
        }
        for (index, token) in tokens.enumerated() {
            let leadingGap: CGFloat = index == 0 ? 0 : 8
            if !token.logoResource.isEmpty {
                let icon = Logo.nsImage(token.logoResource, pointSize: 16)
                laidOut.append((.image(icon), leadingGap))
                if !token.text.isEmpty {
                    laidOut.append((.text(NSAttributedString(string: token.text, attributes: attributes)), 3))
                }
            } else if !token.text.isEmpty {
                laidOut.append((.text(NSAttributedString(string: token.text, attributes: attributes)), leadingGap))
            }
            if token.locked, let lock = symbol("lock.fill") {
                laidOut.append((.image(lock), 2))
            }
        }

        let height: CGFloat = 18
        let width = laidOut.reduce(0) { $0 + $1.gap + $1.piece.size.width }
        guard width > 0 else { return NSImage(size: NSSize(width: 1, height: height)) }

        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for (piece, gap) in laidOut {
                x += gap
                let size = piece.size
                let y = (height - size.height) / 2
                switch piece {
                case let .image(symbolImage):
                    symbolImage.draw(in: NSRect(x: x, y: y, width: size.width, height: size.height))
                case let .text(string):
                    string.draw(at: NSPoint(x: x, y: y))
                }
                x += size.width
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
