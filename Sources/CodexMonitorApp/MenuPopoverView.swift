import Charts
import CodexMonitorCore
import SwiftUI

struct MenuPopoverView: View {
    @EnvironmentObject private var model: MonitorViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false

    var body: some View {
        Group {
            if !hasCompletedOnboarding {
                OnboardingView(hasCompletedOnboarding: $hasCompletedOnboarding)
            } else {
                monitorContent
            }
        }
        .frame(width: 374)
        .task { if hasCompletedOnboarding { model.start() } }
    }

    private var monitorContent: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SourceIntegrityNote(issues: model.snapshot.indexingIssues)
                    quotaSection
                    if model.showUsagePlan, let plan = model.quotaPlan {
                        usagePlanSection(plan)
                    }
                    if let session = model.currentSession { currentSession(session) }
                    else { unavailableSection(title: "当前对话", message: "尚未索引到 Codex 对话。") }
                    usageDetailSection
                    diagnosticsSection
                }
                .padding(18)
            }
            Divider()
            footer
        }
        .frame(height: 690)
    }

    private var header: some View {
        HStack(spacing: 10) {
            TokenRingMark()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text("Codex 用量监控").font(.headline)
                Text(model.isRefreshing
                     ? (model.snapshot.sessions.isEmpty ? "首次建立本地索引…" : "正在同步新增记录…")
                     : "本地统计 · 不调用 API")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(model.isRefreshing ? 360 : 0))
            }
            .buttonStyle(.plain)
            .disabled(model.isRefreshing)
            .help("刷新")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(.regularMaterial)
    }

    private var quotaSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("每周额度", classification: "真实数据")
            WeeklyQuotaView(quota: model.currentQuota)
            if let recorded = model.snapshot.quotaByKind[.weekly] {
                Text("额度记录：" + recorded.capturedAt.formatted(date: .abbreviated, time: .shortened) + (model.currentQuota == nil ? " · 等待新周期数据" : ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func usagePlanSection(_ plan: QuotaUsagePlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            SectionLabel("本周期节奏", classification: "真实累计 · 衍生计划")
            HStack(spacing: 16) {
                planMetric("已用", plan.actualUsedPercent)
                planMetric("计划", plan.plannedUsedPercent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.paceDifference > 0 ? "快于计划" : "计划余裕")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(UsageFormatters.percent(abs(plan.paceDifference)))
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .foregroundStyle(planStatusColor(plan.status))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(planStatusColor(plan.status).opacity(0.78))
                        .frame(width: geometry.size.width * min(plan.actualUsedPercent / 100, 1))
                    Rectangle()
                        .fill(.primary.opacity(0.7))
                        .frame(width: 2, height: 12)
                        .offset(x: geometry.size.width * min(plan.plannedUsedPercent / 100, 1) - 1)
                }
            }
            .frame(height: 8)
            HStack {
                Text("本周期日 \(UsageFormatters.percent(plan.currentDayUsedPercent)) / 参考 \(UsageFormatters.percent(plan.nominalDailyPercent))")
                Spacer()
                Text("动态建议 \(UsageFormatters.percent(plan.dynamicDailyPercent)) / 24h")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func planMetric(_ label: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(UsageFormatters.percent(value))
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func planStatusColor(_ status: QuotaPlanStatus) -> Color {
        switch status {
        case .onTrack: MonitorTheme.healthy
        case .caution: MonitorTheme.warning
        case .critical: MonitorTheme.critical
        }
    }

    private func currentSession(_ session: SessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            HStack {
                SectionLabel("当前对话", classification: session.isRunning ? "运行中" : "最近活跃")
                Spacer()
                if model.currentSessionCandidates.count > 1 {
                    Menu {
                        if model.isCurrentSessionPinned {
                            Button("自动选择最近活跃对话") {
                                model.useAutomaticCurrentSession()
                            }
                            Divider()
                        }
                        ForEach(model.currentSessionCandidates.prefix(12)) { candidate in
                            Button {
                                model.selectCurrentSession(candidate.id)
                            } label: {
                                if candidate.id == session.id {
                                    Label(candidate.conversationLabel, systemImage: "checkmark")
                                } else {
                                    Text(candidate.conversationLabel)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .help("切换当前对话")
                }
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(UsageFormatters.compactTokens(session.total.total))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .help(UsageFormatters.exactTokens(session.total.total))
                    Text("Token · \(session.project)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(session.conversationLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                if let modelName = session.model {
                    Text(session.modelIsInferred ? "\(modelName) · 推断" : modelName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                TokenMetric(label: "输入", value: session.total.input)
                TokenMetric(label: "缓存", value: session.total.cached)
                TokenMetric(label: "输出", value: session.total.output)
                TokenMetric(label: "推理", value: session.total.reasoning)
            }
            if model.showCost {
                let estimate = PricingCatalog.estimate(session: session)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("API 等值成本").font(.caption).foregroundStyle(.secondary)
                        Text(UsageFormatters.cost(estimate))
                            .font(.system(size: 18, weight: .semibold, design: .monospaced))
                    }
                    Spacer()
                    if estimate.isPartial {
                        Text("含未计价用量").font(.caption2).foregroundStyle(MonitorTheme.warning)
                    }
                }
            }
            HStack(spacing: 8) {
                CacheMetricView(label: "任务累计命中率", usage: session.total)
                CacheMetricView(label: "最近请求命中率", usage: session.lastRequest)
            }
            Text("主任务累计 · " + session.qualityLabel).font(.caption2).foregroundStyle(.secondary)
            contextView(session)
        }
    }

    @ViewBuilder
    private func contextView(_ session: SessionRecord) -> some View {
        if let used = session.contextUsed, let window = session.contextWindow, let fraction = session.contextFraction {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("最近请求上下文").font(.caption).foregroundStyle(.secondary)
                    Text("估算").font(.system(size: 8, weight: .medium)).foregroundStyle(.tertiary)
                    Spacer()
                    Text("\(UsageFormatters.compactTokens(used)) / \(UsageFormatters.compactTokens(window))")
                        .font(.caption.monospacedDigit())
                }
                ProgressView(value: fraction)
                    .tint(fraction > 0.85 ? MonitorTheme.critical : (fraction > 0.7 ? MonitorTheme.warning : MonitorTheme.accent))
                if session.compactionCount > 0 {
                    Text("已压缩 \(session.compactionCount) 次")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text("依据最近一次请求输入 · 更新于 \((session.lastUsageAt?.formatted(date: .omitted, time: .shortened) ?? "不可用"))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        } else {
            Text("上下文数据不可用")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var usageDetailSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                SectionLabel("用量详情", classification: "可归属记录 · 悬停查看数值")
                Picker("统计维度", selection: $model.chartDimension) {
                    ForEach(MonitorViewModel.ChartDimension.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 96)
            }
            let today = model.globalAnalysis[30]?.daily.last
            HStack(alignment: .firstTextBaseline) {
                Text(UsageFormatters.compactTokens(today?.usage.total ?? 0))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Token").foregroundStyle(.secondary)
                Spacer()
                Text("\(today?.sessionCount ?? 0) 个对话")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Picker("Token 指标", selection: $model.chartMetric) {
                    ForEach(UsageMetric.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                Picker("时间范围", selection: $model.chartRange) {
                    ForEach(MonitorViewModel.ChartRange.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                Spacer()
            }
            CacheMetricView(label: "今日缓存命中率", usage: today?.usage)
            DataQualityNote(sessions: model.visibleSessions)
            if model.chartDimension == .date {
                let data = model.globalAnalysis[30]?.daily ?? []
                DateUsageChart(data: Array(data.suffix(model.chartRange.rawValue)), metric: model.chartMetric, compact: true)
            } else {
                let projects = model.globalAnalysis[model.chartRange.rawValue]?.projects ?? []
                if projects.isEmpty {
                    Text("所选时间范围内暂无项目用量")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 76)
                } else {
                    ProjectUsageChart(data: projects, metric: model.chartMetric, compact: true)
                }
            }
        }
    }

    @ViewBuilder
    private var diagnosticsSection: some View {
        let diagnostics = DiagnosticsEngine.analyze(model.currentSession)
        if !diagnostics.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                SectionLabel("使用建议", classification: "衍生数据")
                ForEach(diagnostics.prefix(2)) { item in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "lightbulb.min")
                            .foregroundStyle(MonitorTheme.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline.weight(.semibold))
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func unavailableSection(title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            SectionLabel(title, classification: "不可用")
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            SettingsLink { Image(systemName: "gearshape") }
                .buttonStyle(.plain)
                .help("设置")
            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(MonitorTheme.critical).lineLimit(1)
            }
            Spacer()
            Button("打开详细面板") {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }
}

private struct WeeklyQuotaView: View {
    let quota: QuotaWindow?

    var body: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 7)
                if let quota {
                    Circle()
                        .trim(from: 0, to: quota.remainingPercent / 100)
                        .stroke(MonitorTheme.quotaColor(quota.remainingPercent), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: -1) {
                        Text(UsageFormatters.percent(quota.remainingPercent))
                            .font(.system(size: 23, weight: .bold, design: .rounded))
                        Text("剩余").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "minus").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 104, height: 104)
            VStack(alignment: .leading, spacing: 6) {
                Text(quota == nil ? "额度数据不可用" : "本周剩余额度")
                    .font(.headline)
                if let quota {
                    Text("已使用 \(UsageFormatters.percent(quota.usedPercent))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(UsageFormatters.countdown(to: quota.resetsAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Codex 暂未提供每周额度事件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct OnboardingView: View {
    @EnvironmentObject private var model: MonitorViewModel
    @Binding var hasCompletedOnboarding: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            TokenRingMark()
                .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 7) {
                Text("监控 Codex 用量")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("在本机查看 Token、上下文占用和每周额度，所有数据直接读取自 Codex。")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                OnboardingRow(icon: "lock.shield", text: "不会保存提示词和代码")
                OnboardingRow(icon: "key.slash", text: "不需要 API Key，不发起网络请求")
                OnboardingRow(icon: "doc.text.magnifyingglass", text: "仅只读访问，绝不修改 Codex 文件")
            }
            if !model.isCodexDetected {
                Label("未找到 Codex 数据", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(MonitorTheme.warning)
            }
            HStack {
                if !model.isCodexDetected {
                    Button("选择文件夹…") { model.selectDataDirectory() }
                }
                Spacer()
                Button("开始监控") {
                    hasCompletedOnboarding = true
                    model.start()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.isCodexDetected)
            }
        }
        .padding(26)
        .frame(height: 430)
    }
}

private struct OnboardingRow: View {
    let icon: String
    let text: String
    var body: some View {
        Label(text, systemImage: icon)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}
