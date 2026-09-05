import Foundation

public enum MetricReliability: String, Codable, Sendable {
    case exact
    case derived
    case estimated
    case unavailable
}

public struct TokenUsage: Codable, Equatable, Sendable {
    public var input: Int64
    public var cached: Int64
    public var cacheWrite: Int64
    public var output: Int64
    public var reasoning: Int64
    public var total: Int64
    public var missingFields: Set<String>?

    public init(input: Int64 = 0, cached: Int64 = 0, cacheWrite: Int64 = 0, output: Int64 = 0, reasoning: Int64 = 0, total: Int64 = 0, missingFields: Set<String>? = nil) {
        self.input = input
        self.cached = cached
        self.cacheWrite = cacheWrite
        self.output = output
        self.reasoning = reasoning
        self.total = total
        self.missingFields = missingFields?.isEmpty == true ? nil : missingFields
    }

    public static let zero = TokenUsage()

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: lhs.input + rhs.input,
            cached: lhs.cached + rhs.cached,
            cacheWrite: lhs.cacheWrite + rhs.cacheWrite,
            output: lhs.output + rhs.output,
            reasoning: lhs.reasoning + rhs.reasoning,
            total: lhs.total + rhs.total,
            missingFields: (lhs.missingFields ?? []).union(rhs.missingFields ?? [])
        )
    }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) { lhs = lhs + rhs }

    public static func - (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(input: lhs.input - rhs.input, cached: lhs.cached - rhs.cached,
                   cacheWrite: lhs.cacheWrite - rhs.cacheWrite, output: lhs.output - rhs.output,
                   reasoning: lhs.reasoning - rhs.reasoning, total: lhs.total - rhs.total,
                   missingFields: (lhs.missingFields ?? []).union(rhs.missingFields ?? []))
    }

    public var cacheRatio: Double? {
        guard input > 0, cached >= 0, cached <= input,
              !["input", "cached", "accounting"].contains(where: { missingFields?.contains($0) == true }) else { return nil }
        return Double(cached) / Double(input)
    }
    public var hasNegativeComponent: Bool { [input, cached, cacheWrite, output, reasoning, total].contains { $0 < 0 } }
    public var hasValidTotals: Bool {
        !hasNegativeComponent && total == input + output && !["input", "output", "total"].contains { missingFields?.contains($0) == true }
    }
    public var hasChanges: Bool { [input, cached, cacheWrite, output, reasoning, total].contains { $0 != 0 } }
    public var uncachedInput: Int64 { max(0, input - cached - cacheWrite) }

}

public enum UsageMetric: String, Codable, CaseIterable, Identifiable, Sendable {
    case total, input, cached, cacheWrite, output, reasoning

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .total: "总计"
        case .input: "输入"
        case .cached: "缓存"
        case .cacheWrite: "缓存写入"
        case .output: "输出"
        case .reasoning: "推理"
        }
    }

    public func value(in usage: TokenUsage) -> Int64 {
        switch self {
        case .total: usage.total
        case .input: usage.input
        case .cached: usage.cached
        case .cacheWrite: usage.cacheWrite
        case .output: usage.output
        case .reasoning: usage.reasoning
        }
    }
}

public struct UsagePoint: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var delta: TokenUsage
    public var model: String?
    public var reasoningEffort: String?
    public var serviceTier: String?
    public var isLongContext: Bool?
    public var attribution: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        delta: TokenUsage,
        model: String? = nil,
        reasoningEffort: String? = nil,
        serviceTier: String? = nil,
        isLongContext: Bool? = nil,
        attribution: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.delta = delta
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
        self.isLongContext = isLongContext
        self.attribution = attribution
    }
}

public enum QuotaKind: String, Codable, CaseIterable, Sendable {
    case weekly

    public var label: String {
        switch self {
        case .weekly: "每周额度"
        }
    }
}

public struct QuotaWindow: Codable, Equatable, Sendable {
    public var kind: QuotaKind
    public var limitID: String?
    public var limitName: String?
    public var usedPercent: Double
    public var windowMinutes: Int
    public var resetsAt: Date?
    public var capturedAt: Date
    public var reliability: MetricReliability

    public init(
        kind: QuotaKind,
        limitID: String? = nil,
        limitName: String? = nil,
        usedPercent: Double,
        windowMinutes: Int,
        resetsAt: Date?,
        capturedAt: Date,
        reliability: MetricReliability = .exact
    ) {
        self.kind = kind
        self.limitID = limitID
        self.limitName = limitName
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
        self.capturedAt = capturedAt
        self.reliability = reliability
    }

