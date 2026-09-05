import CodexMonitorCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: MonitorViewModel
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("showDockIcon") private var showDockIcon = false
    @AppStorage("notifyQuota") private var notifyQuota = false
    @AppStorage("notifyUsagePlan") private var notifyUsagePlan = false
    @State private var showClearConfirmation = false

    var body: some View {
        TabView {
            Form {
                Toggle("登录时启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in model.setLaunchAtLogin(value) }
                Toggle("显示 Dock 图标", isOn: $showDockIcon)
                    .onChange(of: showDockIcon) { _, value in model.setDockVisible(value) }
                LabeledContent("Codex 数据") {
                    Button("选择文件夹…") { model.selectDataDirectory() }
                }
                if let error = model.errorMessage {
                    Text(error).font(.caption).foregroundStyle(MonitorTheme.critical)
                }
            }
            .padding(20)
            .tabItem { Label("通用", systemImage: "gearshape") }

            Form {
                Picker("菜单栏显示", selection: $model.menuDisplay) {
                    ForEach(MonitorViewModel.MenuDisplayMode.allCases.filter { model.showUsagePlan || $0 != .pace }) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                LabeledContent("当前预览") {
                    if model.menuDisplay == .iconOnly {
                        HStack { TokenRingMark(colorful: false).frame(width: 17, height: 17); Text("仅显示图标") }
                    } else {
                        HStack {
                            TokenRingMark(colorful: false).frame(width: 17, height: 17)
                            Text(model.menuTitle).monospacedDigit()
                        }
                    }
                }
                Text("剩余百分比只读取 Codex 的每周额度事件，绝不会用 Token 总量换算额度。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Picker("弹窗图表", selection: $model.chartDimension) {
                    ForEach(MonitorViewModel.ChartDimension.allCases) { Text($0.label).tag($0) }
                }
                Picker("Token 指标", selection: $model.chartMetric) {
                    ForEach(UsageMetric.allCases) { Text($0.label).tag($0) }
                }
                Picker("默认时间范围", selection: $model.chartRange) {
                    ForEach(MonitorViewModel.ChartRange.allCases) { Text($0.label).tag($0) }
                }
                Toggle("统计自动审查任务", isOn: $model.includeAutomatedTasks)
                Toggle("显示 API 等值成本", isOn: $model.showCost)
                Toggle("显示每周用量规划", isOn: $model.showUsagePlan)
                Text("这些选项会同时应用于菜单栏弹窗和详细面板。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem { Label("菜单栏", systemImage: "menubar.rectangle") }

            Form {
                Toggle("每周额度低于 20% 时通知", isOn: $notifyQuota)
                    .onChange(of: notifyQuota) { _, value in
                        if value { NotificationManager.shared.requestAuthorization() }
                    }
                Toggle("用量节奏超过计划时通知", isOn: $notifyUsagePlan)
                    .onChange(of: notifyUsagePlan) { _, value in
                        if value { NotificationManager.shared.requestAuthorization() }
                    }
                Text("额度不足按周期提醒一次；用量规划的黄色与红色等级分别最多提醒一次。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem { Label("通知", systemImage: "bell") }

            Form {
                Label("所有分析都在这台 Mac 上完成", systemImage: "lock.shield")
                    .font(.headline)
                Text("Codex 用量监控只读取数字用量元数据，不保存提示词、回复、源代码或命令输出，也不会调用 API 或发起网络请求。")
                    .foregroundStyle(.secondary)
                Text("成本使用内置的 OpenAI Standard API 价格表，仅为等值估算；无法识别的模型会明确标为未计价。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                HStack {
                    Button("完整重建索引") { Task { await model.rebuild() } }
                        .disabled(model.isRefreshing)
                    Button("清除监控历史", role: .destructive) { showClearConfirmation = true }
                    Spacer()
                }
                Text("完整重建会扫描全部 Codex JSONL 日志，可能需要一些时间。清除操作只影响监控索引，绝不会修改 ~/.codex。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem { Label("隐私与数据", systemImage: "externaldrive") }
        }
        .confirmationDialog("要清除 Codex 用量监控历史吗？", isPresented: $showClearConfirmation) {
            Button("清除监控历史", role: .destructive) { Task { await model.clearHistory() } }
        } message: {
            Text("只会删除监控工具的本地索引，不会影响任何 Codex 对话。")
        }
    }
}
