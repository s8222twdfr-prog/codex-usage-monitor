import Foundation
import Testing
@testable import CodexMonitorCore

struct ReviewFixture {
    let root: URL
    let file: URL
    let store: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-test-" + UUID().uuidString)
        file = root.appendingPathComponent("sessions/2026/09/05/session.jsonl")
        store = root.appendingPathComponent("index.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    func write(_ lines: [String]) throws { try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file) }
    func append(_ lines: [String]) throws {
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }
    static let meta = #"{"timestamp":"2026-09-05T01:00:00Z","type":"session_meta","payload":{"id":"review","cwd":"/test/project"}}"#
    static func context(_ model: String) -> String {
        #"{"timestamp":"2026-09-05T01:00:01Z","type":"turn_context","payload":{"model":""# + model + #"","effort":"high"}}"#
    }
    static func token(_ input: Int, cached: Int, output: Int = 10, date: String = "2026-09-05T01:00:02Z") -> String {
        """
        {"timestamp":"\(date)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"cache_write_input_tokens":0,"output_tokens":\(output),"reasoning_output_tokens":2,"total_tokens":\(input+output)},"last_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"cache_write_input_tokens":0,"output_tokens":\(output),"reasoning_output_tokens":2,"total_tokens":\(input+output)},"model_context_window":258400}}}
        """
    }
}

@Test func regressionArchivedRebuildPreservesUsage() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 60)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    let initial = try await indexer.refresh()
    let archive = f.root.appendingPathComponent("archived_sessions")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: f.file, to: archive.appendingPathComponent("session.jsonl"))
    let rebuilt = try await indexer.rebuildFully()
    #expect(rebuilt.sessions.map(\.total.total) == initial.sessions.map(\.total.total))
}

@Test func regressionRenameHistoryIsNoOpOnSecondRefresh() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 60)])
    let names = #"{"id":"review","thread_name":"old"}"# + "\n" + #"{"id":"review","thread_name":"new"}"# + "\n" + #"{"id":"not-yet-indexed","thread_name":"pending"}"# + "\n"
    try Data(names.utf8).write(to: f.root.appendingPathComponent("session_index.jsonl"))
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    let second = try await indexer.refreshIfNeeded()
    #expect(!second.didChange)
    #expect(second.snapshot.sessions.first?.conversationTitle == "new")
}

@Test func regressionSingleComponentCorrectionDoesNotRecount() {
    var acc = TokenAccumulator()
    _ = acc.ingest(cumulative: TokenUsage(input: 1000, cached: 800, output: 100, total: 1100))
    let delta = acc.ingest(cumulative: TokenUsage(input: 1100, cached: 790, output: 110, total: 1210))
    #expect(delta.total == 110)
    #expect(acc.accumulated.total == 1210)
}

@Test func regressionInvalidCacheIsUnavailable() {
    #expect(TokenUsage(input: 100, cached: 101).cacheRatio == nil)
    #expect(TokenUsage(input: 100, cached: -1).cacheRatio == nil)
    #expect(TokenUsage(input: 0, cached: 0).cacheRatio == nil)
    let combined = TokenUsage(input: 100, cached: 100) + TokenUsage(input: 900, cached: 0)
    #expect(combined.cacheRatio == 0.1)
}

@Test func regressionAstraHasExplicitPricing() {
    let cost = PricingCatalog.estimate(TokenUsage(input: 1_000_000, cached: 600_000, cacheWrite: 100_000, output: 100_000, total: 1_100_000), model: "gpt-6-astra", serviceTier: "default", isLongContext: false)
    #expect(!cost.isPartial)
    #expect(abs(cost.knownUSD - 9.85) < 0.000001)
}

@Test func regressionLargeFileModelSwitchIsNotAssignedToOldModel() async throws {
    let f = try ReviewFixture()
    let filler = #"{"type":"response_item","payload":{"type":"message","text":""# + String(repeating: "x", count: 1_100_000) + #""}}"#
    try f.write([ReviewFixture.meta, ReviewFixture.context("gpt-5.6-sol"), ReviewFixture.token(100, cached: 50), filler, ReviewFixture.context("gpt-6-astra"), ReviewFixture.token(300, cached: 150)])
    let snapshot = try await UsageIndexer(dataDirectory: f.root, storeURL: f.store).refresh()
    let session = try #require(snapshot.sessions.first)
    #expect(session.model == "gpt-6-astra")
    #expect(session.usagePoints.last?.model != "gpt-5.6-sol")
}

