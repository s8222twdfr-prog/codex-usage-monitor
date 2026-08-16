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

        if session.total.total >= 2_000_000 {
            result.append(.init(
                kind: .longSession,
                title: "对话较长",
                detail: "当前对话已累计 \(UsageFormatters.compactTokens(session.total.total)) Token。开启新对话可能减少重复处理上下文。"
            ))
        }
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
        let positiveInputs = session.usagePoints.map(\.delta.input).filter { $0 > 0 }
        if positiveInputs.count >= 4, let last = positiveInputs.last {
            let baselineValues = positiveInputs.dropLast()
            let average = Double(baselineValues.reduce(0, +)) / Double(baselineValues.count)
            if average > 0, Double(last) > average * 2.5 {
                result.append(.init(
                    kind: .inputSpike,
                    title: "输入 Token 突增",
                    detail: "最近一次请求的输入量明显高于本对话近期平均值。"
                ))
            }
        }
        return result
    }
}
