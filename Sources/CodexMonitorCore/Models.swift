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
    public var output: Int64
    public var reasoning: Int64
    public var total: Int64

    public init(input: Int64 = 0, cached: Int64 = 0, output: Int64 = 0, reasoning: Int64 = 0, total: Int64 = 0) {
        self.input = input
        self.cached = cached
        self.output = output
        self.reasoning = reasoning
        self.total = total
    }

    public static let zero = TokenUsage()

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: lhs.input + rhs.input,
            cached: lhs.cached + rhs.cached,
            output: lhs.output + rhs.output,
            reasoning: lhs.reasoning + rhs.reasoning,
            total: lhs.total + rhs.total
        )
    }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) { lhs = lhs + rhs }

    public var cacheRatio: Double? {
        guard input > 0 else { return nil }
        return min(max(Double(cached) / Double(input), 0), 1)
    }
}

public struct UsagePoint: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var delta: TokenUsage

    public init(id: UUID = UUID(), timestamp: Date, delta: TokenUsage) {
        self.id = id
        self.timestamp = timestamp
        self.delta = delta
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
    public var usedPercent: Double
    public var windowMinutes: Int
    public var resetsAt: Date?
    public var capturedAt: Date
    public var reliability: MetricReliability

    public init(kind: QuotaKind, usedPercent: Double, windowMinutes: Int, resetsAt: Date?, capturedAt: Date, reliability: MetricReliability = .exact) {
        self.kind = kind
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
        self.capturedAt = capturedAt
        self.reliability = reliability
    }

    public var remainingPercent: Double { max(0, 100 - usedPercent) }
}

public struct SessionRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var filePath: String
    public var project: String
    public var model: String?
    public var startedAt: Date
    public var updatedAt: Date
    public var total: TokenUsage
    public var lastCumulative: TokenUsage?
    public var lastRequest: TokenUsage?
    public var contextWindow: Int64?
    public var compactionCount: Int
    public var lastCompactionAt: Date?
    public var usagePoints: [UsagePoint]

    public init(
        id: String,
        filePath: String,
        project: String = "未知项目",
        model: String? = nil,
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
        self.project = project
        self.model = model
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

    public var contextUsed: Int64? {
        guard let input = lastRequest?.input, contextWindow != nil else { return nil }
        return input
    }

    public var contextFraction: Double? {
        guard let used = contextUsed, let window = contextWindow, window > 0 else { return nil }
        return min(max(Double(used) / Double(window), 0), 1)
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
    public var schemaVersion: Int = 1
    public var offsets: [String: Int64] = [:]
    public var pathToSession: [String: String] = [:]
    public var sessions: [String: SessionRecord] = [:]
    public var quotaByKind: [QuotaKind: QuotaWindow] = [:]
    public var malformedLineCount: Int = 0
    public var unknownEventCount: Int = 0

    public init() {}
}

public struct MonitorSnapshot: Sendable {
    public var sessions: [SessionRecord]
    public var quotaByKind: [QuotaKind: QuotaWindow]
    public var daily: [DailyUsage]
    public var malformedLineCount: Int
    public var isIndexing: Bool
    public var lastRefresh: Date?

    public init(
        sessions: [SessionRecord] = [],
        quotaByKind: [QuotaKind: QuotaWindow] = [:],
        daily: [DailyUsage] = [],
        malformedLineCount: Int = 0,
        isIndexing: Bool = false,
        lastRefresh: Date? = nil
    ) {
        self.sessions = sessions
        self.quotaByKind = quotaByKind
        self.daily = daily
        self.malformedLineCount = malformedLineCount
        self.isIndexing = isIndexing
        self.lastRefresh = lastRefresh
    }

    public var currentSession: SessionRecord? { sessions.max { $0.updatedAt < $1.updatedAt } }

    public var today: DailyUsage? {
        daily.first { Calendar.current.isDateInToday($0.date) }
    }
}