@Test func unconfirmedRegressionHoldsTrustedTotal() {
    var acc = TokenAccumulator()
    _ = acc.ingest(cumulative: TokenUsage(input: 1000, cached: 800, output: 100, total: 1100))
    #expect(acc.ingest(cumulative: TokenUsage(input: 100, cached: 80, output: 10, total: 110)) == .zero)
    #expect(acc.accumulated.total == 1100)
    #expect(acc.issue != nil)
}

@Test func lifecycleConfirmsResetAndAdjustmentsReconcile() async throws {
    let f = try ReviewFixture()
    let start = #"{"timestamp":"2026-09-05T01:00:04Z","type":"event_msg","payload":{"type":"task_started","turn_id":"new"}}"#
    try f.write([ReviewFixture.meta, ReviewFixture.context("gpt-6-astra"), ReviewFixture.token(1000, cached: 800, output: 100),
                 ReviewFixture.token(1100, cached: 790, output: 110), start, ReviewFixture.token(100, cached: 80)])
    let s = try #require(try await UsageIndexer(dataDirectory: f.root, storeURL: f.store).refresh().sessions.first)
    #expect(s.total.total == 1320)
    #expect(s.total.cached == 870)
    #expect(s.allUsagePoints.reduce(TokenUsage.zero) { $0 + $1.delta } == s.total)
    #expect(s.adjustments?.count == 1)
    #expect(!s.distributionIsComplete)
    #expect(PricingCatalog.estimate(session: s).isPartial)
}

@Test func duplicateAndExtendedArchiveAreCountedOnce() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let archive = f.root.appendingPathComponent("archived_sessions")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    let copy = archive.appendingPathComponent("copy.jsonl")
    try FileManager.default.copyItem(at: f.file, to: copy)
    try f.append([ReviewFixture.token(200, cached: 120)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    let snapshot = try await indexer.refresh()
    #expect(snapshot.sessions.count == 1)
    #expect(snapshot.sessions.first?.total.total == 210)
    #expect(try await indexer.rebuildFully().sessions.first?.total.total == 210)
}

@Test func conflictingSourcesBlockReplacementAndRebuild() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    let archive = f.root.appendingPathComponent("archived_sessions")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    try Data((ReviewFixture.meta + "\n" + ReviewFixture.token(300, cached: 90) + "\n").utf8).write(to: archive.appendingPathComponent("conflict.jsonl"))
    let checked = try await indexer.refresh()
    #expect(checked.sessions.first?.total.total == 110)
    #expect(checked.sessions.first?.sourceIssue != nil)
    await #expect(throws: (any Error).self) { try await indexer.rebuildFully() }
    #expect(await indexer.currentSnapshot().sessions.first?.total.total == 110)
}

@Test func missingSourceRetainsTotalAndRejectsRebuild() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    try FileManager.default.moveItem(at: f.file, to: f.root.appendingPathComponent("held.jsonl"))
    #expect(try await indexer.refresh().sessions.first?.total.total == 110)
    await #expect(throws: (any Error).self) { try await indexer.rebuildFully() }
}

@Test func sameSizeRewriteIsFlaggedWithoutReplacingTotals() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    try f.write([ReviewFixture.meta, ReviewFixture.token(200, cached: 90)])
    let snapshot = try await indexer.refresh()
    #expect(snapshot.sessions.first?.total.total == 110)
    #expect(snapshot.sessions.first?.sourceIssue != nil)
}

@Test func indexCannotCrossDataDirectories() async throws {
    let first = try ReviewFixture(), second = try ReviewFixture()
    try first.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    try second.write([ReviewFixture.meta, ReviewFixture.token(200, cached: 90)])
    _ = try await UsageIndexer(dataDirectory: first.root, storeURL: first.store).refresh()
    let saved = try Data(contentsOf: first.store)
    await #expect(throws: (any Error).self) { try await UsageIndexer(dataDirectory: second.root, storeURL: first.store).refresh() }
    #expect(try Data(contentsOf: first.store) == saved)
}

@Test func optionalCounterFailurePreservesTotalsAndQuota() throws {
    let line = #"{"timestamp":"2026-09-05T01:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":"bad","output_tokens":10,"total_tokens":110}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":20,"window_minutes":10080,"resets_at":1880000000}}}}"#
    guard case let .tokenCount(cumulative, _, _, quotas, _) = CodexEventParser().parse(line: Data(line.utf8)) else { Issue.record("Expected independently parsed counters and quota"); return }
    #expect(cumulative?.total == 110)
    #expect(cumulative?.cacheRatio == nil)
    #expect(quotas.count == 1)
    #expect(quotas.first?.usedPercent == 20)
}

