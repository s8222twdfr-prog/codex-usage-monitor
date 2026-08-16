import AppKit
import Combine
import CodexMonitorCore
import Foundation
import ServiceManagement
import UserNotifications

@MainActor
final class MonitorViewModel: ObservableObject {
    enum MenuDisplayMode: String, CaseIterable, Identifiable {
        case weekly, session, iconOnly
        var id: String { rawValue }
        var label: String {
            switch self {
            case .weekly: "每周剩余额度"
            case .session: "当前对话 Token"
            case .iconOnly: "仅显示图标"
            }
        }
    }

    @Published private(set) var snapshot = MonitorSnapshot()
    @Published private(set) var isRefreshing = false
    @Published var errorMessage: String?
    @Published var menuDisplay: MenuDisplayMode {
        didSet { UserDefaults.standard.set(menuDisplay.rawValue, forKey: "menuDisplay") }
    }

    private var dataDirectory: URL
    private var indexer: UsageIndexer
    private let watcher = CodexFileWatcher()
    private var refreshTask: Task<Void, Never>?
    private var fallbackPollTask: Task<Void, Never>?

    init() {
        menuDisplay = MenuDisplayMode(rawValue: UserDefaults.standard.string(forKey: "menuDisplay") ?? "weekly") ?? .weekly
        let saved = UserDefaults.standard.string(forKey: "codexDataDirectory")
        let environmentPath = ProcessInfo.processInfo.environment["CODEX_MONITOR_DATA_DIR"]
        let directory = environmentPath.map(URL.init(fileURLWithPath:)) ?? saved.map(URL.init(fileURLWithPath:)) ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        dataDirectory = directory
        indexer = UsageIndexer(dataDirectory: directory)
    }

    var isCodexDetected: Bool {
        FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent("sessions").path)
    }

    var menuTitle: String {
        switch menuDisplay {
        case .weekly:
            if let quota = snapshot.quotaByKind[.weekly] { return "周 \(Int(quota.remainingPercent.rounded()))%" }
            return "周 --"
        case .session:
            if let session = snapshot.currentSession { return UsageFormatters.compactTokens(session.total.total) }
            return "Token --"
        case .iconOnly:
            return ""
        }
    }

    func start() {
        if fallbackPollTask == nil {
            fallbackPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    await self?.refresh()
                }
            }
        }
        Task { await refresh() }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        do {
            let refreshed = try await indexer.refresh()
            snapshot = refreshed
            configureWatcher()
            NotificationManager.shared.evaluate(snapshot: refreshed)
        } catch {
            errorMessage = error.localizedDescription
        }
        isRefreshing = false
    }

    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func rebuild() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        do {
            snapshot = try await indexer.rebuildFully()
            configureWatcher()
        } catch {
            errorMessage = error.localizedDescription
        }
        isRefreshing = false
    }

    func clearHistory() async {
        do { snapshot = try await indexer.clearMonitorHistory() }
        catch { errorMessage = error.localizedDescription }
    }

    func selectDataDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = dataDirectory
        panel.prompt = "使用此文件夹"
        panel.message = "请选择 Codex 数据文件夹（通常为 ~/.codex）。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        dataDirectory = url
        UserDefaults.standard.set(url.path, forKey: "codexDataDirectory")
        indexer = UsageIndexer(dataDirectory: url)
        start()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = "将 Codex 用量监控安装为 App 后，才能启用登录时启动。"
        }
    }

    func setDockVisible(_ visible: Bool) {
        NSApp.setActivationPolicy(visible ? .regular : .accessory)
    }

    private func configureWatcher() {
        Task {
            let urls = await indexer.watchedURLs
            watcher.watch(urls) { [weak self] in
                Task { @MainActor in self?.scheduleRefresh() }
            }
        }
    }
}

final class NotificationManager: @unchecked Sendable {
    static let shared = NotificationManager()
    private init() {}

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func evaluate(snapshot: MonitorSnapshot) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "notifyQuota") else { return }
        for kind in [QuotaKind.weekly] {
            guard let quota = snapshot.quotaByKind[kind], quota.remainingPercent < 20 else { continue }
            let resetKey = quota.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "unknown"
            let key = "notified.\(kind.rawValue).\(resetKey).20"
            guard !defaults.bool(forKey: key) else { continue }
            defaults.set(true, forKey: key)

            let content = UNMutableNotificationContent()
            content.title = "每周额度不足"
            content.body = "剩余 \(Int(quota.remainingPercent.rounded()))%。\(UsageFormatters.countdown(to: quota.resetsAt))"
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        }
    }
}
