import Charts
import CodexMonitorCore
import SwiftUI

struct DateUsageChart: View {
    let data: [DailyUsage]
    let metric: UsageMetric
    var compact = false

    @State private var hoveredID: Date?

    private var hovered: DailyUsage? { data.first { $0.id == hoveredID } }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Chart {
                ForEach(data) { item in
                    BarMark(
                        x: .value("日期", item.date, unit: .day),
                        y: .value(metric.label, metric.value(in: item.usage))
                    )
                    .foregroundStyle(
                        hoveredID == nil || hoveredID == item.id
                            ? MonitorTheme.accent.opacity(Calendar.current.isDateInToday(item.date) ? 1 : 0.68)
                            : MonitorTheme.accent.opacity(0.22)
                    )
                    .cornerRadius(compact ? 2 : 4)
                }

                if let hovered {
                    RuleMark(x: .value("选中日期", hovered.date, unit: .day))
                        .foregroundStyle(MonitorTheme.accent.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXAxis {
                if !compact {
                    AxisMarks(values: .automatic(desiredCount: min(data.count, 7))) { value in
                        AxisGridLine().foregroundStyle(.quaternary)
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
            }
            .chartYAxis {
                if !compact {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine().foregroundStyle(.quaternary)
                        AxisValueLabel {
                            if let count = value.as(Int64.self) { Text(UsageFormatters.compactTokens(count)) }
                        }
                    }
                }
            }
            .chartOverlay { proxy in hoverOverlay(proxy: proxy) }

            if let hovered {
                UsageHoverCard(
                    title: hovered.date.formatted(date: .abbreviated, time: .omitted),
                    usage: hovered.usage,
                    metric: metric,
                    footer: "\(hovered.sessionCount) 个任务",
                    compact: compact
                )
                .padding(compact ? 4 : 8)
                .allowsHitTesting(false)
                .zIndex(2)
            }
        }
        .frame(height: compact ? 76 : 230)
        .accessibilityLabel("按日期统计的 \(metric.label) Token 图表")
    }

    private func hoverOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        guard let anchor = proxy.plotFrame else { return }
                        let frame = geometry[anchor]
                        let x = location.x - frame.origin.x
                        guard x >= 0, x <= frame.width, let date: Date = proxy.value(atX: x) else {
                            hoveredID = nil
                            return
                        }
                        hoveredID = data.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.id
                    case .ended:
                        hoveredID = nil
                    }
                }
        }
    }
}

struct ProjectUsageChart: View {
    let data: [ProjectUsageSlice]
    let metric: UsageMetric
    var compact = false

    @State private var hoveredID: String?

    private var visibleData: [ProjectUsageSlice] { Array(data.prefix(compact ? 5 : 10)) }
    private var hovered: ProjectUsageSlice? { visibleData.first { $0.id == hoveredID } }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Chart {
                ForEach(visibleData) { item in
                    BarMark(
                        x: .value(metric.label, metric.value(in: item.usage)),
                        y: .value("项目", item.name)
                    )
                    .foregroundStyle(
                        hoveredID == nil || hoveredID == item.id
                            ? MonitorTheme.teal.opacity(0.78)
                            : MonitorTheme.teal.opacity(0.22)
                    )
                    .cornerRadius(4)
                }

                if let hovered {
                    RuleMark(y: .value("选中项目", hovered.name))
                        .foregroundStyle(MonitorTheme.teal.opacity(0.45))
                }
            }
            .chartXAxis {
                if !compact {
                    AxisMarks(position: .bottom) { value in
                        AxisGridLine().foregroundStyle(.quaternary)
                        AxisValueLabel {
                            if let count = value.as(Int64.self) { Text(UsageFormatters.compactTokens(count)) }
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisValueLabel {
                        if let name = value.as(String.self) {
                            Text(name).lineLimit(1).font(compact ? .caption2 : .caption)
                        }
                    }
                }
            }
            .chartOverlay { proxy in hoverOverlay(proxy: proxy) }

            if let hovered {
                UsageHoverCard(
                    title: hovered.name,
                    usage: hovered.usage,
                    metric: metric,
                    footer: "\(hovered.sessionCount) 个任务 · \(UsageFormatters.cost(hovered.cost))",
                    compact: compact
                )
                .padding(compact ? 4 : 8)
                .allowsHitTesting(false)
                .zIndex(2)
            }
        }
        .frame(height: compact ? max(90, CGFloat(visibleData.count) * 24) : max(230, CGFloat(visibleData.count) * 32))
        .accessibilityLabel("按项目统计的 \(metric.label) Token 图表")
    }