    public func isCurrent(at now: Date = Date()) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt > now && capturedAt <= now && windowMinutes == 10080 &&
            capturedAt >= resetsAt.addingTimeInterval(-Double(windowMinutes) * 60)
    }

    public var remainingPercent: Double { max(0, 100 - usedPercent) }

    public var isGlobalCodexQuota: Bool {
        guard let limitID = limitID?.trimmingCharacters(in: .whitespacesAndNewlines), !limitID.isEmpty else {
            return true
        }
        return limitID.caseInsensitiveCompare("codex") == .orderedSame
    }
}

public struct QuotaUsageSample: Codable, Equatable, Sendable {
    public var kind: QuotaKind
    public var limitID: String?
    public var limitName: String?
    public var usedPercent: Double
    public var resetsAt: Date?
    public var capturedAt: Date

    public init(
        kind: QuotaKind,
        limitID: String? = nil,
        limitName: String? = nil,
        usedPercent: Double,
        resetsAt: Date?,
        capturedAt: Date
    ) {
        self.kind = kind
        self.limitID = limitID
        self.limitName = limitName
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
        self.capturedAt = capturedAt
    }

    public init(quota: QuotaWindow) {
        self.init(
            kind: quota.kind,
            limitID: quota.limitID,
            limitName: quota.limitName,
            usedPercent: quota.usedPercent,
            resetsAt: quota.resetsAt,
            capturedAt: quota.capturedAt
        )
    }
}

public struct AccountingAnomaly: Codable, Equatable, Sendable {
    public var timestamp: Date?
    public var previous: TokenUsage?
    public var reported: TokenUsage
    public var reason: String
}

public struct SessionRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var filePath: String
    public var projectID: String
    public var project: String
    public var conversationTitle: String?
    public var model: String?
    public var modelIsInferred: Bool
    public var reasoningEffort: String?
    public var serviceTier: String?
    public var forkedFromID: String?
    public var inheritedUsage: TokenUsage?
    public var isReadingInheritedHistory: Bool?
    public var sourceKind: String?
    public var parentSessionID: String?
    public var agentDepth: Int?
    public var agentPath: String?
    public var agentNickname: String?
    public var activeTurnID: String?
    public var lastTaskStartedAt: Date?
    public var lastTaskCompletedAt: Date?
    public var isFullyIndexed: Bool
    public var startedAt: Date
    public var updatedAt: Date
    public var total: TokenUsage
    public var lastCumulative: TokenUsage?
    public var lastRequest: TokenUsage?
    public var contextWindow: Int64?
    public var compactionCount: Int
    public var lastCompactionAt: Date?
    public var usagePoints: [UsagePoint]
    public var adjustments: [UsagePoint]?
    public var lastReportedCumulative: TokenUsage?
    public var lastUsageAt: Date?
    public var lastUsageTurnID: String?
    public var awaitingFirstUsage: Bool?
    public var accountingIssue: String?
    public var accountingAnomalies: [AccountingAnomaly]?
    public var sourceIssue: String?
    public var needsBackfill: Bool?
    public var pricingSummary: CostEstimate?

    public init(
        id: String,
        filePath: String,
        projectID: String = "unknown",
        project: String = "未知项目",
        conversationTitle: String? = nil,
        model: String? = nil,
        modelIsInferred: Bool = false,
        reasoningEffort: String? = nil,
        serviceTier: String? = nil,
        sourceKind: String? = nil,
        parentSessionID: String? = nil,
        agentDepth: Int? = nil,
        agentPath: String? = nil,
        agentNickname: String? = nil,
        activeTurnID: String? = nil,
        lastTaskStartedAt: Date? = nil,
        lastTaskCompletedAt: Date? = nil,
        isFullyIndexed: Bool = false,
        startedAt: Date,
        updatedAt: Date,
        total: TokenUsage = .zero,
        lastCumulative: TokenUsage? = nil,
        lastRequest: TokenUsage? = nil,
        contextWindow: Int64? = nil,
        compactionCount: Int = 0,
        lastCompactionAt: Date? = nil,
        usagePoints: [UsagePoint] = []
    ) {
        self.id = id
        self.filePath = filePath
        self.projectID = projectID
        self.project = project
        self.conversationTitle = conversationTitle
        self.model = model
        self.modelIsInferred = modelIsInferred
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
        self.sourceKind = sourceKind
        self.parentSessionID = parentSessionID
        self.agentDepth = agentDepth
        self.agentPath = agentPath
        self.agentNickname = agentNickname
        self.activeTurnID = activeTurnID
        self.lastTaskStartedAt = lastTaskStartedAt
        self.lastTaskCompletedAt = lastTaskCompletedAt
        self.isFullyIndexed = isFullyIndexed
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.total = total
        self.lastCumulative = lastCumulative
        self.lastRequest = lastRequest
        self.contextWindow = contextWindow
        self.compactionCount = compactionCount
        self.lastCompactionAt = lastCompactionAt
        self.usagePoints = usagePoints
    }

    public var allUsagePoints: [UsagePoint] { usagePoints + (adjustments ?? []) }
    public var distributionIsComplete: Bool { isFullyIndexed && accountingIssue == nil && sourceIssue == nil && !(needsBackfill ?? false) }
    public var qualityLabel: String {
        if let sourceIssue { return sourceIssue }
        if let accountingIssue { return accountingIssue }
        if usagePoints.contains(where: { $0.attribution != nil }) { return "部分历史未归属" }
        return distributionIsComplete ? "完整历史" : "历史待补齐"
    }

    public var contextUsed: Int64? {
        guard let input = lastRequest?.input, contextWindow != nil else { return nil }
        return input
    }

    public var contextFraction: Double? {
        guard let used = contextUsed, let window = contextWindow, window > 0 else { return nil }
        return min(max(Double(used) / Double(window), 0), 1)
    }

    public var isSubtask: Bool { parentSessionID != nil || sourceKind == "subagent" }

    public var isRunning: Bool {
        activeTurnID != nil && updatedAt > Date().addingTimeInterval(-15 * 60)
    }

    public var taskLabel: String {
        if model == "codex-auto-review" { return "自动审查" }
        if let agentNickname, !agentNickname.isEmpty { return agentNickname }
        if let agentPath, !agentPath.isEmpty {
            return URL(fileURLWithPath: agentPath).lastPathComponent.replacingOccurrences(of: "_", with: " ")
        }
        return isSubtask ? "子任务" : "主任务"
    }

    public var conversationLabel: String {
        if let title = conversationTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return "未命名对话 · " + startedAt.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }

    public var reasoningEffortLabel: String {
        guard let reasoningEffort else { return "强度不可用" }
        switch reasoningEffort.lowercased() {
        case "low": return "Low"
        case "medium", "mid": return "Medium"
        case "high": return "High"
        case "xhigh", "extra_high": return "XHigh"
        case "max": return "Max"
        case "ultra": return "Ultra"
        default: return reasoningEffort
        }
    }

    public var modelLabel: String {
        guard let model else { return "模型不可用" }
        return modelIsInferred ? "\(model) · 推断" : model
    }
}

