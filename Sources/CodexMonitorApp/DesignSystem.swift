import CodexMonitorCore
import SwiftUI

enum MonitorTheme {
    static let accent = Color(red: 0.20, green: 0.49, blue: 0.96)
    static let healthy = Color(red: 0.20, green: 0.68, blue: 0.48)
    static let warning = Color(red: 0.94, green: 0.63, blue: 0.17)
    static let critical = Color(red: 0.91, green: 0.29, blue: 0.28)
    static let graphite = Color(red: 0.16, green: 0.17, blue: 0.19)

    static func quotaColor(_ remaining: Double) -> Color {
        if remaining <= 10 { return critical }
        if remaining <= 25 { return warning }
        return healthy
    }
}

struct SectionLabel: View {
    let title: String
    let classification: String?

    init(_ title: String, classification: String? = nil) {
        self.title = title
        self.classification = classification
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(.secondary)
            if let classification {
                Text(classification)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }
}

struct TokenMetric: View {
    let label: String
    let value: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(UsageFormatters.compactTokens(value))
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .contentTransition(.numericText())
                .help(UsageFormatters.exactTokens(value))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
