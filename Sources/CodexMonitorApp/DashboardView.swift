import AppKit
import CodexMonitorCore
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var model: MonitorViewModel
    @State private var analysis = ScopeAnalysis()
    @State private var sidebarMode = SidebarMode.project
    @State private var analysisMode = AnalysisMode.trend
    @State private var selectedProjectID: String?
    @State private var selectedConversationID: String?
    @State private var selectedSessionID: String?

    init(initialAnalysis: ScopeAnalysis = ScopeAnalysis()) {
        _analysis = State(initialValue: initialAnalysis)
    }

    private enum SidebarMode: String, CaseIterable, Identifiable {
        case project, conversation
        var id: String { rawValue }
        var label: String { self == .project ? "项目" : "对话" }
    }

    private enum AnalysisMode: String, CaseIterable, Identifiable {
        case trend, model, effort, conversations, planning
        var id: String { rawValue }
        var label: String {
            switch self {
            case .trend: "趋势"
            case .model: "模型"
            case .effort: "推理强度"
            case .conversations: "对话"
            case .planning: "规划"
            }
        }
    }

    private var availableAnalysisModes: [AnalysisMode] {
        AnalysisMode.allCases.filter { model.showUsagePlan || $0 != .planning }
    }

    private var selectedSession: SessionRecord? {
        guard let selectedSessionID else { return nil }
        return model.visibleSessions.first { $0.id == selectedSessionID }
    }

    private var selectedProject: ProjectSummary? {
        if let selectedProjectID, let project = model.projects.first(where: { $0.id == selectedProjectID }) { return project }
        if let selectedSession { return model.projects.first { $0.id == selectedSession.projectID } }
        if let selectedConversationID {
            return model.projects.first { project in project.conversations.contains { $0.id == selectedConversationID } }
        }
        return model.currentProject
    }

    private var selectedConversation: ConversationSummary? {
        guard let project = selectedProject else { return nil }
        if let selectedConversationID, let conversation = project.conversations.first(where: { $0.id == selectedConversationID }) {
            return conversation
        }
        if let selectedSession { return project.conversation(containing: selectedSession.id) }
        return nil
    }

    private var allConversations: [(project: ProjectSummary, conversation: ConversationSummary)] {
        model.projects
            .flatMap { project in project.conversations.map { (project, $0) } }
            .sorted { $0.conversation.updatedAt > $1.conversation.updatedAt }
    }

    private var scopeSessions: [SessionRecord] {
        if let selectedSession { return [selectedSession] }
        if let selectedConversation { return selectedConversation.sessions }
        if let selectedProject { return selectedProject.sessions }
        return model.visibleSessions
    }

    private var analysisKey: String {
        "\(model.revision):\(model.chartRange.rawValue):" + scopeSessions.map(\.id).sorted().joined(separator: ":")
    }
    private var visibleDaily: [DailyUsage] { analysis.daily }
    private var windowSummary: UsageWindowSummary { analysis.window }
    private var modelBreakdown: [UsageBreakdownSlice] { analysis.models }
    private var effortBreakdown: [UsageBreakdownSlice] { analysis.efforts }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                Picker("浏览方式", selection: $sidebarMode) {
                    ForEach(SidebarMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(12)

                List {
                    if model.projects.isEmpty && model.isRefreshing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在建立本地索引…").font(.caption).foregroundStyle(.secondary)
                        }
                    } else if sidebarMode == .project {
                        Section("项目与对话") {
                            ForEach(model.projects) { project in
                                ProjectSidebarItem(
                                    project: project,
                                    selectedProjectID: selectedProject?.id,
                                    selectedConversationID: selectedConversation?.id,
                                    selectedSessionID: selectedSessionID,
                                    showCost: model.showCost,
                                    selectProject: selectProject,
                                    selectConversation: selectConversation,
                                    selectSession: selectSession
                                )
                            }
                        }
                    } else {
                        Section("最近对话") {
                            ForEach(Array(allConversations.prefix(80)), id: \.conversation.id) { item in
                                Button { selectConversation(item.conversation.id, projectID: item.project.id) } label: {
                                    RecentConversationRow(project: item.project, conversation: item.conversation, showCost: model.showCost)
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(selectedConversation?.id == item.conversation.id ? MonitorTheme.accent.opacity(0.12) : Color.clear)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 290, ideal: 330)
        } detail: {
            if model.visibleSessions.isEmpty && model.isRefreshing {
                InitialIndexingView()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        dashboardHeader
                        SourceIntegrityNote(issues: model.snapshot.indexingIssues)
                        DataQualityNote(sessions: scopeSessions)
                        analysisContent
                        if analysisMode != .planning {
                            summaryStrip
                            scopeDetail
                        }
                    }
                    .padding(30)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .task {
            model.start()
            if selectedProjectID == nil { selectedProjectID = model.currentProject?.id }
        }
        .task(id: analysisKey) {
            analysis = await model.analysisCache.analysis(sessions: scopeSessions, revision: model.revision,
                                                         days: model.chartRange.rawValue, now: model.clockDate)
        }
        .onChange(of: model.projects.map(\.id)) { _, projectIDs in
            if selectedProjectID == nil, !projectIDs.isEmpty {
                selectedProjectID = model.currentProject?.id
            }
        }
        .onChange(of: model.showUsagePlan) { _, isVisible in
            if !isVisible, analysisMode == .planning { analysisMode = .trend }
        }
    }

    private var dashboardHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    SectionLabel(scopeBreadcrumb, classification: scopeClassification)
                    Text(scopeTitle)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .lineLimit(2)
                    Text(scopeSubtitle).foregroundStyle(.secondary)
                }
                Spacer()
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.isRefreshing)
                    .help("刷新")
            }

            Picker("分析方式", selection: $analysisMode) {
                ForEach(availableAnalysisModes) { mode in
                    Text(mode == .conversations && selectedConversation != nil ? "任务" : mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 520)

            if analysisMode == .planning {
                HStack {
                    Group {
                        if let plan = model.quotaPlan {
                            Text("周期 \(plan.cycleStart.formatted(date: .abbreviated, time: .shortened)) – \(plan.cycleEnd.formatted(date: .abbreviated, time: .shortened))")
                            Spacer()
                            Text("额度数据更新于 \(plan.latestSampleAt.formatted(date: .omitted, time: .shortened))")
                        } else {
                            Text("等待 Codex 提供有效的每周额度与重置时间")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                }
            } else {
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text("Token 指标").font(.subheadline).foregroundStyle(.secondary)
                        Picker("Token 指标", selection: $model.chartMetric) {
                            ForEach(UsageMetric.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 104)
                    }
                    Picker("时间范围", selection: $model.chartRange) {
                        ForEach(MonitorViewModel.ChartRange.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    Spacer()
                    Text("所选范围 · \(windowSummary.sessionCount) 个任务")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    @ViewBuilder
    private var analysisContent: some View {
        switch analysisMode {
        case .trend:
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("每日 \(model.chartMetric.label) Token", classification: "可归属记录 · 悬停查看数值")
                DateUsageChart(data: visibleDaily, metric: model.chartMetric)
            }
        case .model:
            breakdownSection(
                title: "模型用量",
                classification: "ASTRA / SOL / TERRA / LUNA",
                data: modelBreakdown,
                dimension: .model,
                emptyTitle: "暂无模型数据"
            )
        case .effort:
            breakdownSection(
                title: "推理强度用量",
                classification: "Low / Medium / High / XHigh / Max / Ultra",
                data: effortBreakdown,
                dimension: .reasoningEffort,
                emptyTitle: "暂无推理强度数据"
            )
        case .conversations:
            if let conversation = selectedConversation {
                TaskListView(conversation: conversation, showCost: model.showCost, selectSession: selectSession)
            } else if let project = selectedProject {
                ProjectConversationList(
                    project: project,
                    days: model.chartRange.rawValue,
                    showCost: model.showCost,
                    selectConversation: { selectConversation($0, projectID: project.id) }
                )
            }
        case .planning:
            QuotaPlanningDashboard(plan: model.quotaPlan)
        }
    }

    @ViewBuilder
    private func breakdownSection(
        title: String,
        classification: String,
        data: [UsageBreakdownSlice],
        dimension: UsageBreakdownDimension,
        emptyTitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title, classification: classification)
            if data.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: "chart.bar.xaxis", description: Text("所选时间范围内没有可归类的 Token。"))
                    .frame(height: 230)
            } else {
                BreakdownUsageChart(data: data, metric: model.chartMetric, dimension: dimension)
            }
        }
    }

    private var summaryStrip: some View {
        let usage = windowSummary.usage
        return HStack(spacing: 0) {
            SummaryMetric(label: "总计", value: UsageFormatters.compactTokens(usage.total))
            Divider().frame(height: 38)
            SummaryMetric(label: "输入", value: UsageFormatters.compactTokens(usage.input))
            Divider().frame(height: 38)
            SummaryMetric(label: "命中率", value: UsageFormatters.cacheRate(usage))
                .help(UsageFormatters.cacheExplanation(usage))
            Divider().frame(height: 38)
            SummaryMetric(label: "输出", value: UsageFormatters.compactTokens(usage.output))
            Divider().frame(height: 38)
            SummaryMetric(label: "推理", value: UsageFormatters.compactTokens(usage.reasoning))
            if model.showCost {
                Divider().frame(height: 38)
                SummaryMetric(label: "API 等值", value: UsageFormatters.cost(windowSummary.cost))
            }
        }
        .padding(.vertical, 15)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var scopeDetail: some View {
        if let selectedSession {
            SessionDetailView(session: selectedSession, conversationTitle: selectedConversation?.title, showCost: model.showCost)
        } else if let selectedConversation {
            ConversationDetailView(conversation: selectedConversation, showCost: model.showCost, selectSession: selectSession)
        } else if let selectedProject {
            ProjectOverviewView(project: selectedProject, showCost: model.showCost)
        }
    }

    private var scopeTitle: String {
        if analysisMode == .planning { return "每周额度规划" }
        if let selectedSession { return selectedSession.taskLabel }
        if let selectedConversation { return selectedConversation.title }
        return selectedProject?.name ?? "用量详情"
    }

    private var scopeSubtitle: String {
        if analysisMode == .planning { return "按额度周期监控累计节奏、每日归属和剩余时间动态预算" }
        if let selectedSession {
            return "单个任务 · \(selectedSession.modelLabel) · \(selectedSession.reasoningEffortLabel)"
        }
        if let selectedConversation {
            return "对话及其 \(selectedConversation.subtaskCount) 个子任务 · 成本为 API 等值估算"
        }
        return "项目内全部对话与任务 · 成本为 API 等值估算，不是套餐账单"
    }

    private var scopeBreadcrumb: String {
        if analysisMode == .planning { return "本机 Codex  /  每周额度" }
        var parts: [String] = []
        if let project = selectedProject { parts.append(project.name) }
        if let conversation = selectedConversation { parts.append(conversation.title) }
        if let session = selectedSession { parts.append(session.taskLabel) }
        return parts.isEmpty ? "本机 Codex" : parts.joined(separator: "  /  ")
    }

    private var scopeClassification: String {
        if analysisMode == .planning { return "真实额度 · 衍生规划" }
        if selectedSession != nil { return "任务分析" }
        if selectedConversation != nil { return "对话分析" }
        return "项目分析"
    }

    private func selectProject(_ id: String) {
        selectedProjectID = id
        selectedConversationID = nil
        selectedSessionID = nil
    }

    private func selectConversation(_ id: String, projectID: String) {
        selectedProjectID = projectID
        selectedConversationID = id
        selectedSessionID = nil
    }

    private func selectSession(_ id: String) {
        guard let session = model.visibleSessions.first(where: { $0.id == id }) else { return }
        selectedProjectID = session.projectID
        selectedConversationID = model.projects.first(where: { $0.id == session.projectID })?.conversation(containing: id)?.id
        selectedSessionID = id
    }
}

private struct InitialIndexingView: View {
    var body: some View {
        VStack(spacing: 14) {
            TokenRingMark().frame(width: 42, height: 42)
            Text("正在建立项目与对话索引")
                .font(.system(size: 19, weight: .semibold, design: .rounded))
            Text("首次升级会读取本机 Codex 元数据，通常需要十几秒。不会上传对话内容。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            ProgressView().controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ProjectSidebarItem: View {
    let project: ProjectSummary
    let selectedProjectID: String?
    let selectedConversationID: String?
    let selectedSessionID: String?
    let showCost: Bool
    let selectProject: (String) -> Void
    let selectConversation: (String, String) -> Void
    let selectSession: (String) -> Void
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(project.conversations) { conversation in
                ConversationSidebarItem(
                    conversation: conversation,
                    projectID: project.id,
                    selectedConversationID: selectedConversationID,
                    selectedSessionID: selectedSessionID,
                    showCost: showCost,
                    selectConversation: selectConversation,
                    selectSession: selectSession
                )
            }
        } label: {
            Button { selectProject(project.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(project.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(UsageFormatters.compactTokens(project.usage.total))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        Text(projectActivityLabel).lineLimit(1)
                        if project.runningTaskCount > 0 {
                            Circle().fill(MonitorTheme.healthy).frame(width: 6, height: 6)
                            Text("\(project.runningTaskCount) 运行").lineLimit(1)
                        }
                        Spacer()
                        if showCost { Text(UsageFormatters.cost(project.cost)) }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(selectedProjectID == project.id && selectedConversationID == nil ? MonitorTheme.accent.opacity(0.12) : Color.clear)
    }

    private var projectActivityLabel: String {
        if project.unlinkedTaskSessions.isEmpty { return "\(project.conversations.count) 个对话" }
        return "\(project.conversations.count) 个对话 · \(project.unlinkedTaskSessions.count) 个自动任务"
    }
}

private struct ConversationSidebarItem: View {
    let conversation: ConversationSummary
    let projectID: String
    let selectedConversationID: String?
    let selectedSessionID: String?
    let showCost: Bool
    let selectConversation: (String, String) -> Void
    let selectSession: (String) -> Void
    @State private var isExpanded = false

    var body: some View {
        if conversation.subtasks.isEmpty {
            conversationButton
        } else {
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(conversation.subtasks) { session in
                    Button { selectSession(session.id) } label: {
                        TaskSidebarRow(session: session, showCost: showCost)
                            .padding(.leading, CGFloat(max(0, (session.agentDepth ?? 1) - 1)) * 10)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(selectedSessionID == session.id ? MonitorTheme.accent.opacity(0.12) : Color.clear)
                }
            } label: { conversationButton }
        }
    }

    private var conversationButton: some View {
        Button { selectConversation(conversation.id, projectID) } label: {
            ConversationSidebarRow(conversation: conversation, showCost: showCost)
        }
        .buttonStyle(.plain)
        .listRowBackground(selectedConversationID == conversation.id && selectedSessionID == nil ? MonitorTheme.accent.opacity(0.12) : Color.clear)
    }
}

private struct ConversationSidebarRow: View {
    let conversation: ConversationSummary
    let showCost: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(conversation.runningTaskCount > 0 ? MonitorTheme.healthy : Color.secondary.opacity(0.32)).frame(width: 6, height: 6)
                Text(conversation.title).font(.caption.weight(.medium)).lineLimit(1)
                Spacer()
                Text(UsageFormatters.compactTokens(conversation.usage.total)).font(.caption2.monospacedDigit())
            }
            HStack {
                Text(conversation.subtaskCount > 0 ? "\(conversation.subtaskCount) 个子任务" : conversation.root.reasoningEffortLabel)
                Spacer()
                if showCost { Text(UsageFormatters.cost(conversation.cost)) }
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

private struct TaskSidebarRow: View {
    let session: SessionRecord
    let showCost: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(session.isRunning ? MonitorTheme.healthy : Color.secondary.opacity(0.32)).frame(width: 6, height: 6)
                Text(session.taskLabel).font(.caption.weight(.medium)).lineLimit(1)
                Spacer()
                Text(UsageFormatters.compactTokens(session.total.total)).font(.caption2.monospacedDigit())
            }
            HStack {
                Text("\(session.modelLabel) · \(session.reasoningEffortLabel)").lineLimit(1)
                Spacer()
                if showCost { Text(UsageFormatters.cost(PricingCatalog.estimate(session: session))) }
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

private struct RecentConversationRow: View {
    let project: ProjectSummary
    let conversation: ConversationSummary
    let showCost: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HStack(spacing: 6) {
                    if conversation.runningTaskCount > 0 { Circle().fill(MonitorTheme.healthy).frame(width: 6, height: 6) }
                    Text(conversation.title).font(.subheadline.weight(.medium)).lineLimit(1)
                }
                Spacer()
                Text(UsageFormatters.compactTokens(conversation.usage.total)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack {
                Text("\(project.name) · \(conversation.root.modelLabel)").lineLimit(1)
                Spacer()
                if showCost { Text(UsageFormatters.cost(conversation.cost)) }
                Text(conversation.updatedAt, style: .relative)
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }
}

private struct ProjectConversationList: View {
    let project: ProjectSummary
    let days: Int
    let showCost: Bool
    let selectConversation: (String) -> Void

    @State private var rows: [(conversation: ConversationSummary, summary: UsageWindowSummary)] = []
    @EnvironmentObject private var model: MonitorViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("项目对话", classification: "所选时间范围 · 按用量排序")
            if rows.isEmpty {
                ContentUnavailableView("暂无对话用量", systemImage: "bubble.left.and.bubble.right", description: Text("所选时间范围内没有对话活动。"))
                    .frame(height: 190)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.conversation.id) { index, item in
                        Button { selectConversation(item.conversation.id) } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 7) {
                                        if item.conversation.runningTaskCount > 0 { Circle().fill(MonitorTheme.healthy).frame(width: 7, height: 7) }
                                        Text(item.conversation.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    }
                                    Text("\(item.conversation.root.modelLabel) · \(item.conversation.root.reasoningEffortLabel) · \(item.conversation.subtaskCount) 个子任务")
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(UsageFormatters.compactTokens(item.summary.usage.total)).font(.subheadline.monospacedDigit())
                                    if showCost { Text(UsageFormatters.cost(item.summary.cost)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < rows.count - 1 { Divider() }
                    }
                }
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task(id: "\(project.id):\(days):\(model.revision)") {
            let sessions = project.conversations
            rows = await Task.detached(priority: .utility) {
                sessions.compactMap { conversation -> (ConversationSummary, UsageWindowSummary)? in
                    let summary = UsageAggregation.windowSummary(from: conversation.sessions, days: days)
                    return summary.usage.total > 0 ? (conversation, summary) : nil
                }.sorted { $0.1.usage.total > $1.1.usage.total }
            }.value
        }
    }
}

private struct TaskListView: View {
    let conversation: ConversationSummary
    let showCost: Bool
    let selectSession: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("对话任务", classification: "主任务与子任务")
            VStack(spacing: 0) {
                taskButton(conversation.root, depth: 0)
                ForEach(conversation.subtasks) { session in
                    Divider()
                    taskButton(session, depth: max(1, session.agentDepth ?? 1))
                }
            }
            .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func taskButton(_ session: SessionRecord, depth: Int) -> some View {
        Button { selectSession(session.id) } label: {
            TaskDetailRow(session: session, depth: depth, showCost: showCost)
        }
        .buttonStyle(.plain)
    }
}

private struct ProjectOverviewView: View {
    let project: ProjectSummary
    let showCost: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SectionLabel("项目概览", classification: "全部历史")
                if project.runningTaskCount > 0 {
                    Label("\(project.runningTaskCount) 个任务运行中", systemImage: "circle.fill")
                        .font(.caption).foregroundStyle(MonitorTheme.healthy)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
                TokenMetric(label: "项目总计", value: project.usage.total)
                TokenMetric(label: "输入", value: project.usage.input)
                TokenMetric(label: "缓存", value: project.usage.cached)
                CacheMetricView(usage: project.usage)
                TokenMetric(label: "输出", value: project.usage.output)
                TokenMetric(label: "推理", value: project.usage.reasoning)
                SummaryTextMetric(label: "对话", value: "\(project.conversations.count)")
                if !project.unlinkedTaskSessions.isEmpty {
                    SummaryTextMetric(label: "未关联自动任务", value: "\(project.unlinkedTaskSessions.count)")
                }
                if showCost { CostMetric(label: "API 等值成本", estimate: project.cost) }
            }
            if !project.unlinkedTaskSessions.isEmpty {
                Text("未关联自动任务缺少父对话 ID，已计入项目总量和模型分析，但不会被错误归入某个对话。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if showCost { CostBreakdownView(estimate: project.cost) }
        }
    }
}

private struct ConversationDetailView: View {
    let conversation: ConversationSummary
    let showCost: Bool
    let selectSession: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SectionLabel("对话概览", classification: "包含子任务")
                if conversation.runningTaskCount > 0 {
                    Label("运行中", systemImage: "circle.fill").font(.caption).foregroundStyle(MonitorTheme.healthy)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 12)], spacing: 12) {
                TokenMetric(label: "对话总计", value: conversation.usage.total)
                TokenMetric(label: "输入", value: conversation.usage.input)
                TokenMetric(label: "缓存", value: conversation.usage.cached)
                CacheMetricView(usage: conversation.usage)
                TokenMetric(label: "输出", value: conversation.usage.output)
                TokenMetric(label: "推理", value: conversation.usage.reasoning)
                SummaryTextMetric(label: "子任务", value: "\(conversation.subtaskCount)")
                if showCost { CostMetric(label: "API 等值成本", estimate: conversation.cost) }
            }
            if showCost { CostBreakdownView(estimate: conversation.cost) }
            TaskListView(conversation: conversation, showCost: showCost, selectSession: selectSession)
        }
    }
}

private struct SessionDetailView: View {
    let session: SessionRecord
    let conversationTitle: String?
    let showCost: Bool

    var body: some View {
        let estimate = PricingCatalog.estimate(session: session)
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SectionLabel("任务详情", classification: session.qualityLabel)
                if session.isRunning { Text("运行中").font(.caption.weight(.semibold)).foregroundStyle(MonitorTheme.healthy) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 12) {
                TokenMetric(label: "总计", value: session.total.total)
                TokenMetric(label: "输入", value: session.total.input)
                TokenMetric(label: "缓存", value: session.total.cached)
                CacheMetricView(label: "累计命中率", usage: session.total)
                CacheMetricView(label: "最近请求命中率", usage: session.lastRequest)
                TokenMetric(label: "缓存写入", value: session.total.cacheWrite)
                TokenMetric(label: "输出", value: session.total.output)
                TokenMetric(label: "推理", value: session.total.reasoning)
                if showCost { CostMetric(label: "API 等值成本", estimate: estimate) }
            }
            if showCost { CostBreakdownView(estimate: estimate) }
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                detailRow("对话", conversationTitle ?? session.conversationLabel)
                detailRow("模型", session.modelLabel)
                detailRow("推理强度", session.reasoningEffortLabel)
                detailRow("服务层级", session.serviceTier ?? "不可用")
                detailRow("开始时间", session.startedAt.formatted(date: .abbreviated, time: .shortened))
                detailRow("用量更新时间", session.lastUsageAt?.formatted(date: .abbreviated, time: .shortened) ?? "不可用")
                detailRow("数据状态", session.qualityLabel)
                detailRow("任务类型", session.isSubtask ? "子任务" : "主任务")
                detailRow("上下文压缩", "\(session.compactionCount) 次")
                if let fraction = session.contextFraction {
                    detailRow("最近请求上下文", UsageFormatters.percent(fraction * 100) + " · 估算值，不代表精确保留上下文")
                } else {
                    detailRow("最近请求上下文", "不可用")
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

private struct TaskDetailRow: View {
    let session: SessionRecord
    let depth: Int
    let showCost: Bool

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(.clear).frame(width: CGFloat(depth) * 16)
            Circle().fill(session.isRunning ? MonitorTheme.healthy : Color.secondary.opacity(0.32)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.taskLabel).font(.subheadline.weight(.medium))
                Text("\(session.modelLabel) · \(session.reasoningEffortLabel)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(UsageFormatters.compactTokens(session.total.total)).font(.caption.monospacedDigit())
                if showCost {
                    Text(UsageFormatters.cost(PricingCatalog.estimate(session: session)))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
    }
}

private struct CostBreakdownView: View {
    let estimate: CostEstimate

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel("成本构成", classification: "API 等值估算")
                Text("价格表 \(PricingCatalog.versionDate)").font(.caption2).foregroundStyle(.tertiary)
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 5) {
                costRow("未缓存输入", estimate.uncachedInputUSD)
                costRow("缓存输入", estimate.cachedInputUSD)
                costRow("缓存写入", estimate.cacheWriteUSD)
                costRow("输出（含推理）", estimate.outputUSD)
            }
            if estimate.isPartial {
                Text("另有 \(UsageFormatters.compactTokens(estimate.unpricedTokens)) Token 未计价：\(estimate.unpricedModels.sorted().joined(separator: "、"))")
                    .font(.caption).foregroundStyle(MonitorTheme.warning)
            } else if estimate.isApproximate {
                Text("部分记录缺少服务档位、上下文档位或缓存写入字段，使用已知条件估算。费用为 API 等值，不能换算订阅额度。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .background(MonitorTheme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func costRow(_ label: String, _ value: Double) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(UsageFormatters.usd(value)).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
        .font(.subheadline)
    }
}

private struct CostMetric: View {
    let label: String
    let estimate: CostEstimate

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(UsageFormatters.cost(estimate))
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .help("不含无法识别模型和工具调用费用")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SummaryTextMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SummaryMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 18, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.72)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
