import Foundation

public struct ProjectSummary: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sessions: [SessionRecord]
    public var usage: TokenUsage
    public var cost: CostEstimate
    public var updatedAt: Date
    public var runningTaskCount: Int
    public var conversations: [ConversationSummary]
    public var unlinkedTaskSessions: [SessionRecord]

    public init(id: String, name: String, sessions: [SessionRecord]) {
        self.id = id
        self.name = name
        self.sessions = sessions.sorted { $0.updatedAt > $1.updatedAt }
        self.usage = sessions.reduce(.zero) { $0 + $1.total }
        self.cost = sessions.reduce(.zero) { $0 + PricingCatalog.estimate(session: $1) }
        self.updatedAt = sessions.map(\.updatedAt).max() ?? .distantPast
        self.runningTaskCount = sessions.count(where: \.isRunning)
        let conversationSummaries = Self.buildConversations(from: sessions)
        self.conversations = conversationSummaries
        let linkedIDs = Set(conversationSummaries.flatMap(\.sessions).map(\.id))
        self.unlinkedTaskSessions = sessions.filter { !linkedIDs.contains($0.id) }
    }

    public var rootSessions: [SessionRecord] {
        let ids = Set(sessions.map(\.id))
        return sessions.filter { session in
            guard let parent = session.parentSessionID else { return true }
            return !ids.contains(parent)
        }
    }

    public func children(of sessionID: String) -> [SessionRecord] {
        sessions.filter { $0.parentSessionID == sessionID }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func buildConversations(from sessions: [SessionRecord]) -> [ConversationSummary] {
        let sessionsByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        let sessionIDs = Set(sessionsByID.keys)
        let childrenByParent = Dictionary(grouping: sessions.compactMap { session -> (String, SessionRecord)? in
            guard let parentID = session.parentSessionID else { return nil }
            return (parentID, session)
        }, by: \.0).mapValues { $0.map(\.1) }
        let roots = sessions.filter { session in
            guard let parentID = session.parentSessionID else { return true }
            return !sessionIDs.contains(parentID)
        }
        .filter { $0.sourceKind != "subagent" && $0.model != "codex-auto-review" }

        var result: [ConversationSummary] = []
        for root in roots.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            var members: [SessionRecord] = []
            var queue = [root.id]
            var visited: Set<String> = []
            while !queue.isEmpty {
                let id = queue.removeFirst()
                guard visited.insert(id).inserted, let session = sessionsByID[id] else { continue }
                members.append(session)
                queue.append(contentsOf: childrenByParent[id, default: []].map(\.id))
            }
            result.append(ConversationSummary(root: root, sessions: members))
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func conversation(containing sessionID: String) -> ConversationSummary? {
        conversations.first { conversation in conversation.sessions.contains { $0.id == sessionID } }
    }

}

public struct ConversationSummary: Identifiable, Equatable, Sendable {
    public var root: SessionRecord
    public var sessions: [SessionRecord]
    public var usage: TokenUsage
    public var cost: CostEstimate
    public var updatedAt: Date
    public var runningTaskCount: Int

    public var id: String { root.id }
    public var title: String { root.conversationLabel }
    public var subtaskCount: Int { max(0, sessions.count - 1) }

    public init(root: SessionRecord, sessions: [SessionRecord]) {
        self.root = root
        self.sessions = sessions.sorted { $0.updatedAt > $1.updatedAt }
        self.usage = sessions.reduce(.zero) { $0 + $1.total }
        self.cost = sessions.reduce(.zero) { $0 + PricingCatalog.estimate(session: $1) }
        self.updatedAt = sessions.map(\.updatedAt).max() ?? root.updatedAt
        self.runningTaskCount = sessions.count(where: \.isRunning)
    }

    public var subtasks: [SessionRecord] {
        sessions.filter { $0.id != root.id }.sorted { lhs, rhs in
            if lhs.agentDepth == rhs.agentDepth { return lhs.updatedAt > rhs.updatedAt }
            return (lhs.agentDepth ?? 1) < (rhs.agentDepth ?? 1)
        }
    }
}

public struct ProjectUsageSlice: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var usage: TokenUsage
    public var cost: CostEstimate
    public var sessionCount: Int

    public init(id: String, name: String, usage: TokenUsage, cost: CostEstimate, sessionCount: Int) {
        self.id = id
        self.name = name
        self.usage = usage
        self.cost = cost
        self.sessionCount = sessionCount
    }
}

public enum UsageBreakdownDimension: String, CaseIterable, Sendable {
    case model
    case reasoningEffort
}

public struct UsageBreakdownSlice: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var usage: TokenUsage
    public var cost: CostEstimate
    public var sessionCount: Int

    public init(id: String, label: String, usage: TokenUsage, cost: CostEstimate, sessionCount: Int) {
        self.id = id
        self.label = label
        self.usage = usage
        self.cost = cost
        self.sessionCount = sessionCount
    }
}

public struct UsageWindowSummary: Equatable, Sendable {
    public var usage: TokenUsage
    public var cost: CostEstimate
    public var sessionCount: Int

