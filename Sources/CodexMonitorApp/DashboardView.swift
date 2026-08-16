import AppKit
import Charts
import CodexMonitorCore
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var model: MonitorViewModel
    @State private var range = 7
    @State private var selectedSessionID: String?

    private var visibleDaily: [DailyUsage] { Array(model.snapshot.daily.suffix(range)) }
    private var selectedSession: SessionRecord? {
        model.snapshot.sessions.first { $0.id == selectedSessionID } ?? model.snapshot.currentSession
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedSessionID) {
                Section("最近对话") {
                    ForEach(model.snapshot.sessions.prefix(80)) { session in
                        SessionRow(session: session)
                            .tag(session.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    dashboardHeader
                    usageChart
                    summaryStrip
                    if let session = selectedSession { SessionDetailView(session: session) }
                }
                .padding(30)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .task { model.start() }
    }

    private var dashboardHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("用量详情")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text("仅统计本机 Codex 活动，Token 总量不会换算成额度。")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("时间范围", selection: $range) {
                Text("7 天").tag(7)
                Text("14 天").tag(14)
                Text("30 天").tag(30)
            }
            .pickerStyle(.segmented)
            .frame(width: 230)
            Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                .disabled(model.isRefreshing)
        }
    }

    private var usageChart: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("每日 Token", classification: "安装后精确")
            Chart(visibleDaily) { item in
                BarMark(
                    x: .value("日期", item.date, unit: .day),
                    y: .value("Token", item.usage.total)
                )
                .foregroundStyle(MonitorTheme.accent.opacity(0.72))
                .cornerRadius(3)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let count = value.as(Int64.self) { Text(UsageFormatters.compactTokens(count)) }
                    }
                }
            }
            .frame(height: 220)
        }
    }

    private var summaryStrip: some View {
        let combined = visibleDaily.reduce(TokenUsage.zero) { $0 + $1.usage }
        return HStack(spacing: 0) {
            SummaryMetric(label: "总计", value: UsageFormatters.compactTokens(combined.total))
            Divider().frame(height: 38)
            SummaryMetric(label: "输入", value: UsageFormatters.compactTokens(combined.input))
            Divider().frame(height: 38)
            SummaryMetric(label: "缓存", value: UsageFormatters.compactTokens(combined.cached))
            Divider().frame(height: 38)
            SummaryMetric(label: "输出", value: UsageFormatters.compactTokens(combined.output))
            Divider().frame(height: 38)
            SummaryMetric(label: "推理", value: UsageFormatters.compactTokens(combined.reasoning))
        }
        .padding(.vertical, 15)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct SessionRow: View {
    let session: SessionRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.project).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Text(UsageFormatters.compactTokens(session.total.total))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text(session.model ?? "模型不可用")
                Spacer()
                Text(session.updatedAt, style: .relative)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }
}

private struct SessionDetailView: View {
    let session: SessionRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    SectionLabel("所选对话", classification: "真实数据")
                    Text(session.project)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                }
                Spacer()
                Text(session.model ?? "模型不可用")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                TokenMetric(label: "总计", value: session.total.total)
                TokenMetric(label: "输入", value: session.total.input)
                TokenMetric(label: "缓存", value: session.total.cached)
                TokenMetric(label: "输出", value: session.total.output)
                TokenMetric(label: "推理", value: session.total.reasoning)
            }
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                detailRow("开始时间", session.startedAt.formatted(date: .abbreviated, time: .shortened))
                detailRow("更新时间", session.updatedAt.formatted(date: .abbreviated, time: .shortened))
                detailRow("上下文压缩", "\(session.compactionCount) 次")
                if let fraction = session.contextFraction {
                    detailRow("当前上下文", fraction.formatted(.percent.precision(.fractionLength(0))) + " · 根据最近一次请求输入推算")
                } else {
                    detailRow("当前上下文", "不可用")
                }
            }
            let diagnostics = DiagnosticsEngine.analyze(session)
            if !diagnostics.isEmpty {
                Divider()
                SectionLabel("使用建议", classification: "衍生数据")
                ForEach(diagnostics) { item in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline.weight(.semibold))
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "lightbulb.min").foregroundStyle(MonitorTheme.warning)
                    }
                }
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
        .font(.subheadline)
    }
}

private struct SummaryMetric: View {
    let label: String
    let value: String
    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 18, weight: .bold, design: .monospaced))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