public struct DailyUsage: Identifiable, Equatable, Sendable {
    public var date: Date
    public var usage: TokenUsage
    public var sessionCount: Int
    public var id: Date { date }

    public init(date: Date, usage: TokenUsage, sessionCount: Int) {
        self.date = date
        self.usage = usage
        self.sessionCount = sessionCount
    }
}

public struct IndexState: Codable, Equatable, Sendable {
    public var schemaVersion: Int = 7
    public var parserVersion: Int? = 2
    public var dataDirectoryIdentity: String?
    public var sourceStamps: [String: SourceStamp]?
    public var offsets: [String: Int64] = [:]
    public var pathToSession: [String: String] = [:]
    public var sessions: [String: SessionRecord] = [:]
    public var quotaByKind: [QuotaKind: QuotaWindow] = [:]
    public var quotaHistory: [QuotaUsageSample] = []
    public var malformedLineCount: Int = 0
    public var unknownEventCount: Int = 0

    public init() {}
}

public struct MonitorSnapshot: Sendable {
    public var sessions: [SessionRecord]
    public var quotaByKind: [QuotaKind: QuotaWindow]
    public var quotaHistory: [QuotaUsageSample]
    public var daily: [DailyUsage]
    public var malformedLineCount: Int
    public var isIndexing: Bool
    public var lastRefresh: Date?
    public var indexingIssues: [String] = []

    public init(
        sessions: [SessionRecord] = [],
        quotaByKind: [QuotaKind: QuotaWindow] = [:],
        quotaHistory: [QuotaUsageSample] = [],
        daily: [DailyUsage] = [],
        malformedLineCount: Int = 0,
        isIndexing: Bool = false,
        lastRefresh: Date? = nil,
        indexingIssues: [String] = []
    ) {
        self.sessions = sessions
        self.quotaByKind = quotaByKind
        self.quotaHistory = quotaHistory
        self.daily = daily
        self.malformedLineCount = malformedLineCount
        self.isIndexing = isIndexing
        self.lastRefresh = lastRefresh
        self.indexingIssues = indexingIssues
    }

    public var currentSession: SessionRecord? {
        sessions
            .filter { !$0.isSubtask && $0.sourceKind != "subagent" && $0.model != "codex-auto-review" }
            .max { $0.updatedAt < $1.updatedAt }
    }

    public var today: DailyUsage? {
        daily.first { Calendar.current.isDateInToday($0.date) }
    }
}

public struct IndexRefreshResult: Sendable {
    public var snapshot: MonitorSnapshot
    public var didChange: Bool

    public init(snapshot: MonitorSnapshot, didChange: Bool) {
        self.snapshot = snapshot
        self.didChange = didChange
    }
}
