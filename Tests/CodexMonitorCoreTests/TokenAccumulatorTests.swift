import Testing
@testable import CodexMonitorCore

@Test func cumulativeIncreaseCountsOnlyDelta() {
    var accumulator = TokenAccumulator()
    #expect(accumulator.ingest(cumulative: usage(100, cached: 40, output: 10)).total == 110)
    let delta = accumulator.ingest(cumulative: usage(160, cached: 80, output: 18))
    #expect(delta == TokenUsage(input: 60, cached: 40, output: 8, reasoning: 0, total: 68))
    #expect(accumulator.accumulated.total == 178)
}

@Test func duplicateTokenEventAddsNothing() {
    var accumulator = TokenAccumulator()
    let event = usage(100, cached: 70, output: 10, reasoning: 3)
    _ = accumulator.ingest(cumulative: event)
    #expect(accumulator.ingest(cumulative: event) == .zero)
    #expect(accumulator.accumulated == event)
}

@Test func cumulativeResetStartsNewEpoch() {
    var accumulator = TokenAccumulator()
    _ = accumulator.ingest(cumulative: usage(1_000, cached: 700, output: 100))
    let reset = usage(100, cached: 50, output: 10)
    #expect(accumulator.ingest(cumulative: reset, confirmedReset: true) == reset)
    #expect(accumulator.accumulated.total == 1_210)
}

@Test func cachedAndReasoningTokensRemainSeparate() {
    var accumulator = TokenAccumulator()
    let value = usage(500, cached: 450, output: 80, reasoning: 60)
    _ = accumulator.ingest(cumulative: value)
    #expect(accumulator.accumulated.cached == 450)
    #expect(accumulator.accumulated.reasoning == 60)
}

private func usage(_ input: Int64, cached: Int64, output: Int64, reasoning: Int64 = 0) -> TokenUsage {
    TokenUsage(input: input, cached: cached, output: output, reasoning: reasoning, total: input + output)
}
