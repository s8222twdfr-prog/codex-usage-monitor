import Foundation

public struct ScopeAnalysis: Sendable {
    public var daily: [DailyUsage] = []
    public var window = UsageWindowSummary()
    public var models: [UsageBreakdownSlice] = []
    public var efforts: [UsageBreakdownSlice] = []
    public var projects: [ProjectUsageSlice] = []
    public var hasUnallocatedHistory = false
    public init() {}
    public init(sessions: [SessionRecord], days: Int, now: Date = Date(), calendar: Calendar = .current) {
        daily = UsageIndexer.aggregateDaily(sessions, calendar: calendar, now: now, days: days)
        window = UsageAggregation.windowSummary(from: sessions, calendar: calendar, now: now, days: days)
        models = UsageAggregation.breakdown(from: sessions, by: .model, calendar: calendar, now: now, days: days)
        efforts = UsageAggregation.breakdown(from: sessions, by: .reasoningEffort, calendar: calendar, now: now, days: days)
        projects = UsageAggregation.projectUsage(from: sessions, calendar: calendar, now: now, days: days)
        hasUnallocatedHistory = sessions.contains { !$0.distributionIsComplete || $0.usagePoints.contains { $0.attribution != nil } }
    }
}

public actor AnalysisCache {
    private var revision = -1
    private var values: [String: ScopeAnalysis] = [:]
    public init() {}
    public func analysis(sessions: [SessionRecord], revision: Int, days: Int, now: Date = Date()) -> ScopeAnalysis {
        if self.revision != revision { values = [:]; self.revision = revision }
        let key = sessions.map(\.id).sorted().joined(separator: ":") + ":\(days)"
        if let cached = values[key] { return cached }
        let result = ScopeAnalysis(sessions: sessions, days: days, now: now)
        values[key] = result
        return result
    }
}
