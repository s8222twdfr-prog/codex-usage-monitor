import AppKit
import Combine
import CodexMonitorCore
import Foundation
import ServiceManagement
import UserNotifications

@MainActor
final class MonitorViewModel: ObservableObject {
    enum MenuDisplayMode: String, CaseIterable, Identifiable {
        case weekly, pace, session, cacheHitRate, today, projectCost, iconOnly
        var id: String { rawValue }
        var label: String {
            switch self {
            case .weekly: "每周剩余额度"
            case .pace: "每周用量节奏"
            case .session: "当前对话 Token"
            case .cacheHitRate: "当前任务缓存命中率"
            case .today: "今日 Token"
            case .projectCost: "当前项目成本"
            case .iconOnly: "仅显示图标"
            }
        }
    }

    enum ChartDimension: String, CaseIterable, Identifiable {
        case date, project
        var id: String { rawValue }
        var label: String { self == .date ? "按日期" : "按项目" }
    }

    enum ChartRange: Int, CaseIterable, Identifiable {
        case seven = 7, fourteen = 14, thirty = 30
        var id: Int { rawValue }
        var label: String { "\(rawValue) 天" }
    }

    @Published private(set) var snapshot = MonitorSnapshot()
    @Published private(set) var projects: [ProjectSummary] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var currentSessionID: String?
    @Published private(set) var isCurrentSessionPinned = false
    @Published private(set) var revision = 0
    @Published private(set) var clockDate = Date()
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var globalAnalysis: [Int: ScopeAnalysis] = [:]
    let analysisCache = AnalysisCache()
    @Published var errorMessage: String?
    @Published var menuDisplay: MenuDisplayMode {
        didSet { UserDefaults.standard.set(menuDisplay.rawValue, forKey: "menuDisplay") }
    }
    @Published var chartDimension: ChartDimension {
        didSet { UserDefaults.standard.set(chartDimension.rawValue, forKey: "chartDimension") }
    }
    @Published var chartMetric: UsageMetric {
        didSet { UserDefaults.standard.set(chartMetric.rawValue, forKey: "chartMetric") }
    }
    @Published var chartRange: ChartRange {
        didSet { UserDefaults.standard.set(chartRange.rawValue, forKey: "chartRange") }
    }
    @Published var includeAutomatedTasks: Bool {
        didSet {
            UserDefaults.standard.set(includeAutomatedTasks, forKey: "includeAutomatedTasks")
            rebuildDerivedData()
        }
    }
    @Published var showCost: Bool {
        didSet { UserDefaults.standard.set(showCost, forKey: "showCost") }
    }
    @Published var showUsagePlan: Bool {
        didSet {
            UserDefaults.standard.set(showUsagePlan, forKey: "showUsagePlan")
            if !showUsagePlan, menuDisplay == .pace { menuDisplay = .weekly }
        }
    }

    private var dataDirectory: URL
    private var indexer: UsageIndexer
    private let watcher = CodexFileWatcher()
    private var refreshTask: Task<Void, Never>?
    private var fallbackPollTask: Task<Void, Never>?
    private var refreshIndicatorTask: Task<Void, Never>?
    private var refreshInFlight = false
    private var hasStarted = false
    private var pendingRefresh = false
    private var changedURLs: Set<URL> = []
    private var calendarTask: Task<Void, Never>?
    private var backfillTask: Task<Void, Never>?
    private var derivationTask: Task<Void, Never>?
    private var lifecycleObservers: Set<AnyCancellable> = []
    private var generation = 0
    private var didRenderAudit = false
    private var analyticsInput: [String: SessionRecord] = [:]
    private var analyticsDay: Date?
    private var analyticsZone: TimeZone?
    private var watchedPaths: Set<String> = []

