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
    let initial = [
        #"{"timestamp":"2026-08-16T01:00:00Z","type":"session_meta","payload":{"id":"session-1","cwd":"/work/Token monitor"}}"#,
        tokenLine(input: 100, output: 10, cached: 50, used: 10),
        tokenLine(input: 100, output: 10, cached: 50, used: 10)
    ].joined(separator: "\n") + "\n"
    try Data(initial.utf8).write(to: file)

    let indexer = UsageIndexer(dataDirectory: root, storeURL: store)
    let first = try await indexer.refresh()
    #expect(first.currentSession?.total.total == 110)
    #expect(first.quotaByKind[.weekly]?.remainingPercent == 90)

    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((tokenLine(input: 160, output: 20, cached: 90, used: 12) + "\n").utf8))
    try handle.close()

    let second = try await indexer.refresh()
    #expect(second.currentSession?.total.total == 180)
    #expect(second.currentSession?.total.cached == 90)
}

@Test func realDataSmokeTestWhenConfigured() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let dataPath = environment["CODEX_MONITOR_REAL_DATA_DIR"],
          let storePath = environment["CODEX_MONITOR_REAL_STORE"] else { return }
    let indexer = UsageIndexer(
        dataDirectory: URL(fileURLWithPath: dataPath),
        storeURL: URL(fileURLWithPath: storePath)
    )
    let snapshot = try await indexer.refresh()
    #expect(!snapshot.sessions.isEmpty)
    #expect((snapshot.currentSession?.total.total ?? 0) > 0)
    #expect(snapshot.quotaByKind[.weekly] != nil)
}

private func tokenLine(input: Int, output: Int, cached: Int, used: Int) -> String {
    """
    {"timestamp":"2026-08-16T01:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output),"reasoning_output_tokens":2,"total_tokens":\(input + output)},"last_token_usage":{"input_tokens":60,"cached_input_tokens":40,"output_tokens":10,"reasoning_output_tokens":2,"total_tokens":70},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":\(used),"window_minutes":10080,"resets_at":1783836359}}}}
    """
}
