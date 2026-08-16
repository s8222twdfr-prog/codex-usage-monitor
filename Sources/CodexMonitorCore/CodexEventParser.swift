import Foundation

public enum ParsedCodexEvent: Equatable, Sendable {
    case sessionMeta(id: String, cwd: String?, source: SessionSourceMetadata, timestamp: Date)
    case turnContext(model: String?, reasoningEffort: String?, cwd: String?, timestamp: Date)
    case tokenCount(cumulative: TokenUsage?, last: TokenUsage?, contextWindow: Int64?, quotas: [QuotaWindow], timestamp: Date)
    case threadSettings(model: String?, reasoningEffort: String?, serviceTier: String?, timestamp: Date)
    case taskStarted(turnID: String?, timestamp: Date)
    case taskCompleted(turnID: String?, timestamp: Date)
    case compaction(timestamp: Date)
    case knownOther
    case unknown
}

public struct SessionSourceMetadata: Equatable, Sendable {
    public var kind: String?
    public var parentSessionID: String?
    public var depth: Int?
    public var agentPath: String?
    public var agentNickname: String?

    public init(kind: String? = nil, parentSessionID: String? = nil, depth: Int? = nil, agentPath: String? = nil, agentNickname: String? = nil) {
        self.kind = kind
        self.parentSessionID = parentSessionID
        self.depth = depth
        self.agentPath = agentPath
        self.agentNickname = agentNickname
    }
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
            return .sessionMeta(
                id: id,
                cwd: envelope.payload?.cwd,
                source: envelope.payload?.source?.metadata(threadSource: envelope.payload?.threadSource) ??
                    SessionSourceMetadata(kind: envelope.payload?.threadSource),
                timestamp: timestamp
            )
        case "turn_context":
            return .turnContext(
                model: envelope.payload?.model,
                reasoningEffort: envelope.payload?.effort ?? envelope.payload?.reasoningEffort,
                cwd: envelope.payload?.cwd,
                timestamp: timestamp
            )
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
            case "thread_settings_applied":
                return .threadSettings(
                    model: envelope.payload?.threadSettings?.model,
                    reasoningEffort: envelope.payload?.threadSettings?.reasoningEffort,
                    serviceTier: envelope.payload?.threadSettings?.serviceTier,
                    timestamp: timestamp
                )
            case "task_started":
                return .taskStarted(turnID: envelope.payload?.turnID, timestamp: timestamp)
            case "task_complete":
                return .taskCompleted(turnID: envelope.payload?.turnID, timestamp: timestamp)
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
        if let limitID = rateLimits.limitID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !limitID.isEmpty,
           limitID.caseInsensitiveCompare("codex") != .orderedSame {
            return []
        }
        return [rateLimits.primary, rateLimits.secondary].compactMap { item in
            guard let item else { return nil }
            guard (9_000...11_000).contains(item.windowMinutes) else { return nil }
            return QuotaWindow(
                kind: .weekly,
                limitID: rateLimits.limitID,
                limitName: rateLimits.limitName,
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
    let effort: String?
    let reasoningEffort: String?
    let info: TokenInfo?
    let rateLimits: RateLimits?
    let source: SessionSourcePayload?
    let threadSource: String?
    let turnID: String?
    let threadSettings: ThreadSettings?

    enum CodingKeys: String, CodingKey {
        case type, id, cwd, model, effort, info, source
        case reasoningEffort = "reasoning_effort"
        case rateLimits = "rate_limits"
        case threadSource = "thread_source"
        case turnID = "turn_id"
        case threadSettings = "thread_settings"
    }
}

private enum SessionSourcePayload: Decodable {
    case name(String)
    case object(SourceObject)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let name = try? container.decode(String.self) {
            self = .name(name)
        } else {
            self = .object(try container.decode(SourceObject.self))
        }
    }

    func metadata(threadSource: String?) -> SessionSourceMetadata {
        switch self {
        case let .name(name):
            return SessionSourceMetadata(kind: threadSource ?? name)
        case let .object(object):
            guard let subagent = object.subagent else { return SessionSourceMetadata(kind: threadSource) }
            if let spawn = subagent.threadSpawn {
                return SessionSourceMetadata(
                    kind: threadSource ?? "subagent",
                    parentSessionID: spawn.parentThreadID,
                    depth: spawn.depth,
                    agentPath: spawn.agentPath,
                    agentNickname: spawn.agentNickname
                )
            }
            return SessionSourceMetadata(kind: threadSource ?? "subagent", agentNickname: subagent.other)
        }
    }
}

private struct SourceObject: Decodable {
    let subagent: SubagentSource?
}

private struct SubagentSource: Decodable {
    let threadSpawn: ThreadSpawnSource?
    let other: String?

    enum CodingKeys: String, CodingKey {
        case threadSpawn = "thread_spawn"
        case other
    }
}

private struct ThreadSpawnSource: Decodable {
    let parentThreadID: String?
    let depth: Int?
    let agentPath: String?
    let agentNickname: String?

    enum CodingKeys: String, CodingKey {
        case parentThreadID = "parent_thread_id"
        case depth
        case agentPath = "agent_path"
        case agentNickname = "agent_nickname"
    }
}

private struct ThreadSettings: Decodable {
    let model: String?
    let reasoningEffort: String?
    let serviceTier: String?

    enum CodingKeys: String, CodingKey {
        case model
        case reasoningEffort = "reasoning_effort"
        case serviceTier = "service_tier"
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
    let cacheWriteInputTokens: Int64?
    let outputTokens: Int64
    let reasoningOutputTokens: Int64
    let totalTokens: Int64

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case cacheWriteInputTokens = "cache_write_input_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
        case totalTokens = "total_tokens"
    }

    var value: TokenUsage {
        TokenUsage(
            input: inputTokens,
            cached: cachedInputTokens,
            cacheWrite: cacheWriteInputTokens ?? 0,
            output: outputTokens,
            reasoning: reasoningOutputTokens,
            total: totalTokens
        )
    }
}

private struct RateLimits: Decodable {
    let limitID: String?
    let limitName: String?
    let primary: RateLimitWindow?
    let secondary: RateLimitWindow?

    enum CodingKeys: String, CodingKey {
        case limitID = "limit_id"
        case limitName = "limit_name"
        case primary, secondary
    }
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
