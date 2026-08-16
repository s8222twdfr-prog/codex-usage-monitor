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
                    quotaSection
                    if let session = model.snapshot.currentSession { currentSession(session) }
                    else { unavailableSection(title: "当前对话", message: "尚未索引到 Codex 对话。") }
                    todaySection
                    diagnosticsSection
                }
                .padding(18)
            }
            Divider()
            footer
        }
        .frame(height: 650)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(MonitorTheme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Codex 用量监控").font(.headline)
                Text(model.isRefreshing ? "正在更新本地索引…" : "本地统计 · 不调用 API")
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
            WeeklyQuotaView(quota: model.snapshot.quotaByKind[.weekly])
        }
    }

    private func currentSession(_ session: SessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            SectionLabel("当前对话", classification: "真实数据")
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
                }
                Spacer()
                if let modelName = session.model {
                    Text(modelName)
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
            contextView(session)
        }
    }

    @ViewBuilder
    private func contextView(_ session: SessionRecord) -> some View {
        if let used = session.contextUsed, let window = session.contextWindow, let fraction = session.contextFraction {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("上下文").font(.caption).foregroundStyle(.secondary)
                    Text("衍生数据").font(.system(size: 8, weight: .medium)).foregroundStyle(.tertiary)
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
            }
        } else {
            Text("上下文数据不可用")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            SectionLabel("今天", classification: "安装后精确")
            let today = model.snapshot.today
            HStack(alignment: .firstTextBaseline) {
                Text(UsageFormatters.compactTokens(today?.usage.total ?? 0))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Token").foregroundStyle(.secondary)
                Spacer()
                Text("\(today?.sessionCount ?? 0) 个对话")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Chart(model.snapshot.daily.suffix(7)) { item in
                BarMark(x: .value("日期", item.date, unit: .day), y: .value("Token", item.usage.total))
                    .foregroundStyle(MonitorTheme.accent.opacity(Calendar.current.isDateInToday(item.date) ? 1 : 0.38))
                    .cornerRadius(2)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 42)
        }
    }

    @ViewBuilder
    private var diagnosticsSection: some View {
        let diagnostics = DiagnosticsEngine.analyze(model.snapshot.currentSession)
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
                        Text("\(Int(quota.remainingPercent.rounded()))")
                            .font(.system(size: 27, weight: .bold, design: .rounded))
                        Text("% 剩余").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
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
                    Text("已使用 \(Int(quota.usedPercent.rounded()))%")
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
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(MonitorTheme.accent)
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