    public init(usage: TokenUsage = .zero, cost: CostEstimate = .zero, sessionCount: Int = 0) {
        self.usage = usage
        self.cost = cost
        self.sessionCount = sessionCount
    }
}

public enum UsageAggregation {
    public static func projects(from sessions: [SessionRecord]) -> [ProjectSummary] {
        Dictionary(grouping: sessions, by: \.projectID)
            .map { key, value in ProjectSummary(id: key, name: value.first?.project ?? "未知项目", sessions: value) }
            .sorted { lhs, rhs in
                if lhs.updatedAt == rhs.updatedAt { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    public static func projectUsage(
        from sessions: [SessionRecord],
        calendar: Calendar = .current,
        now: Date = Date(),
        days: Int
    ) -> [ProjectUsageSlice] {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
        var usageByProject: [String: TokenUsage] = [:]
        var costByProject: [String: CostEstimate] = [:]
        var sessionsByProject: [String: Set<String>] = [:]
        var names: [String: String] = [:]

        for session in sessions {
            for point in session.usagePoints where point.timestamp >= start && point.timestamp <= now && point.attribution == nil {
                usageByProject[session.projectID, default: .zero] += point.delta
                costByProject[session.projectID, default: .zero] += PricingCatalog.estimate(
                    point.delta,
                    model: point.model,
                    serviceTier: point.serviceTier,
                    isLongContext: point.isLongContext
                )
                sessionsByProject[session.projectID, default: []].insert(session.id)
                names[session.projectID] = session.project
            }
        }

        return usageByProject.map { id, usage in
            ProjectUsageSlice(
                id: id,
                name: names[id] ?? "未知项目",
                usage: usage,
                cost: costByProject[id, default: .zero],
                sessionCount: sessionsByProject[id, default: []].count
            )
        }
        .sorted { $0.usage.total > $1.usage.total }
    }

    public static func windowSummary(
        from sessions: [SessionRecord],
        calendar: Calendar = .current,
        now: Date = Date(),
        days: Int
    ) -> UsageWindowSummary {
        let start = rangeStart(calendar: calendar, now: now, days: days)
        var usage = TokenUsage.zero
        var cost = CostEstimate.zero
        var sessionIDs: Set<String> = []
        for session in sessions {
            for point in session.usagePoints where point.timestamp >= start && point.timestamp <= now && point.attribution == nil {
                usage += point.delta
                cost += PricingCatalog.estimate(
                    point.delta,
                    model: point.model,
                    serviceTier: point.serviceTier,
                    isLongContext: point.isLongContext
                )
                sessionIDs.insert(session.id)
            }
        }
        return UsageWindowSummary(usage: usage, cost: cost, sessionCount: sessionIDs.count)
    }

    public static func breakdown(
        from sessions: [SessionRecord],
        by dimension: UsageBreakdownDimension,
        calendar: Calendar = .current,
        now: Date = Date(),
        days: Int
    ) -> [UsageBreakdownSlice] {
        let start = rangeStart(calendar: calendar, now: now, days: days)
        var usageByKey: [String: TokenUsage] = [:]
        var costByKey: [String: CostEstimate] = [:]
        var sessionsByKey: [String: Set<String>] = [:]

        for session in sessions {
            for point in session.usagePoints where point.timestamp >= start && point.timestamp <= now && point.attribution == nil {
                let key: String
                switch dimension {
                case .model:
                    key = (point.model ?? "模型不可用").lowercased()
                case .reasoningEffort:
                    key = (point.reasoningEffort ?? "强度不可用").lowercased()
                }
                usageByKey[key, default: .zero] += point.delta
                costByKey[key, default: .zero] += PricingCatalog.estimate(
                    point.delta,
                    model: point.model,
                    serviceTier: point.serviceTier,
                    isLongContext: point.isLongContext
                )
                sessionsByKey[key, default: []].insert(session.id)
            }
        }

        return usageByKey.map { key, usage in
            UsageBreakdownSlice(
                id: key,
                label: breakdownLabel(for: key, dimension: dimension),
                usage: usage,
                cost: costByKey[key, default: .zero],
                sessionCount: sessionsByKey[key, default: []].count
            )
        }
        .sorted { $0.usage.total > $1.usage.total }
    }

    private static func rangeStart(calendar: Calendar, now: Date, days: Int) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
    }

    private static func breakdownLabel(for key: String, dimension: UsageBreakdownDimension) -> String {
        switch dimension {
        case .model:
            switch key {
            case "gpt-6-astra": return "ASTRA"
            case "gpt-5.6-sol": return "SOL"
            case "gpt-5.6-terra": return "TERRA"
            case "gpt-5.6-luna": return "LUNA"
            case "codex-auto-review": return "自动审查"
            case "模型不可用": return "模型不可用"
            default: return key
            }
        case .reasoningEffort:
            switch key {
            case "low": return "Low"
            case "medium", "mid": return "Medium"
            case "high": return "High"
            case "xhigh", "extra_high": return "XHigh"
            case "max": return "Max"
            case "ultra": return "Ultra"
            case "强度不可用": return "强度不可用"
            default: return key
            }
        }
    }
}
