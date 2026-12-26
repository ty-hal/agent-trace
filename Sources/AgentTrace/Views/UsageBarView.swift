import AppKit

final class UsageBarView: NSView {
    private let fraction: CGFloat
    private let tintColor: NSColor

    init(compact: Bool = false, title: String, window: UsageWindow?, showResetCountdown: Bool = true, resetStyle: ResetTimeStyle = .time) {
        self.fraction = CGFloat(window?.clampedFraction ?? 0)
        self.tintColor = window.map { Self.tint(forUsedPercent: $0.usedPercent) } ?? .controlAccentColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = makeLabel(title, font: .systemFont(ofSize: 12), color: .labelColor)
        let barView = ProgressBarTrackView(fraction: fraction, tintColor: tintColor)
        let detailLabel = makeDetailLabel(compact: compact, window: window, showResetCountdown: showResetCountdown, resetStyle: resetStyle)

        let stack: NSStackView
        if compact {
            let row = NSStackView(views: [titleLabel, NSView(), detailLabel])
            row.alignment = .firstBaseline
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack = NSStackView(views: [row, barView])
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            stack = NSStackView(views: [titleLabel, barView, detailLabel])
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            barView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            barView.heightAnchor.constraint(equalToConstant: 6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func makeDetailLabel(compact: Bool, window: UsageWindow?, showResetCountdown: Bool, resetStyle: ResetTimeStyle) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false

        let baseFont = NSFont.systemFont(ofSize: 11.5)
        let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        let attr = NSMutableAttributedString()

        if let window {
            attr.append(NSAttributedString(
                string: "\(Int(window.usedPercent.rounded()))%",
                attributes: [.font: monoFont, .foregroundColor: NSColor.labelColor]
            ))
            attr.append(NSAttributedString(
                string: " used",
                attributes: [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]
            ))
            if showResetCountdown, let reset = resetCountdown(window.resetsAt) {
                var suffix = " · \(reset)"
                if let clock = resetClockTime(window.resetsAt, style: resetStyle) {
                    if compact {
                        label.toolTip = "\(reset) (\(clock))"
                        label.setAccessibilityHelp(label.toolTip)
                    } else {
                        suffix += " (\(clock))"
                    }
                }
                attr.append(NSAttributedString(
                    string: suffix,
                    attributes: [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]
                ))
            }
        } else {
            attr.append(NSAttributedString(
                string: "No data",
                attributes: [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]
            ))
        }

        label.attributedStringValue = attr
        return label
    }

    /// Thresholds use the rounded value the label shows, so "50% used" is never green.
    static func tint(forUsedPercent percent: Double) -> NSColor {
        switch percent.rounded() {
        case ..<50: return .systemGreen
        case ..<75: return .systemYellow
        case ..<90: return .systemOrange
        default: return .systemRed
        }
    }
}

private final class ProgressBarTrackView: NSView {
    private let fraction: CGFloat
    private let tintColor: NSColor

    init(fraction: CGFloat, tintColor: NSColor) {
        self.fraction = min(max(fraction, 0), 1)
        self.tintColor = tintColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        let fillWidth = max(bounds.height, bounds.width * fraction)
        if fraction > 0 || fillWidth > 0 {
            let width = fraction > 0 ? fillWidth : bounds.height * 0.65
            let fillRect = NSRect(x: bounds.minX, y: bounds.minY, width: min(width, bounds.width), height: bounds.height)
            tintColor.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
        }
    }
}
