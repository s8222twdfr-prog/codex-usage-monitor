import Charts
import CodexMonitorCore
import SwiftUI

struct QuotaPlanningDashboard: View {
    let plan: QuotaUsagePlan?

    var body: some View {
        if let plan {
            VStack(alignment: .leading, spacing: 22) {
                statusBanner(plan)
                HStack(spacing: 12) {
                    PlanMetricCard(title: "周期已用", value: UsageFormatters.percent(plan.actualUsedPercent), detail: "Codex 真实额度")
                    PlanMetricCard(title: "当前计划", value: UsageFormatters.percent(plan.plannedUsedPercent), detail: "按周期时间均匀分配")
                    PlanMetricCard(
                        title: plan.paceDifference > 0 ? "快于计划" : "计划余裕",
                        value: UsageFormatters.percent(abs(plan.paceDifference)),
                        detail: "累计偏差 · 百分点",
                        color: statusColor(plan.status)
                    )
                    PlanMetricCard(
                        title: "动态日预算",
                        value: UsageFormatters.percent(plan.dynamicDailyPercent),
                        detail: "剩余时间每 24 小时"
                    )
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("每日额度消耗", classification: "固定参考 \(UsageFormatters.percent(plan.nominalDailyPercent)) · 日归属为衍生")
                    DailyQuotaPlanChart(plan: plan)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("累计节奏", classification: "实际累计 vs 均匀计划")
                    CumulativeQuotaPlanChart(plan: plan)
                }

                Text("额度累计百分比与重置时间直接来自 Codex。单日消耗由相邻额度采样差值推算；跨越周期日边界的长任务可能全部归入下一次采样所在区段。动态预算和周期末预测属于衍生数据。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        } else {
            ContentUnavailableView(
                "用量规划暂不可用",
                systemImage: "gauge.with.dots.needle.33percent",
                description: Text("需要 Codex 提供有效的每周额度、重置时间和本地额度采样。")
            )
            .frame(minHeight: 420)
        }
    }

    private func statusBanner(_ plan: QuotaUsagePlan) -> some View {
        HStack(spacing: 14) {
            Image(systemName: statusIcon(plan.status))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(statusColor(plan.status))
                .frame(width: 38, height: 38)
                .background(statusColor(plan.status).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle(plan.status)).font(.headline)
                Text(statusDetail(plan)).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if let projected = plan.projectedFinalPercent {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("预计周期末").font(.caption).foregroundStyle(.secondary)
                    Text(UsageFormatters.percent(projected))
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                }
            }
        }
        .padding(16)
        .background(statusColor(plan.status).opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(statusColor(plan.status).opacity(0.18)))
    }

    private func statusDetail(_ plan: QuotaUsagePlan) -> String {
        if plan.paceDifference > 0 {
            return "累计比均匀计划多 \(UsageFormatters.percent(plan.paceDifference))；本周期日已用 \(UsageFormatters.percent(plan.currentDayUsedPercent))。"
        }
        return "累计比均匀计划少 \(UsageFormatters.percent(abs(plan.paceDifference)))；当前节奏保有余裕。"
    }
}

private struct PlanMetricCard: View {
    let title: String
    let value: String
    let detail: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
            Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 11))
    }
}

private struct DailyQuotaPlanChart: View {
    let plan: QuotaUsagePlan
    @State private var hoveredDay: Int?

