import CodexMonitorCore
import Foundation

// Explicit paths only. This executable cannot select or overwrite the default user index.
@main struct CodexMonitorAudit {
    static func main() async throws {
        let args = CommandLine.arguments
        guard [4,5].contains(args.count) else { fatalError("Usage: CodexMonitorAudit DATA_DIR NEW_STORE REPORT") }
        let data = URL(fileURLWithPath: args[1]), store = URL(fileURLWithPath: args[2])
        guard (args.count == 5 && args[4] == "--resume") || !FileManager.default.fileExists(atPath: store.path) else { fatalError("Audit requires a new store") }
        let started = Date()
        let indexer = UsageIndexer(dataDirectory: data, storeURL: store)
        var snapshot = try await indexer.refresh()
        var chunks = 0
        while let result = try await indexer.backfillNext() { snapshot = result.snapshot; chunks += 1 }
        try await indexer.flush()
        snapshot = await indexer.currentSnapshot()
        let state = try JSONDecoder().decode(IndexState.self, from: Data(contentsOf: store))
        var analysisTimes: [Double] = []
        for _ in 0..<30 {
            let start = Date()
            _ = ScopeAnalysis(sessions: snapshot.sessions, days: 30)
            analysisTimes.append(Date().timeIntervalSince(start) * 1000)
        }
        struct Session: Codable {
            var id: String; var total: TokenUsage; var pointSum: TokenUsage
            var points: Int; var projectedPoints: Int; var model: String?
            var accountingIssue: String?; var sourceIssue: String?; var lastUsageAt: Date?
            var fullyIndexed: Bool; var snapshots: Int; var corrections: Int
        }
        struct Report: Codable {
            var durationSeconds: Double; var chunks: Int; var rawPoints: Int; var projectedPoints: Int
            var analysisMilliseconds: [Double]; var issues: [String]; var malformed: Int; var sessions: [Session]
        }
        let sessions = state.sessions.values.map { record in
            Session(id: record.id, total: record.total,
                pointSum: record.allUsagePoints.reduce(.zero) { $0 + $1.delta },
                points: record.usagePoints.count, projectedPoints: snapshot.sessions.first { $0.id == record.id }?.usagePoints.count ?? 0,
                model: record.model, accountingIssue: record.accountingIssue, sourceIssue: record.sourceIssue,
                lastUsageAt: record.lastUsageAt, fullyIndexed: record.isFullyIndexed,
                snapshots: record.usagePoints.filter { $0.attribution != nil }.count, corrections: record.adjustments?.count ?? 0)
        }.sorted { $0.id < $1.id }
        let report = Report(durationSeconds: Date().timeIntervalSince(started), chunks: chunks,
            rawPoints: sessions.reduce(0) { $0 + $1.points }, projectedPoints: sessions.reduce(0) { $0 + $1.projectedPoints },
            analysisMilliseconds: analysisTimes, issues: snapshot.indexingIssues, malformed: snapshot.malformedLineCount, sessions: sessions)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: URL(fileURLWithPath: args[3]), options: .atomic)
        print("Audited \(sessions.count) sessions, \(report.rawPoints) points; \(report.durationSeconds.formatted()) seconds")
    }
}