@Test func weightedMissingCacheDoesNotBecomeZeroPercent() {
    let known = TokenUsage(input: 100, cached: 100)
    let unknown = TokenUsage(input: 900, missingFields: ["cached"])
    #expect((known + unknown).cacheRatio == nil)
    #expect(UsageFormatters.cacheRate(.zero) == "—")
}

@Test func modelAndLongContextPricingUseEventValues() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.context("gpt-5.6-sol"), ReviewFixture.token(100, cached: 50),
                 ReviewFixture.context("gpt-6-astra"), ReviewFixture.token(300, cached: 150)])
    let s = try #require(try await UsageIndexer(dataDirectory: f.root, storeURL: f.store).refresh().sessions.first)
    let grouped = UsageAggregation.breakdown(from: [s], by: .model, now: DateParser.parse("2026-09-05T10:00:00Z")!, days: 7)
    #expect(grouped.first { $0.id == "gpt-5.6-sol" }?.usage.total == 110)
    #expect(grouped.first { $0.id == "gpt-6-astra" }?.usage.total == 200)
    let usage = TokenUsage(input: 1_000_000, cached: 600_000, cacheWrite: 100_000, output: 100_000, total: 1_100_000)
    #expect(abs(PricingCatalog.estimate(usage, model: "gpt-6-astra", serviceTier: "fast", isLongContext: true).knownUSD - 34.4) < 0.000001)
    #expect(abs(PricingCatalog.estimate(usage, model: "gpt-6-astra", serviceTier: "flex", isLongContext: false).knownUSD - 4.925) < 0.000001)
    #expect(PricingCatalog.estimate(usage, model: "gpt-6-astra", serviceTier: "unknown", isLongContext: false).isPartial)
}

@Test func dayChangeRefreshesOnlyPresentation() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let first = try await indexer.refreshIfNeeded(now: DateParser.parse("2026-09-05T10:00:00Z")!, calendar: calendar)
    let saved = try Data(contentsOf: f.store)
    let next = try #require(await indexer.refreshCalendar(now: DateParser.parse("2026-09-06T00:01:00Z")!, calendar: calendar))
    #expect(first.snapshot.daily.last?.usage.total == 110)
    #expect(next.snapshot.daily.last?.usage.total == 0)
    #expect(try Data(contentsOf: f.store) == saved)
}

@Test func expiredQuotaWaitsForANewCycle() {
    let now = Date()
    let quota = QuotaWindow(kind: .weekly, usedPercent: 20, windowMinutes: 10080, resetsAt: now.addingTimeInterval(-1), capturedAt: now.addingTimeInterval(-3600))
    #expect(!quota.isCurrent(at: now))
    #expect(UsageFormatters.countdown(to: quota.resetsAt, now: now) == "等待新周期数据")
}

