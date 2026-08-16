import CodexMonitorCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: MonitorViewModel
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("showDockIcon") private var showDockIcon = false
    @AppStorage("notifyQuota") private var notifyQuota = false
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
                    ForEach(MonitorViewModel.MenuDisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                LabeledContent("当前预览") {
                    if model.menuDisplay == .iconOnly {
                        Label("仅显示图标", systemImage: "gauge.with.dots.needle.33percent")
                    } else {
                        Label(model.menuTitle, systemImage: "gauge.with.dots.needle.33percent")
                            .labelStyle(.titleAndIcon)
                            .monospacedDigit()
                    }
                }
                Text("剩余百分比只读取 Codex 的每周额度事件，绝不会用 Token 总量换算额度。")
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
                Text("每个额度周期只提醒一次，重置时间变化后才会再次提醒。")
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
