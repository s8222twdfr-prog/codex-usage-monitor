import Foundation

public struct TokenAccumulator: Sendable {
    public private(set) var accumulated: TokenUsage
    public private(set) var lastCumulative: TokenUsage?
    public private(set) var issue: String?

    public init(accumulated: TokenUsage = .zero, lastCumulative: TokenUsage? = nil) {
        self.accumulated = accumulated
        self.lastCumulative = lastCumulative
    }

    @discardableResult
    public mutating func ingest(cumulative next: TokenUsage, confirmedReset: Bool = false) -> TokenUsage {
        issue = nil
        guard next.hasValidTotals else { issue = "累计计数异常，保留最近可信值"; return .zero }
        guard let previous = lastCumulative else {
            accumulated += next; lastCumulative = next; return next
        }
        if next == previous { return .zero }
        if next.total < previous.total {
            guard confirmedReset else { issue = "累计回退待核对"; return .zero }
            accumulated += next; lastCumulative = next; return next
        }
        let delta = next - previous
        // Signed component corrections belong to an explicit adjustment, never a new epoch.
        accumulated += delta
        lastCumulative = next
        if delta.hasNegativeComponent { issue = "含未归属的分项修正" }
        return delta
    }
}
