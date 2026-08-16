import Foundation
import Testing
@testable import CodexMonitorCore

@Test func parsesTokenCountAndWeeklyQuota() throws {
    let line = Data(#"{"timestamp":"2026-08-16T06:07:46.568Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":50,"reasoning_output_tokens":20,"total_tokens":1050},"last_token_usage":{"input_tokens":300,"cached_input_tokens":200,"output_tokens":10,"reasoning_output_tokens":5,"total_tokens":310},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":52.0,"window_minutes":300,"resets_at":1783836359},"secondary":{"used_percent":25.0,"window_minutes":10080,"resets_at":1784386182}}}}"#.utf8)

    let event = CodexEventParser().parse(line: line)
    guard case let .tokenCount(cumulative, last, contextWindow, quotas, _) = event else {
        Issue.record("Expected token_count")
        return
    }
    #expect(cumulative?.total == 1050)
    #expect(last?.reasoning == 5)
    #expect(contextWindow == 258_400)
    #expect(quotas.first { $0.kind == .weekly }?.remainingPercent == 75)
    #expect(quotas.count == 1)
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