    init() {
        let defaults = UserDefaults.standard
        if Bundle.main.bundleIdentifier == "local.codexmonitor.candidate",
           !defaults.bool(forKey: "migratedPreferencesV7"),
           let old = defaults.persistentDomain(forName: "local.codexmonitor.app") {
            for key in ["menuDisplay", "chartDimension", "chartMetric", "chartRange", "includeAutomatedTasks", "showCost", "showUsagePlan", "codexDataDirectory", "showDockIcon", "hasCompletedOnboarding"] where defaults.object(forKey: key) == nil {
                if let value = old[key] { defaults.set(value, forKey: key) }
            }
            defaults.set(true, forKey: "migratedPreferencesV7")
        }
        menuDisplay = MenuDisplayMode(rawValue: defaults.string(forKey: "menuDisplay") ?? "weekly") ?? .weekly
        chartDimension = ChartDimension(rawValue: defaults.string(forKey: "chartDimension") ?? "date") ?? .date
        chartMetric = UsageMetric(rawValue: defaults.string(forKey: "chartMetric") ?? "total") ?? .total
        chartRange = ChartRange(rawValue: defaults.integer(forKey: "chartRange")) ?? .seven
        includeAutomatedTasks = defaults.object(forKey: "includeAutomatedTasks") as? Bool ?? true
        showCost = defaults.object(forKey: "showCost") as? Bool ?? true
        showUsagePlan = defaults.object(forKey: "showUsagePlan") as? Bool ?? true
        currentSessionID = nil
        isCurrentSessionPinned = false
        let saved = UserDefaults.standard.string(forKey: "codexDataDirectory")
        let environmentPath = ProcessInfo.processInfo.environment["CODEX_MONITOR_DATA_DIR"]
        let directory = environmentPath.map(URL.init(fileURLWithPath:)) ?? saved.map(URL.init(fileURLWithPath:)) ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        dataDirectory = directory
        indexer = UsageIndexer(dataDirectory: directory)
        if !showUsagePlan, menuDisplay == .pace { menuDisplay = .weekly }
    }

