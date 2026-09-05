import CodexMonitorCore
import SwiftUI

struct CacheMetricView: View {
    var label = "缓存命中率"
    let usage: TokenUsage?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(UsageFormatters.cacheRate(usage))
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(UsageFormatters.cacheExplanation(usage))
        .accessibilityElement(children: .combine)
        .accessibilityHint(UsageFormatters.cacheExplanation(usage))
    }
}

struct DataQualityNote: View {
    let sessions: [SessionRecord]
    var body: some View {
        let incomplete = sessions.filter { !$0.distributionIsComplete }
        let snapshots = sessions.contains { $0.usagePoints.contains { $0.attribution != nil } }
        if !incomplete.isEmpty || snapshots {
            Text("部分历史尚未归属到日期或模型；累计保留，趋势仅展示可归属记录。" +
                 (incomplete.isEmpty ? "" : " 待核对 / 补齐：\(incomplete.count) 个任务。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SourceIntegrityNote: View {
    let issues: [String]
    var body: some View {
        if !issues.isEmpty {
            Label("有 \(issues.count) 项来源待核对，当前统计可能不完整。", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(MonitorTheme.warning)
                .help(issues.prefix(5).joined(separator: "\n"))
        }
    }
}
