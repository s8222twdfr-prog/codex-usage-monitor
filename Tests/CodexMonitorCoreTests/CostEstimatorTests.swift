import Foundation
import Testing
@testable import CodexMonitorCore

@Test func standardSolCostUsesSeparateTokenBucketsWithoutDoubleCountingReasoning() {
    let usage = TokenUsage(
        input: 1_000_000,
        cached: 600_000,
        cacheWrite: 100_000,
        output: 100_000,
        reasoning: 80_000,
        total: 1_100_000
    )
    let cost = PricingCatalog.estimate(usage, model: "gpt-5.6-sol", serviceTier: "default", isLongContext: false)
    // 300K uncached × $5 + 600K cached × $0.50 + 100K writes × $6.25 + 100K output × $30.
    #expect(abs(cost.knownUSD - 5.425) < 0.000_001)
    #expect(abs(cost.outputUSD - 3) < 0.000_001)
    #expect(!cost.isPartial)
}

@Test func longContextAndUnknownModelsAreMarkedCorrectly() {
    let usage = TokenUsage(input: 1_000_000, output: 100_000, total: 1_100_000)
    let short = PricingCatalog.estimate(usage, model: "gpt-5.6-sol", serviceTier: "default", isLongContext: false)
    let long = PricingCatalog.estimate(usage, model: "gpt-5.6-sol", serviceTier: "default", isLongContext: true)
    #expect(long.knownUSD > short.knownUSD)

    let unknown = PricingCatalog.estimate(usage, model: "codex-auto-review", serviceTier: "default", isLongContext: false)
    #expect(unknown.isPartial)
    #expect(unknown.unpricedTokens == 1_100_000)
    #expect(unknown.unpricedModels.contains("codex-auto-review"))
}

@Test func projectAggregationSumsTasksAndPreservesHierarchy() {
    let now = Date()
    let root = SessionRecord(
        id: "root", filePath: "/tmp/root", projectID: "/work/app", project: "app",
        conversationTitle: "实现项目分析", model: "gpt-5.6-sol", reasoningEffort: "high", activeTurnID: "turn", startedAt: now, updatedAt: now,
        total: TokenUsage(input: 100, output: 10, total: 110)
    )
    let child = SessionRecord(
        id: "child", filePath: "/tmp/child", projectID: "/work/app", project: "app",
        model: "gpt-5.6-sol", sourceKind: "subagent", parentSessionID: "root", startedAt: now, updatedAt: now,
        total: TokenUsage(input: 50, output: 5, total: 55)
    )
    let project = UsageAggregation.projects(from: [root, child])[0]
    #expect(project.usage.total == 165)
    #expect(project.runningTaskCount == 1)
    #expect(project.rootSessions.map(\.id) == ["root"])
    #expect(project.children(of: "root").map(\.id) == ["child"])
    #expect(project.conversations.count == 1)
    #expect(project.conversations[0].title == "实现项目分析")
    #expect(project.conversations[0].usage.total == 165)
    #expect(project.conversations[0].subtaskCount == 1)
}

@Test func usageBreakdownSeparatesModelAndReasoningEffort() {
    let now = Date()
    let sol = SessionRecord(
        id: "sol", filePath: "/tmp/sol", projectID: "/work/app", project: "app",
        model: "gpt-5.6-sol", reasoningEffort: "high", startedAt: now, updatedAt: now,
        usagePoints: [UsagePoint(timestamp: now, delta: TokenUsage(input: 100, output: 10, total: 110), model: "gpt-5.6-sol", reasoningEffort: "high", isLongContext: false)]
    )
    let luna = SessionRecord(
        id: "luna", filePath: "/tmp/luna", projectID: "/work/app", project: "app",
        model: "gpt-5.6-luna", reasoningEffort: "medium", startedAt: now, updatedAt: now,
        usagePoints: [UsagePoint(timestamp: now, delta: TokenUsage(input: 40, output: 5, total: 45), model: "gpt-5.6-luna", reasoningEffort: "medium", isLongContext: false)]
    )

    let models = UsageAggregation.breakdown(from: [sol, luna], by: .model, now: now, days: 7)
    let efforts = UsageAggregation.breakdown(from: [sol, luna], by: .reasoningEffort, now: now, days: 7)
    #expect(models.first { $0.id == "gpt-5.6-sol" }?.label == "SOL")
    #expect(models.first { $0.id == "gpt-5.6-luna" }?.usage.total == 45)
    #expect(efforts.first { $0.id == "high" }?.usage.total == 110)
    #expect(efforts.first { $0.id == "medium" }?.label == "Medium")
}

@Test func unlinkedAutomatedTasksDoNotPretendToBeConversations() {
    let now = Date()
    let conversation = SessionRecord(
        id: "conversation", filePath: "/tmp/conversation", projectID: "/work/app", project: "app",
        conversationTitle: "真实对话", model: "gpt-5.6-sol", sourceKind: "user", startedAt: now, updatedAt: now
    )
    let review = SessionRecord(
        id: "review", filePath: "/tmp/review", projectID: "/work/app", project: "app",
        model: "codex-auto-review", sourceKind: "subagent", startedAt: now, updatedAt: now
    )
    let project = UsageAggregation.projects(from: [conversation, review])[0]
    #expect(project.conversations.map(\.id) == ["conversation"])
    #expect(project.unlinkedTaskSessions.map(\.id) == ["review"])
}