    private var hovered: QuotaPlanDay? { plan.days.first { $0.id == hoveredDay } }
    private var yMaximum: Double {
        max(20, max((plan.days.compactMap(\.actualPercent).max() ?? 0) * 1.2, plan.nominalDailyPercent * 1.35))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Chart {
                ForEach(plan.days) { day in
                    if let actual = day.actualPercent {
                        BarMark(
                            x: .value("周期日", day.index),
                            y: .value("额度消耗", actual)
                        )
                        .foregroundStyle(day.isCurrent ? statusColor(plan.status) : MonitorTheme.accent.opacity(0.72))
                        .cornerRadius(4)
                    }
                }
                RuleMark(y: .value("每日参考", plan.nominalDailyPercent))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                    .foregroundStyle(.secondary)
            }
            .chartYScale(domain: 0...yMaximum)
            .chartXAxis {
                AxisMarks(values: plan.days.map(\.index)) { value in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let day = value.as(Int.self) { Text("第\(day)天") }
                    }
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let percent = value.as(Double.self) { Text(UsageFormatters.percent(percent)) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                            guard let anchor = proxy.plotFrame else { return }
                            let frame = geometry[anchor]
                            let x = gesture.location.x - frame.origin.x
                            guard x >= 0, x <= frame.width, let day: Int = proxy.value(atX: x) else {
                                hoveredDay = nil
                                return
                            }
                            hoveredDay = plan.days.min(by: { abs($0.index - day) < abs($1.index - day) })?.id
                        }.onEnded { _ in hoveredDay = nil })
                }
            }
            if let hovered {
                PlanHoverCard(
                    title: "第 \(hovered.index) 天",
                    primary: "实际 \(hovered.actualPercent.map(UsageFormatters.percent) ?? "尚未开始")",
                    secondary: "参考 \(UsageFormatters.percent(hovered.plannedPercent))",
                    footer: "\(hovered.start.formatted(date: .abbreviated, time: .shortened)) – \(hovered.end.formatted(date: .abbreviated, time: .shortened))"
                )
            }
        }
        .frame(height: 240)
    }
}

private struct CumulativeQuotaPlanChart: View {
    let plan: QuotaUsagePlan
    @State private var hoveredDay: Int?

    private var hovered: QuotaPlanDay? { plan.days.first { $0.id == hoveredDay } }
    private var yMaximum: Double {
        max(100, plan.actualUsedPercent * 1.08)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Chart {
                ForEach(plan.days) { day in
                    LineMark(
                        x: .value("周期日", day.index),
                        y: .value("均匀计划", day.cumulativePlannedPercent),
                        series: .value("序列", "均匀计划")
                    )
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(.secondary)

                    if let actual = day.cumulativeActualPercent {
                        LineMark(
                            x: .value("周期日", day.index),
                            y: .value("实际累计", actual),
                            series: .value("序列", "实际累计")
                        )
                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(statusColor(plan.status))
                        PointMark(x: .value("周期日", day.index), y: .value("实际累计", actual))
                            .foregroundStyle(statusColor(plan.status))
                    }
                }
            }
            .chartYScale(domain: 0...yMaximum)
            .chartXAxis {
                AxisMarks(values: plan.days.map(\.index)) { value in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let day = value.as(Int.self) { Text("第\(day)天") }
                    }
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let percent = value.as(Double.self) { Text(UsageFormatters.percent(percent)) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                            guard let anchor = proxy.plotFrame else { return }
                            let frame = geometry[anchor]
                            let x = gesture.location.x - frame.origin.x
                            guard x >= 0, x <= frame.width, let day: Int = proxy.value(atX: x) else {
                                hoveredDay = nil
                                return
                            }
                            hoveredDay = plan.days.min(by: { abs($0.index - day) < abs($1.index - day) })?.id
                        }.onEnded { _ in hoveredDay = nil })
                }
            }
            if let hovered {
                PlanHoverCard(
                    title: "第 \(hovered.index) 天累计",
                    primary: "实际 \(hovered.cumulativeActualPercent.map(UsageFormatters.percent) ?? "尚未开始")",
                    secondary: "计划 \(UsageFormatters.percent(hovered.cumulativePlannedPercent))",
                    footer: hovered.isCurrent ? "当前周期日" : "周期进度"
                )
            }
        }
        .frame(height: 240)
    }
}

private struct PlanHoverCard: View {
    let title: String
    let primary: String
    let secondary: String
    let footer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            Text(primary).font(.caption.monospacedDigit())
            Text(secondary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(footer).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

private func statusColor(_ status: QuotaPlanStatus) -> Color {
    switch status {
    case .onTrack: MonitorTheme.healthy
    case .caution: MonitorTheme.warning
    case .critical: MonitorTheme.critical
    }
}

private func statusTitle(_ status: QuotaPlanStatus) -> String {
    switch status {
    case .onTrack: "用量节奏安全"
    case .caution: "用量略快于计划"
    case .critical: "用量明显快于计划"
    }
}

private func statusIcon(_ status: QuotaPlanStatus) -> String {
    switch status {
    case .onTrack: "checkmark.circle.fill"
    case .caution: "exclamationmark.circle.fill"
    case .critical: "exclamationmark.triangle.fill"
    }
}
