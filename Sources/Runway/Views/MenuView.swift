import SwiftUI

struct MenuView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow

    private var visibleProviders: [any UsageProvider] {
        store.providers.filter { settings.isVisible($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text("Runway").font(.headline)
                Spacer(minLength: 8)
                Button { openSettings() } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(PopoverActionButtonStyle())
                .help("Settings")
                .keyboardShortcut(",", modifiers: .command)
                Button {
                    Task { await store.refresh(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(PopoverActionButtonStyle())
                .disabled(store.isRefreshing)
                .help("Refresh now")
                .keyboardShortcut("r", modifiers: .command)
            }

            if visibleProviders.isEmpty {
                Text("All providers hidden — enable them in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(visibleProviders, id: \.id) { provider in
                    ProviderCardView(provider: provider,
                                     state: store.state(for: provider),
                                     showResetCountdown: settings.showResetCountdown)
                }
            }

            Divider()

            HStack(alignment: .center) {
                Text(footerText)
                Spacer(minLength: 8)
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(PopoverActionButtonStyle(horizontalPadding: 8, verticalPadding: 3))
                    .help("Quit Runway")
                    .keyboardShortcut("q", modifiers: .command)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 320)
        .onAppear { Task { await store.refresh() } }
    }

    private func openSettings() {
        openWindow(id: SettingsWindow.id)
        NSApp.activate()
    }

    private var footerText: String {
        guard let updated = store.lastUpdated else { return "Updating…" }
        return "Updated \(updated.formatted(date: .omitted, time: .shortened))"
    }
}

private struct PopoverActionButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 0
    var verticalPadding: CGFloat = 0
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .foregroundStyle(isHovered || configuration.isPressed ? .primary : .secondary)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.08 : 0)))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { isHovered = $0 }
    }
}
