import Foundation
import Testing
@testable import CodexMonitorCore

@Test func dailyAggregationRespectsTimezoneAndMidnight() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    let now = try #require(ISO8601DateFormatter().date(from: "2026-08-16T04:00:00Z"))
    let beforeLocalMidnight = try #require(ISO8601DateFormatter().date(from: "2026-08-15T15:59:00Z"))
    let afterLocalMidnight = try #require(ISO8601DateFormatter().date(from: "2026-08-15T16:01:00Z"))
    let session = SessionRecord(
        id: "s", filePath: "/tmp/s", startedAt: beforeLocalMidnight, updatedAt: afterLocalMidnight,
        usagePoints: [
            UsagePoint(timestamp: beforeLocalMidnight, delta: TokenUsage(input: 100, total: 100)),
            UsagePoint(timestamp: afterLocalMidnight, delta: TokenUsage(input: 200, total: 200))
        ]
    )
    let days = UsageIndexer.aggregateDaily([session], calendar: calendar, now: now, days: 2)
    #expect(days[0].usage.total == 100)
    #expect(days[1].usage.total == 200)
}

@Test func jsonlReaderHandlesAppendAndIncompleteLine() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("events.jsonl")
    try Data("one\ntwo\npartial".utf8).write(to: file)

    var lines: [String] = []
    let first = try JSONLStreamReader.read(file: file, from: 0) { lines.append(String(decoding: $0, as: UTF8.self)) }
    #expect(lines == ["one", "two"])
    #expect(first.completeOffset == 8)

    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("-done\n".utf8))
    try handle.close()
    lines = []
    let second = try JSONLStreamReader.read(file: file, from: first.completeOffset) { lines.append(String(decoding: $0, as: UTF8.self)) }
    #expect(lines == ["partial-done"])
    #expect(second.completeOffset > first.completeOffset)
}

@Test func indexerQuickBootstrapsAndThenReadsOnlyAppend() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sessions = root.appendingPathComponent("sessions/2026/08/16")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = sessions.appendingPathComponent("rollout.jsonl")
    let store = root.appendingPathComponent("monitor/index.json")
    try Data(#"{"id":"session-1","thread_name":"项目分析功能","updated_at":"2026-08-16T01:00:00Z"}"#.utf8)
        .write(to: root.appendingPathComponent("session_index.jsonl"))
    let initial = [
        #"{"timestamp":"2026-08-16T01:00:00Z","type":"session_meta","payload":{"id":"session-1","cwd":"/work/Token monitor"}}"#,
        #"{"timestamp":"2026-08-16T01:00:10Z","type":"turn_context","payload":{"model":"gpt-5.6-sol","effort":"medium","cwd":"/work/Token monitor"}}"#,
        #"{"timestamp":"2026-08-16T01:00:20Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}"#,
        tokenLine(input: 100, output: 10, cached: 50, used: 10),
        tokenLine(input: 100, output: 10, cached: 50, used: 10)
    ].joined(separator: "\n") + "\n"
    try Data(initial.utf8).write(to: file)

    let indexer = UsageIndexer(dataDirectory: root, storeURL: store)
    let first = try await indexer.refresh()
    #expect(first.currentSession?.total.total == 110)
    #expect(first.currentSession?.activeTurnID == "turn-1")
    #expect(first.currentSession?.isRunning == false) // Historical open turn is stale.
    #expect(first.currentSession?.projectID == "/work/Token monitor")
    #expect(first.currentSession?.conversationTitle == "项目分析功能")
    #expect(first.currentSession?.reasoningEffort == "medium")
    #expect(first.currentSession?.usagePoints.first?.reasoningEffort == "medium")
    #expect(first.quotaByKind[.weekly]?.remainingPercent == 90)
    #expect(first.quotaHistory.count == 1)

    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((tokenLine(input: 160, output: 20, cached: 90, used: 12) + "\n" + #"{"timestamp":"2026-08-16T01:02:00Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1"}}"# + "\n").utf8))
    try handle.close()

    let second = try await indexer.refresh()
    #expect(second.currentSession?.total.total == 180)
    #expect(second.currentSession?.total.cached == 90)
    #expect(second.currentSession?.isRunning == false)
    #expect(second.quotaHistory.map(\.usedPercent) == [10, 12])
}

@Test func unchangedRefreshDoesNotRewriteIndex() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sessions = root.appendingPathComponent("sessions/2026/08/16")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = sessions.appendingPathComponent("rollout.jsonl")
    let store = root.appendingPathComponent("monitor/index.json")
    try Data(([
        #"{"timestamp":"2026-08-16T01:00:00Z","type":"session_meta","payload":{"id":"stable-session","cwd":"/work/stable"}}"#,
        tokenLine(input: 100, output: 10, cached: 50, used: 10)
    ].joined(separator: "\n") + "\n").utf8).write(to: file)

    let indexer = UsageIndexer(dataDirectory: root, storeURL: store)
    let first = try await indexer.refreshIfNeeded()
    let savedData = try Data(contentsOf: store)
    let second = try await indexer.refreshIfNeeded()

    #expect(first.didChange)
    #expect(!second.didChange)
    #expect(try Data(contentsOf: store) == savedData)
}

@Test func modelSpecificQuotaCannotOverwriteGlobalWeeklyQuota() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sessions = root.appendingPathComponent("sessions/2026/08/16")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = sessions.appendingPathComponent("rollout.jsonl")
    let store = root.appendingPathComponent("monitor/index.json")
    let content = [
        #"{"timestamp":"2026-08-16T11:56:20Z","type":"session_meta","payload":{"id":"quota-session","cwd":"/work/quota"}}"#,
        #"{"timestamp":"2026-08-16T11:56:37.954Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":50,"output_tokens":10,"reasoning_output_tokens":2,"total_tokens":110}},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":20.0,"window_minutes":10080,"resets_at":1787389457},"secondary":null}}}"#,
        #"{"timestamp":"2026-08-16T11:56:38.579Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":50,"output_tokens":10,"reasoning_output_tokens":2,"total_tokens":110}},"rate_limits":{"limit_id":"codex_bengalfox","limit_name":"GPT-5.3-Codex-Spark","primary":{"used_percent":0.0,"window_minutes":10080,"resets_at":1787486189},"secondary":null}}}"#
    ].joined(separator: "\n") + "\n"
    try Data(content.utf8).write(to: file)

    let snapshot = try await UsageIndexer(dataDirectory: root, storeURL: store).refresh()
    #expect(snapshot.quotaByKind[.weekly]?.usedPercent == 20)
    #expect(snapshot.quotaByKind[.weekly]?.limitID == "codex")
    #expect(snapshot.quotaHistory.map(\.usedPercent) == [20])
    #expect(snapshot.quotaHistory.allSatisfy { $0.limitID == "codex" })
}

