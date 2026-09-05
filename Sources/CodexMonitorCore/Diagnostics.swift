import Foundation

public struct UsageDiagnostic: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case inputSpike, cacheEfficiency, longSession, frequentCompaction }
    public var id: String { kind.rawValue }
    public var kind: Kind
    public var title: String
    public var detail: String

    public init(kind: Kind, title: String, detail: String) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

public enum DiagnosticsEngine {
    public static func analyze(_ session: SessionRecord?) -> [UsageDiagnostic] {
        guard let session else { return [] }
        var result: [UsageDiagnostic] = []

        if let ratio = session.total.cacheRatio, session.total.input >= 100_000, ratio < 0.5 {
            result.append(.init(
                kind: .cacheEfficiency,
                title: "缓存复用率较低",
                detail: "输入 Token 中只有 \(ratio.formatted(.percent.precision(.fractionLength(0)))) 命中了缓存。"
            ))
        }
        if session.compactionCount >= 3 {
            result.append(.init(
                kind: .frequentCompaction,
                title: "上下文压缩频繁",
                detail: "当前对话已检测到 \(session.compactionCount) 次上下文压缩。"
            ))
        }
        return result
    }
}