    var isCodexDetected: Bool {
        FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent("sessions").path)
    }

    var menuTitle: String {
        switch menuDisplay {
        case .weekly:
            if let quota = currentQuota { return "周 \(UsageFormatters.percent(quota.remainingPercent))" }
            return "周 --"
        case .pace:
            guard let plan = quotaPlan else { return "节奏 --" }
            return plan.paceDifference > 0
                ? "快 \(UsageFormatters.percent(plan.paceDifference))"
                : "余裕 \(UsageFormatters.percent(abs(plan.paceDifference)))"
        case .session:
            if let session = currentSession { return UsageFormatters.compactTokens(session.total.total) }
            return "Token --"
        case .cacheHitRate:
            return "缓存 \(UsageFormatters.cacheRate(currentSession?.total))"
        case .today:
            return "今日 \(UsageFormatters.compactTokens(globalAnalysis[30]?.daily.last?.usage.total ?? 0))"
        case .projectCost:
            guard let project = currentProject else { return "项目 --" }
            return UsageFormatters.cost(project.cost)
        case .iconOnly:
            return ""
        }
    }

    var visibleSessions: [SessionRecord] {
        guard !includeAutomatedTasks else { return snapshot.sessions }
        return snapshot.sessions.filter { $0.model != "codex-auto-review" }
    }

    var currentSessionCandidates: [SessionRecord] {
        visibleSessions
            .filter { !$0.isSubtask && $0.sourceKind != "subagent" && $0.model != "codex-auto-review" }
            .sorted { lhs, rhs in
                if lhs.isRunning != rhs.isRunning { return lhs.isRunning && !rhs.isRunning }
                let lhsActivity = lhs.lastTaskStartedAt ?? lhs.updatedAt
                let rhsActivity = rhs.lastTaskStartedAt ?? rhs.updatedAt
                return lhsActivity > rhsActivity
            }
    }

    var currentSession: SessionRecord? {
        if let currentSessionID, let selected = currentSessionCandidates.first(where: { $0.id == currentSessionID }) {
            return selected
        }
        return currentSessionCandidates.first
    }

    var currentProject: ProjectSummary? {
        guard let projectID = currentSession?.projectID else { return projects.first }
        return projects.first { $0.id == projectID }
    }

    var currentQuota: QuotaWindow? {
        guard let quota = snapshot.quotaByKind[.weekly], quota.isCurrent(at: clockDate) else { return nil }
        return quota
    }

    var quotaPlan: QuotaUsagePlan? {
        QuotaPlanner.makePlan(
            quota: currentQuota,
            history: snapshot.quotaHistory, now: clockDate
        )
    }

    func start() {
        guard !hasStarted else { return }
        if Bundle.main.bundleIdentifier?.hasPrefix("local.codexmonitor.benchmark.") == true {
            let env = ProcessInfo.processInfo.environment
            guard env["CODEX_MONITOR_QA"] == "1",
                  env["CODEX_MONITOR_DATA_DIR"]?.hasPrefix("/private/tmp/") == true,
                  env["CODEX_MONITOR_STORE_PATH"]?.hasPrefix("/private/tmp/") == true else {
                errorMessage = "验证副本缺少隔离参数，请通过验证脚本运行。"
                return
            }
        }
        hasStarted = true
        if fallbackPollTask == nil {
            fallbackPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(300))
                    guard !Task.isCancelled else { return }
                    await self?.refresh(showProgress: false)
                }
            }
        }
        calendarTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.clockDate = Date()
                if let result = await self.indexer.refreshCalendar(now: self.clockDate) { self.accept(result.snapshot) }
                self.updateCurrentSessionSelection()
            }
        }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.clockDate = Date(); self?.scheduleRefresh()
            }.store(in: &lifecycleObservers)
        NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.clockDate = Date()
                    let requestGeneration = self.generation
                    if let result = await self.indexer.refreshCalendar(now: self.clockDate), requestGeneration == self.generation {
                        self.accept(result.snapshot)
                    }
                }
            }.store(in: &lifecycleObservers)
        Task { await refresh() }
    }

    func refresh(showProgress: Bool = true) async {
        guard !refreshInFlight else { pendingRefresh = true; return }
        refreshInFlight = true
        let requestGeneration = generation
        let changed = changedURLs
        changedURLs = []
        if showProgress {
            refreshIndicatorTask?.cancel()
            refreshIndicatorTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self, self.refreshInFlight else { return }
                self.isRefreshing = true
            }
        }
        errorMessage = nil
        do {
            if snapshot.sessions.isEmpty {
                let cached = try await indexer.loadSnapshot()
                if !cached.sessions.isEmpty, requestGeneration == generation { accept(cached) }
            }
            let result = try await indexer.refreshIfNeeded(changedURLs: changed.isEmpty ? nil : changed)
            guard requestGeneration == generation else { finishRefresh(); return }
            lastCheckedAt = Date()
            clockDate = Date()
            if result.didChange || snapshot.sessions.isEmpty {
                accept(result.snapshot)
                NotificationManager.shared.evaluate(snapshot: result.snapshot)
            } else {
                updateCurrentSessionSelection()
            }
            configureWatcher()
            startBackfill()
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshIndicatorTask?.cancel()
        refreshIndicatorTask = nil
        finishRefresh()
    }

    private func finishRefresh() {
        refreshInFlight = false
        isRefreshing = false
        if pendingRefresh || !changedURLs.isEmpty {
            pendingRefresh = false
            Task { await refresh(showProgress: false) }
        }
    }

    func scheduleRefresh(_ url: URL? = nil) {
        if let url { changedURLs.insert(url) }
        if refreshInFlight { pendingRefresh = true }
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.refreshTask = nil
            await self?.refresh(showProgress: false)
        }
    }

    func rebuild() async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        isRefreshing = true
        backfillTask?.cancel(); backfillTask = nil
        do {
            accept(try await indexer.rebuildFully())
            configureWatcher()
        } catch {
            errorMessage = error.localizedDescription
        }
        finishRefresh()
    }

    func clearHistory() async {
        do {
            backfillTask?.cancel(); backfillTask = nil
            accept(try await indexer.clearMonitorHistory())
        }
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
        generation += 1
        backfillTask?.cancel(); backfillTask = nil
        calendarTask?.cancel(); calendarTask = nil
        lifecycleObservers.removeAll()
        dataDirectory = url
        UserDefaults.standard.set(url.path, forKey: "codexDataDirectory")
        indexer = UsageIndexer(dataDirectory: url)
        fallbackPollTask?.cancel()
        fallbackPollTask = nil
        watcher.stop()
        watchedPaths = []
        currentSessionID = nil
        isCurrentSessionPinned = false
        snapshot = MonitorSnapshot()
        projects = []
        hasStarted = false
        start()
    }

    func selectCurrentSession(_ id: String) {
        guard currentSessionCandidates.contains(where: { $0.id == id }) else { return }
        currentSessionID = id
        isCurrentSessionPinned = true
    }

    func useAutomaticCurrentSession() {
        isCurrentSessionPinned = false
        currentSessionID = nil
        updateCurrentSessionSelection()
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
        let source = indexer
        let requestGeneration = generation
        Task {
            let urls = await source.watchedURLs
            guard requestGeneration == generation else { return }
            let paths = Set(urls.map(\.path))
            guard paths != watchedPaths else { return }
            watchedPaths = paths
            watcher.watch(urls) { [weak self] url in
                Task { @MainActor in self?.scheduleRefresh(url) }
            }
        }
    }

    private func updateCurrentSessionSelection() {
        let candidates = currentSessionCandidates
        if isCurrentSessionPinned,
           let currentSessionID,
           candidates.contains(where: { $0.id == currentSessionID }) {
            return
        }
        isCurrentSessionPinned = false
        if let currentSessionID,
           let selected = candidates.first(where: { $0.id == currentSessionID }),
           selected.isRunning {
            return
        }
        currentSessionID = candidates.first(where: \.isRunning)?.id ?? candidates.first?.id
    }

    private func accept(_ next: MonitorSnapshot) {
        snapshot = next
        QAMetrics.record(next)
        revision += 1
        rebuildDerivedData()
    }

    private func rebuildDerivedData() {
        derivationTask?.cancel()
        let sessions = visibleSessions
        let now = clockDate
        let capturedRevision = revision
        let day = Calendar.current.startOfDay(for: now)
        let zone = Calendar.current.timeZone
        let needsAnalytics = analyticsDay != day || analyticsZone != zone || sessions.count != analyticsInput.count || sessions.contains {
            guard let old = analyticsInput[$0.id] else { return true }
            return old.usagePoints != $0.usagePoints || old.pricingSummary != $0.pricingSummary || old.distributionIsComplete != $0.distributionIsComplete
        }
        derivationTask = Task {
            let result = await Task.detached(priority: .utility) {
                let projects = UsageAggregation.projects(from: sessions)
                let analyses = needsAnalytics ? Dictionary(uniqueKeysWithValues: [7, 14, 30].map {
                    ($0, ScopeAnalysis(sessions: sessions, days: $0, now: now))
                }) : nil
                return (projects, analyses)
            }.value
            guard !Task.isCancelled, capturedRevision == revision else { return }
            projects = result.0
            if let analyses = result.1 { globalAnalysis = analyses }
            analyticsInput = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
            analyticsDay = day; analyticsZone = zone
            updateCurrentSessionSelection()
            if !didRenderAudit, !snapshot.isIndexing,
               let output = ProcessInfo.processInfo.environment["CODEX_MONITOR_UI_AUDIT"] {
                didRenderAudit = true
                do {
                    let analysis = await analysisCache.analysis(sessions: currentProject?.sessions ?? visibleSessions,
                                                               revision: revision, days: chartRange.rawValue, now: clockDate)
                    try await NativeUIAudit.render(model: self, directory: URL(fileURLWithPath: output), analysis: analysis)
                }
                catch { errorMessage = "界面验证输出失败：" + error.localizedDescription }
            }
        }
    }

    private func startBackfill() {
        guard backfillTask == nil, snapshot.isIndexing else { return }
        let source = indexer
        let requestGeneration = generation
        backfillTask = Task { [weak self] in
            var lastPublished = Date.distantPast
            do {
                while !Task.isCancelled, let result = try await source.backfillNext() {
                    guard let self, requestGeneration == self.generation else { return }
                    if result.didChange && (Date().timeIntervalSince(lastPublished) > 0.5 || !result.snapshot.isIndexing) {
                        self.accept(result.snapshot); lastPublished = Date()
                    }
                    try await Task.sleep(for: .milliseconds(30))
                }
                guard let self, !Task.isCancelled else { return }
                self.accept(await source.currentSnapshot())
                self.configureWatcher()
            } catch is CancellationError {} catch { self?.errorMessage = error.localizedDescription }
            self?.backfillTask = nil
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
        if defaults.bool(forKey: "notifyQuota") {
            for kind in [QuotaKind.weekly] {
                guard let quota = snapshot.quotaByKind[kind], quota.isCurrent(), quota.remainingPercent < 20 else { continue }
                let resetKey = quota.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "unknown"
                let key = "notified.\(kind.rawValue).\(resetKey).20"
                guard !defaults.bool(forKey: key) else { continue }
                defaults.set(true, forKey: key)

                let content = UNMutableNotificationContent()
                content.title = "每周额度不足"
                content.body = "剩余 \(UsageFormatters.percent(quota.remainingPercent))。\(UsageFormatters.countdown(to: quota.resetsAt))"
                content.sound = .default
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
            }
        }

        if defaults.bool(forKey: "notifyUsagePlan"),
           let plan = QuotaPlanner.makePlan(
               quota: snapshot.quotaByKind[.weekly],
               history: snapshot.quotaHistory
           ), plan.status != .onTrack {
            let resetKey = String(Int(plan.cycleEnd.timeIntervalSince1970))
            let level = plan.status == .critical ? "critical" : "caution"
            let key = "notified.plan.\(resetKey).\(level)"
            guard !defaults.bool(forKey: key) else { return }
            defaults.set(true, forKey: key)

            let content = UNMutableNotificationContent()
            content.title = plan.status == .critical ? "每周用量节奏过快" : "每周用量超过计划"
            content.body = "已用 \(UsageFormatters.percent(plan.actualUsedPercent))，计划 \(UsageFormatters.percent(plan.plannedUsedPercent))，快 \(UsageFormatters.percent(max(0, plan.paceDifference)))。剩余时间建议每 24 小时不超过 \(UsageFormatters.percent(plan.dynamicDailyPercent))。"
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        }
    }
}