@Test func forkHistoryPreservesChildIdentityAndCountsOnlyOwnedUsage() async throws {
    let f = try ReviewFixture()
    let parentMeta = ReviewFixture.meta.replacingOccurrences(of: "\"review\"", with: "\"parent\"")
    let parentStart = #"{"timestamp":"2026-09-05T00:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"parent-turn"}}"#
    let ownedStart = parentStart.replacingOccurrences(of: "parent-turn", with: "child-turn")
    let parentLines = [parentMeta, parentStart, ReviewFixture.context("gpt-5.6-sol"), ReviewFixture.token(100, cached: 50)]
    try Data((parentLines.joined(separator: "\n") + "\n").utf8).write(to: f.file.deletingLastPathComponent().appendingPathComponent("parent.jsonl"))
    let childMeta = #"{"timestamp":"2026-09-05T01:00:00Z","type":"session_meta","payload":{"id":"review","forked_from_id":"parent","parent_thread_id":"parent","thread_source":"subagent","cwd":"/test/child"}}"#
    try f.write([childMeta] + parentLines + [ownedStart, ReviewFixture.context("gpt-6-astra"), ReviewFixture.token(150, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    let snapshot = try await indexer.refresh()
    let child = try #require(snapshot.sessions.first { $0.id == "review" })
    #expect(child.total.total == 50)
    #expect(child.total.cached == 30)
    #expect(child.inheritedUsage?.total == 110)
    #expect(child.sourceKind == "subagent")
    #expect(child.parentSessionID == "parent")
    #expect(child.sourceIssue == nil)
    #expect(child.usagePoints.count == 1)
    #expect(child.usagePoints.first?.model == "gpt-6-astra")
    #expect(snapshot.sessions.reduce(0) { $0 + $1.total.total } == 160)
    #expect(try await indexer.rebuildFully().sessions.reduce(0) { $0 + $1.total.total } == 160)
}

@Test func forkWithoutParentDoesNotGuessInheritedBoundary() async throws {
    let f = try ReviewFixture()
    let childMeta = #"{"timestamp":"2026-09-05T01:00:00Z","type":"session_meta","payload":{"id":"review","forked_from_id":"absent","thread_source":"subagent"}}"#
    try f.write([childMeta, ReviewFixture.token(1000, cached: 800)])
    let s = try #require(try await UsageIndexer(dataDirectory: f.root, storeURL: f.store).refresh().sessions.first)
    #expect(s.total.total == 0)
    #expect(s.sourceIssue != nil)
    #expect(!s.distributionIsComplete)
}

@Test func migrationAcceptsPathAliasesAndPreservesV6File() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let normalized = f.root.standardizedFileURL.resolvingSymlinksInPath().path
    let alias = normalized.hasPrefix("/private/") ? String(normalized.dropFirst(8)) : "/private" + normalized
    let relative = f.file.path.replacingOccurrences(of: f.root.path, with: "")
    var old = IndexState(); old.schemaVersion = 6; old.parserVersion = nil; old.dataDirectoryIdentity = alias
    let path = alias + relative
    old.sessions["review"] = SessionRecord(id: "review", filePath: path, startedAt: Date(), updatedAt: Date(), total: TokenUsage(input: 100, cached: 80, output: 10, total: 110))
    old.sessions["review"]?.total.reasoning = 2
    let legacyUsage = old.sessions["review"]!.total
    old.sessions["review"]?.usagePoints = [UsagePoint(timestamp: Date(), delta: legacyUsage, model: "old-model")]
    old.pathToSession[path] = "review"; old.offsets[path] = Int64(try Data(contentsOf: f.file).count)
    let legacy = f.root.appendingPathComponent("index-v1.json")
    let bytes = try JSONEncoder().encode(old); try bytes.write(to: legacy)
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store, legacyStoreURL: legacy)
    let cached = try await indexer.loadSnapshot()
    #expect(cached.sessions.first?.total.total == 110)
    #expect(cached.isIndexing)
    let updated = try await indexer.refresh()
    #expect(updated.sessions.first?.total.total == 110)
    #expect(updated.sessions.first?.needsBackfill == false)
    #expect(updated.sessions.first?.usagePoints.first?.attribution == nil)
    #expect(updated.sessions.first?.usagePoints.first?.model != "old-model")
    #expect(try Data(contentsOf: legacy) == bytes)
    #expect(try JSONDecoder().decode(IndexState.self, from: Data(contentsOf: f.store)).schemaVersion == 7)
}

@Test func restartReplaysOnlyUnpersistedAppend() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    try f.append([ReviewFixture.token(200, cached: 150)])
    _ = try await indexer.refresh()
    let resumed = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    #expect(try await resumed.refresh().sessions.first?.total.total == 210)
    #expect(try await resumed.refresh().sessions.first?.total.total == 210)
}

@Test func cancelledRebuildLeavesPersistedSnapshotAvailable() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    let bytes = try Data(contentsOf: f.store)
    let task = Task { try await indexer.rebuildFully() }
    task.cancel()
    _ = try? await task.value
    #expect(try Data(contentsOf: f.store) == bytes)
    #expect(await indexer.currentSnapshot().sessions.first?.total.total == 110)
}

@Test func failedRebuildWriteLeavesActiveSnapshotIntact() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    let bytes = try Data(contentsOf: f.store)
    let held = f.root.appendingPathComponent("saved-index.json")
    try FileManager.default.moveItem(at: f.store, to: held)
    try FileManager.default.createDirectory(at: f.store, withIntermediateDirectories: true)
    try f.append([ReviewFixture.token(300, cached: 200)])
    await #expect(throws: (any Error).self) { try await indexer.rebuildFully() }
    #expect(await indexer.currentSnapshot().sessions.first?.total.total == 110)
    #expect(try Data(contentsOf: held) == bytes)
}

@Test func incompleteNewSourceIsWatchedAndDiscoveredAfterAppend() async throws {
    let f = try ReviewFixture()
    let prefix = String(ReviewFixture.meta.prefix(40))
    try Data(prefix.utf8).write(to: f.file)
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    #expect(try await indexer.refresh().sessions.isEmpty)
    let paths = await indexer.watchedURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    #expect(paths.contains(f.file.standardizedFileURL.resolvingSymlinksInPath().path))
    try f.append([String(ReviewFixture.meta.dropFirst(40)), ReviewFixture.token(100, cached: 80)])
    let next = try await indexer.refreshIfNeeded(changedURLs: [f.file])
    #expect(next.snapshot.sessions.first?.total.total == 110)
    #expect(next.snapshot.indexingIssues.isEmpty)
}

