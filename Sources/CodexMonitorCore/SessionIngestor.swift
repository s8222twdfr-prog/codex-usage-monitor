import Foundation

// Owns one mutable session while streaming; avoids copying its point array per event.
struct SessionIngestor {
    var session: SessionRecord
    var quotas: [QuotaWindow] = []
    var malformed = 0
    var inheritedTurnIDs: Set<String>?
    private let parser = CodexEventParser()

    mutating func apply(_ line: Data, fallbackDate: Date) {
        guard Self.isInteresting(line) else { return }
        guard let event = parser.parse(line: line) else { malformed += 1; return }
        func date(_ value: Date) -> Date { value == .distantPast ? fallbackDate : value }
        switch event {
        case let .sessionMeta(id, cwd, source, timestamp):
            guard id == session.id else {
                if session.forkedFromID == nil { session.sourceIssue = "来源身份冲突" }
                return
            }
            if let fork = source.forkedFromID {
                session.forkedFromID = fork
                session.isReadingInheritedHistory = session.isReadingInheritedHistory ?? true
                if inheritedTurnIDs == nil { session.sourceIssue = "父任务来源不可用，继承边界待核对" }
            }
            setProject(cwd)
            session.sourceKind = source.kind ?? session.sourceKind
            session.parentSessionID = source.parentSessionID ?? session.parentSessionID
            session.agentDepth = source.depth ?? session.agentDepth
            session.agentPath = source.agentPath ?? session.agentPath
            session.agentNickname = source.agentNickname ?? session.agentNickname
            session.startedAt = date(timestamp)
            session.updatedAt = date(timestamp)
        case let .turnContext(model, effort, cwd, _):
            setModel(model, effort: effort)
            if session.isReadingInheritedHistory != true { setProject(cwd) }
        case let .threadSettings(model, effort, tier, _):
            setModel(model, effort: effort)
            session.serviceTier = tier ?? session.serviceTier
        case let .taskStarted(turnID, timestamp):
            if session.isReadingInheritedHistory == true {
                guard let inheritedTurnIDs, let turnID else { return }
                if inheritedTurnIDs.contains(turnID) { return }
                session.isReadingInheritedHistory = false
            }
            let turn = turnID ?? "unknown-\(date(timestamp).timeIntervalSince1970)"
            if session.activeTurnID != turn { session.awaitingFirstUsage = true }
            session.activeTurnID = turn
            session.lastTaskStartedAt = date(timestamp)
            session.updatedAt = max(session.updatedAt, date(timestamp))
        case let .taskCompleted(turnID, timestamp):
            guard session.isReadingInheritedHistory != true else { return }
            if turnID == nil || session.activeTurnID == turnID { session.activeTurnID = nil }
            session.lastTaskCompletedAt = date(timestamp)
            session.updatedAt = max(session.updatedAt, date(timestamp))
        case let .tokenCount(cumulative, last, window, incomingQuotas, timestamp):
            let at = date(timestamp)
            if session.isReadingInheritedHistory == true {
                if let cumulative, cumulative.hasValidTotals {
                    session.lastCumulative = cumulative
                    session.inheritedUsage = cumulative
                }
                return
            }
            quotas.append(contentsOf: incomingQuotas.filter(\.isGlobalCodexQuota))
            session.contextWindow = window ?? session.contextWindow
            guard let cumulative else { return }
            let previous = session.lastCumulative
            let confirmedReset = session.awaitingFirstUsage == true &&
                session.activeTurnID != nil && session.activeTurnID != session.lastUsageTurnID &&
                last == cumulative && cumulative.hasValidTotals
            var accumulator = TokenAccumulator(accumulated: session.total, lastCumulative: previous)
            let delta = accumulator.ingest(cumulative: cumulative, confirmedReset: confirmedReset)
            session.lastReportedCumulative = cumulative
            session.total = accumulator.accumulated
            session.lastCumulative = accumulator.lastCumulative
            if let issue = accumulator.issue {
                session.accountingIssue = issue
                if session.accountingAnomalies?.last?.reported != cumulative {
                    session.accountingAnomalies = (session.accountingAnomalies ?? []) + [AccountingAnomaly(
                        timestamp: timestamp == .distantPast ? nil : at, previous: previous, reported: cumulative, reason: issue)]
                }
            }
            if delta.hasChanges {
                let correction = delta.hasNegativeComponent
                let snapshotOnly = previous == nil && last != cumulative
                let point = UsagePoint(timestamp: at, delta: delta,
                    model: correction || session.modelIsInferred ? nil : session.model,
                    reasoningEffort: correction ? nil : session.reasoningEffort,
                    serviceTier: correction ? nil : session.serviceTier,
                    isLongContext: correction || snapshotOnly ? nil : last.map { $0.input > 272_000 },
                    attribution: correction ? "correction" : (snapshotOnly ? "snapshot" : (timestamp == .distantPast ? "undated" : nil)))
                if correction { session.adjustments = (session.adjustments ?? []) + [point] }
                else { session.usagePoints.append(point) }
                session.lastUsageAt = timestamp == .distantPast ? nil : at
                session.lastUsageTurnID = session.activeTurnID
                session.awaitingFirstUsage = false
                if let last { session.lastRequest = last }
                session.updatedAt = max(session.updatedAt, at)
            }
        case let .compaction(timestamp):
            guard session.isReadingInheritedHistory != true else { return }
            session.compactionCount += 1
            session.lastCompactionAt = date(timestamp)
        case .knownOther, .unknown: break
        }
    }

    private mutating func setProject(_ cwd: String?) {
        guard let cwd, !cwd.isEmpty else { return }
        let url = URL(fileURLWithPath: cwd).standardizedFileURL
        session.projectID = url.path
        session.project = url.lastPathComponent
    }

    private mutating func setModel(_ model: String?, effort: String?) {
        if let model { session.model = model; session.modelIsInferred = session.isReadingInheritedHistory == true }
        if let effort { session.reasoningEffort = effort }
    }

    static func isInteresting(_ data: Data) -> Bool {
        // The envelope and event type precede potentially large message bodies.
        let prefix = data.prefix(512)
        return ["\"token_count\"", "\"session_meta\"", "\"turn_context\"", "\"task_started\"",
                "\"task_complete\"", "\"thread_settings_applied\"", "\"compaction\"", "\"context_compacted\""]
            .contains { prefix.range(of: Data($0.utf8)) != nil }
    }
}
