import AppKit
import SwiftUI

@MainActor
enum CaptureSuite {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--capture"), idx + 1 < args.count else {
            return false
        }
        let outputDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
        do {
            try captureAll(to: outputDir)
            NSApplication.shared.terminate(nil)
            exit(0)
        } catch {
            fputs("Capture failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func captureAll(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let now = Date()
        let store = UsageStore.preview(
            states: [
                "codex": .loaded(ProviderUsage(
                    fiveHour: UsageWindow(usedPercent: 21, resetsAt: now.addingTimeInterval(4 * 3600 + 6 * 60)),
                    weekly: UsageWindow(usedPercent: 53, resetsAt: now.addingTimeInterval(4 * 86400 + 18 * 3600)),
                    planLabel: "Plus"
                )),
                "antigravity": .loaded(ProviderUsage(
                    fiveHour: UsageWindow(usedPercent: 8, resetsAt: now.addingTimeInterval(54 * 60)),
                    weekly: UsageWindow(usedPercent: 81, resetsAt: now.addingTimeInterval(2 * 86400 + 17 * 3600)),
                    modelWeekly: [.init(title: "Claude / GPT weekly", window: UsageWindow(usedPercent: 0, resetsAt: nil))],
                    windowLabelPrefix: "Gemini ",
                    modelFiveHour: [.init(title: "Claude / GPT 5-hour", window: UsageWindow(usedPercent: 0, resetsAt: nil))]
                )),
            ],
            lastUpdated: now
        )

        let prevHidden = AppSettings.shared.hiddenProviderIDs
        AppSettings.shared.hiddenProviderIDs = ["claude", "opencode"]
        defer { AppSettings.shared.hiddenProviderIDs = prevHidden }

        // 1. Popover
        let popoverView = MenuView(store: store)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .environment(\.colorScheme, .dark)
        try renderPNG(popoverView, width: 320, to: dir.appendingPathComponent("popover.png"))

        // 2. Menu bar strip
        let tokens = [
            MenuBarLabel.Token(logoResource: "codex", text: "21%", locked: false),
            MenuBarLabel.Token(logoResource: "antigravity", text: "8%", locked: false),
        ]
        let labelImage = MenuBarLabel.image(tokens: tokens)
        let menuBarView = HStack {
            Image(nsImage: labelImage)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(white: 0.14))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(8)
        .background(Color(white: 0.08))
        .environment(\.colorScheme, .dark)
        try renderPNG(menuBarView, width: nil, to: dir.appendingPathComponent("menubar.png"))

        // 3. Settings
        let settingsView = SettingsView()
            .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
            .environment(\.colorScheme, .dark)
        try renderPNG(settingsView, width: 360, fill: NSColor(white: 0.118, alpha: 1), to: dir.appendingPathComponent("settings.png"))

        print("Captured popover.png, menubar.png, settings.png to \(dir.path)")
    }

    private static func renderPNG<V: View>(_ view: V, width: CGFloat?, fill: NSColor? = nil, to url: URL) throws {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let fitting = hosting.fittingSize
        let size = NSSize(width: width ?? fitting.width, height: fitting.height)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(size.width * scale)),
            pixelsHigh: Int(ceil(size.height * scale)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "CaptureSuite", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let fill {
            fill.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CaptureSuite", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try data.write(to: url)
    }
}
