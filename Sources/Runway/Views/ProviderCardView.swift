import SwiftUI

struct ProviderCardView: View {
    let provider: any UsageProvider
    let state: ProviderState
    var showResetCountdown = true

    var body: some View {
        GroupBox {
            switch state {
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading…").foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)

            case let .loaded(usage):
                VStack(spacing: 10) {
                    UsageBarView(title: usage.windowLabelPrefix + "5-hour", window: usage.fiveHour, showResetCountdown: showResetCountdown)
                    UsageBarView(title: usage.windowLabelPrefix + "Weekly", window: usage.weekly, showResetCountdown: showResetCountdown, resetStyle: .weekday)
                    ForEach(Array(usage.modelFiveHour.enumerated()), id: \.offset) { _, scoped in
                        UsageBarView(title: scoped.title, window: scoped.window, showResetCountdown: showResetCountdown)
                    }
                    ForEach(Array(usage.modelWeekly.enumerated()), id: \.offset) { _, scoped in
                        UsageBarView(title: scoped.title, window: scoped.window, showResetCountdown: showResetCountdown, resetStyle: .weekday)
                    }
                    if let monthly = usage.monthly {
                        UsageBarView(title: "Monthly", window: monthly, showResetCountdown: showResetCountdown, resetStyle: .date)
                    }
                }
                .padding(.top, 2)

            case let .failed(message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        } label: {
            HStack(spacing: 6) {
                Logo.image(provider.logoResource)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(.primary)
                Text(provider.displayName)
                    .font(.headline)
                Spacer(minLength: 8)
                if case let .loaded(usage) = state, let plan = usage.planLabel {
                    Text(plan)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
    }
}