@Test func quickBootstrapCountsCompactionsOutsidePrefix() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sessions = root.appendingPathComponent("sessions/2026/08/16")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = sessions.appendingPathComponent("rollout.jsonl")
    let store = root.appendingPathComponent("monitor/index.json")
    let largeUninterestingLine = #"{"timestamp":"2026-08-16T01:00:01Z","type":"response_item","payload":{"type":"message","text":""#
        + String(repeating: "x", count: 1_100_000)
        + #""}}"#
    let content = [
        #"{"timestamp":"2026-08-16T01:00:00Z","type":"session_meta","payload":{"id":"compacted-session","cwd":"/work/compacted"}}"#,
        largeUninterestingLine,
        #"{"timestamp":"2026-08-16T01:10:00Z","type":"event_msg","payload":{"type":"context_compacted"}}"#,
        #"{"timestamp":"2026-08-16T01:20:00Z","type":"response_item","payload":{"type":"compaction"}}"#,
        tokenLine(input: 160, output: 20, cached: 90, used: 12)
    ].joined(separator: "\n") + "\n"
    try Data(content.utf8).write(to: file)

    let snapshot = try await UsageIndexer(dataDirectory: root, storeURL: store).refresh()
    let session = try #require(snapshot.sessions.first { $0.id == "compacted-session" })
    #expect(session.compactionCount == 2)
    #expect(session.lastCompactionAt == ISO8601DateFormatter().date(from: "2026-08-16T01:20:00Z"))
}

@Test func currentSessionIgnoresNewerSubtasksAndAutomatedReviews() {
    let now = Date()
    let root = SessionRecord(
        id: "root", filePath: "/tmp/root", projectID: "/work", project: "work",
        sourceKind: "user", startedAt: now, updatedAt: now
    )
    let child = SessionRecord(
        id: "child", filePath: "/tmp/child", projectID: "/work", project: "work",
        sourceKind: "subagent", parentSessionID: "root", startedAt: now,
        updatedAt: now.addingTimeInterval(10)
    )
    let review = SessionRecord(
        id: "review", filePath: "/tmp/review", projectID: "/work", project: "work",
        model: "codex-auto-review", sourceKind: "subagent", startedAt: now,
        updatedAt: now.addingTimeInterval(20)
    )

    #expect(MonitorSnapshot(sessions: [root, child, review]).currentSession?.id == "root")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CODEX_MONITOR_REAL_DATA_DIR"] != nil))
func realDataSmokeTestWhenConfigured() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let dataPath = environment["CODEX_MONITOR_REAL_DATA_DIR"],
          let storePath = environment["CODEX_MONITOR_REAL_STORE"] else { return }
    let indexer = UsageIndexer(
        dataDirectory: URL(fileURLWithPath: dataPath),
        storeURL: URL(fileURLWithPath: storePath)
    )
    let snapshot = try await indexer.refresh()
    #expect(!snapshot.sessions.isEmpty)
    #expect(snapshot.sessions.contains { $0.total.total > 0 })
    #expect(snapshot.quotaByKind[.weekly] != nil)
    #expect(!snapshot.quotaHistory.isEmpty)
    #expect(QuotaPlanner.makePlan(quota: snapshot.quotaByKind[.weekly], history: snapshot.quotaHistory) != nil)
}

private func tokenLine(input: Int, output: Int, cached: Int, used: Int) -> String {
    """
    {"timestamp":"2026-08-16T01:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output),"reasoning_output_tokens":2,"total_tokens":\(input + output)},"last_token_usage":{"input_tokens":60,"cached_input_tokens":40,"output_tokens":10,"reasoning_output_tokens":2,"total_tokens":70},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":\(used),"window_minutes":10080,"resets_at":1783836359}}}}
    """
}