@Test func largeSourceMetadataWithinLineLimitIsReadable() async throws {
    let f = try ReviewFixture()
    let meta = ReviewFixture.meta.replacingOccurrences(of: "\"cwd\":", with: "\"instructions\":\"" + String(repeating: "x", count: 100_000) + "\",\"cwd\":")
    try f.write([meta, ReviewFixture.token(100, cached: 80)])
    let snapshot = try await UsageIndexer(dataDirectory: f.root, storeURL: f.store).refresh()
    #expect(snapshot.sessions.first?.total.total == 110)
    #expect(snapshot.indexingIssues.isEmpty)
}

@Test func thirdDuplicateCannotClearAnExistingSourceConflict() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    try FileManager.default.copyItem(at: f.file, to: f.file.deletingLastPathComponent().appendingPathComponent("duplicate.jsonl"))
    try Data((ReviewFixture.meta + "\n" + ReviewFixture.token(300, cached: 90) + "\n").utf8)
        .write(to: f.file.deletingLastPathComponent().appendingPathComponent("conflict.jsonl"))
    let next = try await indexer.refresh()
    #expect(next.sessions.first?.total.total == 110)
    #expect(next.sessions.first?.sourceIssue != nil)
    await #expect(throws: (any Error).self) { try await indexer.rebuildFully() }
}

@Test func concurrentActiveSourcesBothReceiveIncrementalUpdates() async throws {
    let f = try ReviewFixture()
    let start = #"{"timestamp":"2026-09-05T01:00:01Z","type":"event_msg","payload":{"type":"task_started","turn_id":"active"}}"#
    try f.write([ReviewFixture.meta, start, ReviewFixture.token(100, cached: 80)])
    let second = f.file.deletingLastPathComponent().appendingPathComponent("second.jsonl")
    try Data(([ReviewFixture.meta.replacingOccurrences(of: "\"review\"", with: "\"second\""), start, ReviewFixture.token(100, cached: 80)].joined(separator: "\n") + "\n").utf8).write(to: second)
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await indexer.refresh()
    let paths = Set(await indexer.watchedURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
    #expect([f.file, second].allSatisfy { paths.contains($0.standardizedFileURL.resolvingSymlinksInPath().path) })
    try f.append([ReviewFixture.token(200, cached: 150)])
    let h = try FileHandle(forWritingTo: second); try h.seekToEnd()
    try h.write(contentsOf: Data((ReviewFixture.token(300, cached: 200) + "\n").utf8)); try h.close()
    let next = try await indexer.refreshIfNeeded(changedURLs: [f.file, second])
    #expect(next.snapshot.sessions.reduce(0) { $0 + $1.total.total } == 520)
    #expect(!(try await indexer.refreshIfNeeded(changedURLs: [f.file, second])).didChange)
}

@Test func olderRenameTimestampCannotReplaceTheLatestName() async throws {
    let f = try ReviewFixture()
    try f.write([ReviewFixture.meta, ReviewFixture.token(100, cached: 80)])
    let names = #"{"id":"review","thread_name":"new","updated_at":"2026-09-05T02:00:00Z"}"# + "\n" +
        #"{"id":"review","thread_name":"old","updated_at":"2026-09-05T01:00:00Z"}"# + "\n"
    try Data(names.utf8).write(to: f.root.appendingPathComponent("session_index.jsonl"))
    let indexer = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    #expect(try await indexer.refresh().sessions.first?.conversationTitle == "new")
    #expect(!(try await indexer.refreshIfNeeded()).didChange)
}

@Test func persistedSourcesDoNotChangeOnRestart() async throws {
    let f = try ReviewFixture()
    for i in 0..<100 {
        let file = f.file.deletingLastPathComponent().appendingPathComponent("sample-\(i).jsonl")
        try Data(([ReviewFixture.meta.replacingOccurrences(of: "\"review\"", with: "\"sample-\(i)\""), ReviewFixture.token(100, cached: 80)].joined(separator: "\n") + "\n").utf8).write(to: file)
    }
    let initial = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await initial.refresh()
    try await initial.flush()
    let saved = try JSONDecoder().decode(IndexState.self, from: Data(contentsOf: f.store))
    for (path, stamp) in saved.sourceStamps ?? [:] {
        let current = try SourceStamp(url: URL(fileURLWithPath: path))
        #expect(current.unchanged(from: stamp))
    }
    let next = UsageIndexer(dataDirectory: f.root, storeURL: f.store)
    _ = try await next.loadSnapshot()
    #expect(!(try await next.refreshIfNeeded()).didChange)
}
