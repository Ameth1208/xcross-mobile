// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import SwiftUI

struct XCrossRefreshEventRow: View {
    let event: XCrossRefreshEvent

    private var symbol: String {
        switch event.state {
        case .verified: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .pending, .interrupted: return "clock.fill"
        case .started: return "arrow.clockwise.circle"
        }
    }

    private var color: Color {
        switch event.state {
        case .verified: return .green
        case .failed: return .orange
        case .pending, .interrupted: return .secondary
        case .started: return .blue
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol).foregroundStyle(color).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.appName).font(.subheadline.weight(.medium))
                Text(event.message).font(.caption).foregroundStyle(.secondary)
                Text(event.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
