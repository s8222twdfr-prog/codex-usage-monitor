import Foundation

public struct TokenAccumulator: Sendable {
    public private(set) var accumulated: TokenUsage
    public private(set) var lastCumulative: TokenUsage?

    public init(accumulated: TokenUsage = .zero, lastCumulative: TokenUsage? = nil) {
        self.accumulated = accumulated
        self.lastCumulative = lastCumulative
    }

    @discardableResult
    public mutating func ingest(cumulative next: TokenUsage) -> TokenUsage {
        let delta: TokenUsage
        if let previous = lastCumulative {
            if next == previous {
                delta = .zero
            } else if Self.isMonotonic(next, after: previous) {
                delta = TokenUsage(
                    input: next.input - previous.input,
                    cached: next.cached - previous.cached,
                    cacheWrite: next.cacheWrite - previous.cacheWrite,
                    output: next.output - previous.output,
                    reasoning: next.reasoning - previous.reasoning,
                    total: next.total - previous.total
                )
            } else {
                // A reset starts a new cumulative epoch. Count the new epoch once.
                delta = next
            }
        } else {
            delta = next
        }

        accumulated += delta
        lastCumulative = next
        return delta
    }

    private static func isMonotonic(_ next: TokenUsage, after previous: TokenUsage) -> Bool {
        next.input >= previous.input &&
        next.cached >= previous.cached &&
        next.cacheWrite >= previous.cacheWrite &&
        next.output >= previous.output &&
        next.reasoning >= previous.reasoning &&
        next.total >= previous.total
    }
}