    private func hoverOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        guard let anchor = proxy.plotFrame else { return }
                        let frame = geometry[anchor]
                        let y = location.y - frame.origin.y
                        guard y >= 0, y <= frame.height, let name: String = proxy.value(atY: y) else {
                            hoveredID = nil
                            return
                        }
                        hoveredID = visibleData.first { $0.name == name }?.id
                    case .ended:
                        hoveredID = nil
                    }
                }
        }
    }
}

struct BreakdownUsageChart: View {
    let data: [UsageBreakdownSlice]
    let metric: UsageMetric
    let dimension: UsageBreakdownDimension

    @State private var hoveredID: String?

    private var visibleData: [UsageBreakdownSlice] { Array(data.prefix(10)) }
    private var hovered: UsageBreakdownSlice? { visibleData.first { $0.id == hoveredID } }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Chart {
                ForEach(Array(visibleData.enumerated()), id: \.element.id) { index, item in
                    BarMark(
                        x: .value(metric.label, metric.value(in: item.usage)),
                        y: .value(dimension == .model ? "模型" : "推理强度", item.label)
                    )
                    .foregroundStyle(color(for: item, index: index).opacity(hoveredID == nil || hoveredID == item.id ? 0.82 : 0.22))
                    .cornerRadius(5)
                }
                if let hovered {
                    RuleMark(y: .value("选中分类", hovered.label))
                        .foregroundStyle(color(for: hovered, index: visibleData.firstIndex(of: hovered) ?? 0).opacity(0.45))
                }
            }
            .chartXAxis {
                AxisMarks(position: .bottom) { value in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let count = value.as(Int64.self) { Text(UsageFormatters.compactTokens(count)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisValueLabel {
                        if let name = value.as(String.self) {
                            Text(name).font(.caption.weight(.medium)).lineLimit(1)
                        }
                    }
                }
            }
            .chartOverlay { proxy in hoverOverlay(proxy: proxy) }

            if let hovered {
                UsageHoverCard(
                    title: hovered.label,
                    usage: hovered.usage,
                    metric: metric,
                    footer: "\(hovered.sessionCount) 个任务 · \(UsageFormatters.cost(hovered.cost))",
                    compact: false
                )
                .padding(8)
                .allowsHitTesting(false)
                .zIndex(2)
            }
        }
        .frame(height: max(230, CGFloat(visibleData.count) * 38))
        .accessibilityLabel("按\(dimension == .model ? "模型" : "推理强度")统计的 \(metric.label) Token 图表")
    }

    private func hoverOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        guard let anchor = proxy.plotFrame else { return }
                        let frame = geometry[anchor]
                        let y = location.y - frame.origin.y
                        guard y >= 0, y <= frame.height, let label: String = proxy.value(atY: y) else {
                            hoveredID = nil
                            return
                        }
                        hoveredID = visibleData.first { $0.label == label }?.id
                    case .ended:
                        hoveredID = nil
                    }
                }
        }
    }

    private func color(for item: UsageBreakdownSlice, index: Int) -> Color {
        if dimension == .model {
            switch item.id {
            case "gpt-5.6-sol": return MonitorTheme.accent
            case "gpt-5.6-terra": return MonitorTheme.teal
            case "gpt-5.6-luna": return MonitorTheme.violet
            case "codex-auto-review": return .secondary
            default: return [MonitorTheme.accent, MonitorTheme.teal, MonitorTheme.violet][index % 3]
            }
        }
        switch item.id {
        case "low": return MonitorTheme.teal
        case "medium", "mid": return MonitorTheme.accent
        case "high": return MonitorTheme.violet
        case "xhigh", "extra_high": return MonitorTheme.warning
        case "max": return MonitorTheme.critical
        case "ultra": return Color(red: 0.85, green: 0.28, blue: 0.62)
        default: return .secondary
        }
    }
}

private struct UsageHoverCard: View {
    let title: String
    let usage: TokenUsage
    let metric: UsageMetric
    let footer: String
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Text("\(metric.label) \(UsageFormatters.exactTokens(metric.value(in: usage)))")
                .font(.caption.monospacedDigit())
            Text("输入 \(UsageFormatters.exactTokens(usage.input)) · 缓存 \(UsageFormatters.exactTokens(usage.cached))")
                .font(.caption2.monospacedDigit())
            Text("缓存命中率 \(UsageFormatters.cacheRate(usage))")
                .help(UsageFormatters.cacheExplanation(usage))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            if !compact {
                Text("输出 \(UsageFormatters.exactTokens(usage.output)) · 推理 \(UsageFormatters.exactTokens(usage.reasoning))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(footer).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(compact ? 7 : 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}
