import Foundation
import Testing
@testable import CodexMonitorCore

@Test func parsesTokenCountAndWeeklyQuota() throws {
    let line = Data(#"{"timestamp":"2026-08-16T06:07:46.568Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"cache_write_input_tokens":100,"output_tokens":50,"reasoning_output_tokens":20,"total_tokens":1050},"last_token_usage":{"input_tokens":300,"cached_input_tokens":200,"cache_write_input_tokens":20,"output_tokens":10,"reasoning_output_tokens":5,"total_tokens":310},"model_context_window":258400},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":52.0,"window_minutes":300,"resets_at":1783836359},"secondary":{"used_percent":25.0,"window_minutes":10080,"resets_at":1784386182}}}}"#.utf8)

    let event = CodexEventParser().parse(line: line)
    guard case let .tokenCount(cumulative, last, contextWindow, quotas, _) = event else {
        Issue.record("Expected token_count")
        return
    }
    #expect(cumulative?.total == 1050)
    #expect(cumulative?.cacheWrite == 100)
    #expect(last?.reasoning == 5)
    #expect(contextWindow == 258_400)
    #expect(quotas.first { $0.kind == .weekly }?.remainingPercent == 75)
    #expect(quotas.first?.limitID == "codex")
    #expect(quotas.first?.limitName == nil)
    #expect(quotas.count == 1)
}

@Test func ignoresModelSpecificWeeklyQuotaForGlobalUsage() {
    let line = Data(#"{"timestamp":"2026-08-16T11:56:38.579Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"limit_id":"codex_bengalfox","limit_name":"GPT-5.3-Codex-Spark","primary":{"used_percent":0.0,"window_minutes":10080,"resets_at":1787486189},"secondary":null}}}"#.utf8)

    guard case let .tokenCount(_, _, _, quotas, _) = CodexEventParser().parse(line: line) else {
        Issue.record("Expected token event")
        return
    }
    #expect(quotas.isEmpty)
}

@Test func parsesSubagentHierarchyLifecycleAndServiceTier() {
    let meta = Data(#"{"timestamp":"2026-08-16T00:00:00Z","type":"session_meta","payload":{"id":"child","cwd":"/work/Token monitor","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"parent","depth":1,"agent_path":"/root/audit","agent_nickname":"审查器"}}}}}"#.utf8)
    guard case let .sessionMeta(id, _, source, _) = CodexEventParser().parse(line: meta) else {
        Issue.record("Expected session metadata")
        return
    }
    #expect(id == "child")
    #expect(source.kind == "subagent")
    #expect(source.parentSessionID == "parent")
    #expect(source.depth == 1)
    #expect(source.agentNickname == "审查器")

    let context = Data(#"{"timestamp":"2026-08-16T00:00:00Z","type":"turn_context","payload":{"model":"gpt-5.6-luna","effort":"high","cwd":"/work/Token monitor"}}"#.utf8)
    guard case let .turnContext(model, effort, _, _) = CodexEventParser().parse(line: context) else {
        Issue.record("Expected turn context")
        return
    }
    #expect(model == "gpt-5.6-luna")
    #expect(effort == "high")

    let settings = Data(#"{"timestamp":"2026-08-16T00:00:01Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-5.6-sol","reasoning_effort":"medium","service_tier":"default"}}}"#.utf8)
    guard case let .threadSettings(settingsModel, settingsEffort, tier, _) = CodexEventParser().parse(line: settings) else {
        Issue.record("Expected thread settings")
        return
    }
    #expect(settingsModel == "gpt-5.6-sol")
    #expect(settingsEffort == "medium")
    #expect(tier == "default")

    let started = Data(#"{"timestamp":"2026-08-16T00:00:02Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}"#.utf8)
    let completed = Data(#"{"timestamp":"2026-08-16T00:00:03Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1"}}"#.utf8)
    guard case let .taskStarted(turnID, _) = CodexEventParser().parse(line: started) else {
        Issue.record("Expected task start")
        return
    }
    guard case let .taskCompleted(completedID, _) = CodexEventParser().parse(line: completed) else {
        Issue.record("Expected task completion")
        return
    }
    #expect(turnID == "turn-1")
    #expect(completedID == "turn-1")
}

@Test func parserToleratesMalformedUnknownAndMissingFields() {
    #expect(CodexEventParser().parse(line: Data("not-json".utf8)) == nil)
    let unknown = Data(#"{"timestamp":"2026-08-16T00:00:00Z","type":"future_event","payload":{"future":true}}"#.utf8)
    #expect(CodexEventParser().parse(line: unknown) == .unknown)
    let missing = Data(#"{"timestamp":"2026-08-16T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{}}}"#.utf8)
    guard case let .tokenCount(cumulative, last, window, quotas, _) = CodexEventParser().parse(line: missing) else {
        Issue.record("Expected tolerant token event")
        return
    }
    #expect(cumulative == nil)
    #expect(last == nil)
    #expect(window == nil)
    #expect(quotas.isEmpty)
}

@Test func parsesSchemaVariationWithoutRateLimits() {
    let line = Data(#"{"timestamp":"2026-08-16T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":2,"reasoning_output_tokens":0,"total_tokens":12},"last_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":2,"reasoning_output_tokens":0,"total_tokens":12}}}}"#.utf8)
    guard case let .tokenCount(_, _, context, quotas, _) = CodexEventParser().parse(line: line) else {
        Issue.record("Expected token event")
        return
    }
    #expect(context == nil)
    #expect(quotas.isEmpty)
}
