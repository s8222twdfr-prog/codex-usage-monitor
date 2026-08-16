import Foundation

public enum ParsedCodexEvent: Equatable, Sendable {
    case sessionMeta(id: String, cwd: String?, timestamp: Date)
    case turnContext(model: String?, cwd: String?, timestamp: Date)
    case tokenCount(cumulative: TokenUsage?, last: TokenUsage?, contextWindow: Int64?, quotas: [QuotaWindow], timestamp: Date)
    case compaction(timestamp: Date)
    case knownOther
    case unknown
}

public struct CodexEventParser: Sendable {
    private let decoder = JSONDecoder()

    public init() {}

    public func parse(line: Data) -> ParsedCodexEvent? {
        guard !line.isEmpty else { return nil }
        guard let envelope = try? decoder.decode(Envelope.self, from: line) else { return nil }
        let timestamp = DateParser.parse(envelope.timestamp) ?? .distantPast

        switch envelope.type {
        case "session_meta":
            guard let id = envelope.payload?.id else { return .unknown }
            return .sessionMeta(id: id, cwd: envelope.payload?.cwd, timestamp: timestamp)
        case "turn_context":
            return .turnContext(model: envelope.payload?.model, cwd: envelope.payload?.cwd, timestamp: timestamp)
        case "event_msg":
            switch envelope.payload?.type {
            case "token_count":
                let info = envelope.payload?.info
                let quotas = quotaWindows(from: envelope.payload?.rateLimits, capturedAt: timestamp)
                return .tokenCount(
                    cumulative: info?.totalTokenUsage?.value,
                    last: info?.lastTokenUsage?.value,
                    contextWindow: info?.modelContextWindow,
                    quotas: quotas,
                    timestamp: timestamp
                )
            case "context_compacted", "compaction":
                return .compaction(timestamp: timestamp)
            case .some:
                return .knownOther
            case .none:
                return .unknown
            }
        case "response_item":
            if envelope.payload?.type == "compaction" { return .compaction(timestamp: timestamp) }
            return .knownOther
        case "world_state":
            return .knownOther
        default:
            return .unknown
        }
    }

    private func quotaWindows(from rateLimits: RateLimits?, capturedAt: Date) -> [QuotaWindow] {
        guard let rateLimits else { return [] }
        return [rateLimits.primary, rateLimits.secondary].compactMap { item in
            guard let item else { return nil }
            guard (9_000...11_000).contains(item.windowMinutes) else { return nil }
            return QuotaWindow(
                kind: .weekly,
                usedPercent: item.usedPercent,
                windowMinutes: item.windowMinutes,
                resetsAt: item.resetsAt.map { Date(timeIntervalSince1970: $0) },
                capturedAt: capturedAt
            )
        }
    }
}

private struct Envelope: Decodable {
    let timestamp: String?
    let type: String
    let payload: Payload?
}

private struct Payload: Decodable {
    let type: String?
    let id: String?
    let cwd: String?
    let model: String?
    let info: TokenInfo?
    let rateLimits: RateLimits?

    enum CodingKeys: String, CodingKey {
        case type, id, cwd, model, info
        case rateLimits = "rate_limits"
    }
}

private struct TokenInfo: Decodable {
    let totalTokenUsage: RawTokenUsage?
    let lastTokenUsage: RawTokenUsage?
    let modelContextWindow: Int64?

    enum CodingKeys: String, CodingKey {
        case totalTokenUsage = "total_token_usage"
        case lastTokenUsage = "last_token_usage"
        case modelContextWindow = "model_context_window"
    }
}

private struct RawTokenUsage: Decodable {
    let inputTokens: Int64
    let cachedInputTokens: Int64
    let outputTokens: Int64
    let reasoningOutputTokens: Int64
    let totalTokens: Int64

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
        case totalTokens = "total_tokens"
    }

    var value: TokenUsage {
        TokenUsage(input: inputTokens, cached: cachedInputTokens, output: outputTokens, reasoning: reasoningOutputTokens, total: totalTokens)
    }
}

private struct RateLimits: Decodable {
    let primary: RateLimitWindow?
    let secondary: RateLimitWindow?
}

private struct RateLimitWindow: Decodable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: TimeInterval?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case windowMinutes = "window_minutes"
        case resetsAt = "resets_at"
    }
}

public enum DateParser {
    public static func parse(_ string: String?) -> Date? {
        guard let string else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
}
