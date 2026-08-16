import Foundation
import Darwin

public actor UsageIndexer {
    public enum IndexerError: Error, LocalizedError {
        case dataDirectoryMissing

        public var errorDescription: String? {
            switch self {
            case .dataDirectoryMissing: "未找到 Codex 数据文件夹。"
            }
        }
    }

    private let dataDirectory: URL
    private let sessionsDirectory: URL
    private let storeURL: URL
    private let parser = CodexEventParser()
    private var state: IndexState
    private var cachedSnapshot: MonitorSnapshot?
    private var hasPersistedCurrentSchema: Bool
    private var pendingSaveTask: Task<Void, Never>?
    private var stateIsDirty = false
    private var lastSaveAt: Date

    private static let minimumSaveInterval: TimeInterval = 300

    public init(dataDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"), storeURL: URL? = nil) {
        self.dataDirectory = dataDirectory
        self.sessionsDirectory = dataDirectory.appendingPathComponent("sessions", isDirectory: true)
        let defaultStore = ProcessInfo.processInfo.environment["CODEX_MONITOR_STORE_PATH"].map(URL.init(fileURLWithPath:)) ??
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Codex Monitor", isDirectory: true)
                .appendingPathComponent("index-v1.json")
        let resolvedStore = storeURL ?? defaultStore
        self.storeURL = resolvedStore
        let loaded = Self.load(from: resolvedStore)
        self.state = loaded.state
        self.hasPersistedCurrentSchema = loaded.isCurrent
        self.lastSaveAt = (try? FileManager.default.attributesOfItem(atPath: resolvedStore.path)[.modificationDate] as? Date) ?? .distantPast
    }

    public func refresh() throws -> MonitorSnapshot {
        try refreshIfNeeded().snapshot
    }

    public func refreshIfNeeded() throws -> IndexRefreshResult {
        guard FileManager.default.fileExists(atPath: sessionsDirectory.path) else {
            throw IndexerError.dataDirectoryMissing
        }

        let needsInitialSnapshot = cachedSnapshot == nil
        var didChange = false
        for file in try sessionFiles() {
            let path = file.path
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modifiedAt = attributes[.modificationDate] as? Date ?? .distantPast

            if let offset = state.offsets[path] {
                if size < offset {
                    resetFile(path)
                    try quickBootstrap(file, modifiedAt: modifiedAt, size: size)
                    didChange = true
                } else if size > offset {
                    try readAppendedContent(file, from: offset, modifiedAt: modifiedAt)
                    didChange = true
                }
            } else {
                try quickBootstrap(file, modifiedAt: modifiedAt, size: size)
                didChange = true
            }
        }

        didChange = applyConversationTitles() || didChange
        didChange = resolveInheritedModels() || didChange
        if didChange { normalizeQuotaHistory() }

        if didChange {
            cachedSnapshot = snapshot()
            stateIsDirty = true
            if hasPersistedCurrentSchema { scheduleSave() }
            else { try saveImmediately() }
        } else if cachedSnapshot == nil {
            cachedSnapshot = snapshot()
        }

        return IndexRefreshResult(snapshot: cachedSnapshot ?? snapshot(), didChange: didChange || needsInitialSnapshot)
    }

    public func rebuildFully() throws -> MonitorSnapshot {
        state = IndexState()
        for file in try sessionFiles() {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let modifiedAt = attributes[.modificationDate] as? Date ?? .distantPast
            try readAppendedContent(file, from: 0, modifiedAt: modifiedAt)
            if let id = state.pathToSession[file.path] { state.sessions[id]?.isFullyIndexed = true }
        }
        applyConversationTitles()
        resolveInheritedModels()
        normalizeQuotaHistory()
        cachedSnapshot = snapshot()
        stateIsDirty = true
        try saveImmediately()
        return cachedSnapshot ?? snapshot()
    }

    public func clearMonitorHistory() throws -> MonitorSnapshot {
        state = IndexState()
        if FileManager.default.fileExists(atPath: storeURL.path) {
            try FileManager.default.removeItem(at: storeURL)
        }
        cachedSnapshot = snapshot()
        stateIsDirty = false
        hasPersistedCurrentSchema = false
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        return cachedSnapshot ?? snapshot()
    }

    public func currentSnapshot() -> MonitorSnapshot { snapshot() }

    public var watchedURLs: [URL] {
        let current = state.sessions.values.max { $0.updatedAt < $1.updatedAt }
        var result = [sessionsDirectory]
        if let current { result.append(URL(fileURLWithPath: current.filePath)) }
        let today = sessionsDirectory
            .appendingPathComponent(String(Calendar.current.component(.year, from: Date())))
            .appendingPathComponent(String(format: "%02d", Calendar.current.component(.month, from: Date())))
            .appendingPathComponent(String(format: "%02d", Calendar.current.component(.day, from: Date())))
        if FileManager.default.fileExists(atPath: today.path) { result.append(today) }
        return result
    }

    private func sessionFiles() throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var files: [URL] = []
        for case let file as URL in enumerator where file.pathExtension == "jsonl" {
            files.append(file)
        }
        return files.sorted { $0.path < $1.path }
    }

    private func quickBootstrap(_ file: URL, modifiedAt: Date, size: Int64) throws {
        guard size > 0 else {
            state.offsets[file.path] = 0
            return
        }

        let prefix = try readRange(file, offset: 0, length: min(size, 1_048_576))
        var prefixLines = prefix.split(separator: 0x0A, omittingEmptySubsequences: true)
        if prefix.last != 0x0A, !prefixLines.isEmpty { prefixLines.removeLast() }
        for line in prefixLines {
            let data = Data(line)
            if isInteresting(data) { apply(line: data, file: file, fallbackDate: modifiedAt, bootstrap: true) }
        }

        if let tokenLine = try lastInterestingLine(in: file, size: size, maximumSearchBytes: 67_108_864, kind: .token) {
            apply(line: tokenLine, file: file, fallbackDate: modifiedAt, bootstrap: true)
        }
        if let lifecycleLine = try lastInterestingLine(in: file, size: size, maximumSearchBytes: 8_388_608, kind: .lifecycle) {
            apply(line: lifecycleLine, file: file, fallbackDate: modifiedAt, bootstrap: true)
        }

        let historicalMetadata = try scanHistoricalMetadata(in: file, size: size)
        if let id = state.pathToSession[file.path], var session = state.sessions[id] {
            session.compactionCount = historicalMetadata.compactionCount
            session.lastCompactionAt = historicalMetadata.lastCompactionAt
            state.sessions[id] = session
        }

        state.offsets[file.path] = try lastCompleteLineOffset(file, size: size)
    }

    private func readAppendedContent(_ file: URL, from offset: Int64, modifiedAt: Date) throws {
        let result = try JSONLStreamReader.read(file: file, from: offset) { [self] line in
            guard isInteresting(line) else { return }
            apply(line: line, file: file, fallbackDate: modifiedAt, bootstrap: false)
        }
        state.offsets[file.path] = result.completeOffset
    }

    private func isInteresting(_ line: Data) -> Bool {
        line.range(of: Data("\"token_count\"".utf8)) != nil ||
        line.range(of: Data("\"session_meta\"".utf8)) != nil ||
        line.range(of: Data("\"turn_context\"".utf8)) != nil ||
        line.range(of: Data("\"task_started\"".utf8)) != nil ||
        line.range(of: Data("\"task_complete\"".utf8)) != nil ||
        line.range(of: Data("\"thread_settings_applied\"".utf8)) != nil ||
        line.range(of: Data("compaction".utf8)) != nil ||
        line.range(of: Data("context_compacted".utf8)) != nil
    }

    private func apply(line: Data, file: URL, fallbackDate: Date, bootstrap: Bool) {
        guard let event = parser.parse(line: line) else {
            state.malformedLineCount += 1
            return
        }

        let path = file.path
        switch event {
        case let .sessionMeta(id, cwd, source, timestamp):
            state.pathToSession[path] = id
            let project = projectIdentity(from: cwd)
            if state.sessions[id] == nil {
                state.sessions[id] = SessionRecord(
                    id: id,
                    filePath: path,
                    projectID: project.id,
                    project: project.name,
                    sourceKind: source.kind,
                    parentSessionID: source.parentSessionID,
                    agentDepth: source.depth,
                    agentPath: source.agentPath,
                    agentNickname: source.agentNickname,
                    startedAt: normalized(timestamp, fallback: fallbackDate),
                    updatedAt: fallbackDate
                )
            } else {
                if var session = state.sessions[id] {
                    if cwd != nil {
                        session.projectID = project.id
                        session.project = project.name
                    }
                    session.sourceKind = source.kind ?? session.sourceKind
                    session.parentSessionID = source.parentSessionID ?? session.parentSessionID
                    session.agentDepth = source.depth ?? session.agentDepth
                    session.agentPath = source.agentPath ?? session.agentPath
                    session.agentNickname = source.agentNickname ?? session.agentNickname
                    state.sessions[id] = session
                }
            }

        case let .turnContext(model, reasoningEffort, cwd, timestamp):
            let id = ensureSession(for: file, timestamp: timestamp, fallbackDate: fallbackDate)
            if let model {
                state.sessions[id]?.model = model
                state.sessions[id]?.modelIsInferred = false
            }
            if let reasoningEffort { state.sessions[id]?.reasoningEffort = reasoningEffort }
            if cwd != nil {
                let project = projectIdentity(from: cwd)
                state.sessions[id]?.projectID = project.id
                state.sessions[id]?.project = project.name
            }

        case let .tokenCount(cumulative, last, contextWindow, quotas, timestamp):
            let eventDate = normalized(timestamp, fallback: fallbackDate)
            let id = ensureSession(for: file, timestamp: eventDate, fallbackDate: fallbackDate)
            guard var session = state.sessions[id] else { return }

            if let cumulative {
                if bootstrap && session.lastCumulative == nil {
                    session.total = cumulative
                    session.lastCumulative = cumulative
                    session.usagePoints = [UsagePoint(
                        timestamp: eventDate,
                        delta: cumulative,
                        model: session.model,
                        reasoningEffort: session.reasoningEffort,
                        serviceTier: session.serviceTier,
                        isLongContext: nil
                    )]
                } else {
                    var accumulator = TokenAccumulator(accumulated: session.total, lastCumulative: session.lastCumulative)
                    let delta = accumulator.ingest(cumulative: cumulative)
                    session.total = accumulator.accumulated
                    session.lastCumulative = accumulator.lastCumulative
                    if delta.total > 0 {
                        session.usagePoints.append(UsagePoint(
                            timestamp: eventDate,
                            delta: delta,
                            model: session.model,
                            reasoningEffort: session.reasoningEffort,
                            serviceTier: session.serviceTier,
                            isLongContext: bootstrap ? nil : last.map { $0.input > 272_000 }
                        ))
                    }
                }
            }
            session.lastRequest = last
            session.contextWindow = contextWindow ?? session.contextWindow
            session.updatedAt = max(session.updatedAt, eventDate)
            state.sessions[id] = session

            for quota in quotas {
                recordQuota(quota)
            }

        case let .threadSettings(model, reasoningEffort, serviceTier, timestamp):
            let eventDate = normalized(timestamp, fallback: fallbackDate)
            let id = ensureSession(for: file, timestamp: eventDate, fallbackDate: fallbackDate)
            if let model {
                state.sessions[id]?.model = model
                state.sessions[id]?.modelIsInferred = false
            }
            if let reasoningEffort { state.sessions[id]?.reasoningEffort = reasoningEffort }
            if let serviceTier { state.sessions[id]?.serviceTier = serviceTier }

        case let .taskStarted(turnID, timestamp):
            let eventDate = normalized(timestamp, fallback: fallbackDate)
            let id = ensureSession(for: file, timestamp: eventDate, fallbackDate: fallbackDate)
            if var session = state.sessions[id] {
                session.activeTurnID = turnID ?? "unknown-turn"
                session.lastTaskStartedAt = eventDate
                session.updatedAt = max(session.updatedAt, eventDate)
                state.sessions[id] = session
            }

        case let .taskCompleted(turnID, timestamp):
            let eventDate = normalized(timestamp, fallback: fallbackDate)
            let id = ensureSession(for: file, timestamp: eventDate, fallbackDate: fallbackDate)
            if var session = state.sessions[id] {
                if turnID == nil || session.activeTurnID == nil || session.activeTurnID == turnID {
                    session.activeTurnID = nil
                }
                session.lastTaskCompletedAt = eventDate
                session.updatedAt = max(session.updatedAt, eventDate)
                state.sessions[id] = session
            }

        case let .compaction(timestamp):
            let eventDate = normalized(timestamp, fallback: fallbackDate)
            let id = ensureSession(for: file, timestamp: eventDate, fallbackDate: fallbackDate)
            if var session = state.sessions[id] {
                session.compactionCount += 1
                session.lastCompactionAt = eventDate
                session.updatedAt = max(session.updatedAt, eventDate)
                state.sessions[id] = session
            }

        case .knownOther:
            break
        case .unknown:
            state.unknownEventCount += 1
        }
    }

    private func ensureSession(for file: URL, timestamp: Date, fallbackDate: Date) -> String {
        if let id = state.pathToSession[file.path] { return id }
        let fallbackID = file.deletingPathExtension().lastPathComponent
        state.pathToSession[file.path] = fallbackID
        if state.sessions[fallbackID] == nil {
            state.sessions[fallbackID] = SessionRecord(
                id: fallbackID,
                filePath: file.path,
                startedAt: normalized(timestamp, fallback: fallbackDate),
                updatedAt: fallbackDate
            )
        }
        return fallbackID
    }

    private func resetFile(_ path: String) {
        if let id = state.pathToSession.removeValue(forKey: path) { state.sessions.removeValue(forKey: id) }
        state.offsets.removeValue(forKey: path)
    }

    private func projectIdentity(from cwd: String?) -> (id: String, name: String) {
        guard let cwd, !cwd.isEmpty else { return ("unknown", "未知项目") }
        let url = URL(fileURLWithPath: cwd).standardizedFileURL
        return (url.path, url.lastPathComponent)
    }

    @discardableResult
    private func applyConversationTitles() -> Bool {
        let url = dataDirectory.appendingPathComponent("session_index.jsonl")
        guard let data = try? Data(contentsOf: url) else { return false }
        let decoder = JSONDecoder()
        var changed = false
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let item = try? decoder.decode(SessionIndexEntry.self, from: Data(line)),
                  let title = item.threadName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { continue }
            guard state.sessions[item.id]?.conversationTitle != title else { continue }
            state.sessions[item.id]?.conversationTitle = title
            changed = true
        }
        return changed
    }

    @discardableResult
    private func resolveInheritedModels() -> Bool {
        var didChange = false
        for _ in 0..<4 {
            var changed = false
            for id in Array(state.sessions.keys) {
                guard var session = state.sessions[id], session.model == nil,
                      let parentID = session.parentSessionID,
                      let parentModel = state.sessions[parentID]?.model else { continue }
                session.model = parentModel
                session.modelIsInferred = true
                state.sessions[id] = session
                changed = true
                didChange = true
            }
            if !changed { break }
        }
        return didChange
    }

    private func normalized(_ date: Date, fallback: Date) -> Date {
        date == .distantPast ? fallback : date
    }

    private func recordQuota(_ quota: QuotaWindow) {
        guard quota.isGlobalCodexQuota else { return }
        if state.quotaByKind[quota.kind]?.capturedAt ?? .distantPast <= quota.capturedAt {
            state.quotaByKind[quota.kind] = quota
        }
        state.quotaHistory.append(QuotaUsageSample(quota: quota))
    }

    private func normalizeQuotaHistory() {
        let newestCapture = state.quotaByKind.values.map(\.capturedAt).max() ?? Date()
        let cutoff = newestCapture.addingTimeInterval(-28 * 86_400)
        let ordered = state.quotaHistory
            .filter { $0.capturedAt >= cutoff }
            .sorted { lhs, rhs in
                if lhs.capturedAt == rhs.capturedAt { return lhs.usedPercent < rhs.usedPercent }
                return lhs.capturedAt < rhs.capturedAt
            }
        var normalized: [QuotaUsageSample] = []
        for sample in ordered {
            if let last = normalized.last,
               last.kind == sample.kind,
               last.limitID == sample.limitID,
               resetDatesMatch(last.resetsAt, sample.resetsAt),
               abs(last.usedPercent - sample.usedPercent) < 0.0001 {
                continue
            }
            normalized.append(sample)
        }
        state.quotaHistory = normalized
    }

    private func resetDatesMatch(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case let (.some(left), .some(right)): abs(left.timeIntervalSince(right)) < 5
        case (.none, .none): true
        default: false
        }
    }

    private func snapshot() -> MonitorSnapshot {
        let sessions = state.sessions.values.sorted { $0.updatedAt > $1.updatedAt }
        return MonitorSnapshot(
            sessions: sessions,
            quotaByKind: state.quotaByKind,
            quotaHistory: state.quotaHistory,
            daily: Self.aggregateDaily(sessions),
            malformedLineCount: state.malformedLineCount,
            isIndexing: false,
            lastRefresh: Date()
        )
    }

    public static func aggregateDaily(_ sessions: [SessionRecord], calendar: Calendar = .current, now: Date = Date(), days: Int = 30) -> [DailyUsage] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
        var usageByDate: [Date: TokenUsage] = [:]
        var sessionsByDate: [Date: Set<String>] = [:]

        for session in sessions {
            for point in session.usagePoints {
                let day = calendar.startOfDay(for: point.timestamp)
                guard day >= start && day <= today else { continue }
                usageByDate[day, default: .zero] += point.delta
                sessionsByDate[day, default: []].insert(session.id)
            }
        }

        return (0..<days).compactMap { index in
            guard let date = calendar.date(byAdding: .day, value: index, to: start) else { return nil }
            return DailyUsage(date: date, usage: usageByDate[date, default: .zero], sessionCount: sessionsByDate[date, default: []].count)
        }
    }

    private static func load(from url: URL) -> (state: IndexState, isCurrent: Bool) {
        let currentSchemaMarker = Data(#""schemaVersion":6"#.utf8)
        guard let data = try? Data(contentsOf: url),
              data.range(of: currentSchemaMarker) != nil,
              let state = try? JSONDecoder().decode(IndexState.self, from: data),
              state.schemaVersion == 6 else {
            return (IndexState(), false)
        }
        return (state, true)
    }

    private func scheduleSave() {
        guard stateIsDirty, pendingSaveTask == nil else { return }
        let elapsed = Date().timeIntervalSince(lastSaveAt)
        let delay = max(2, Self.minimumSaveInterval - elapsed)
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.flushScheduledSave()
        }
    }

    private func flushScheduledSave() {
        pendingSaveTask = nil
        guard stateIsDirty else { return }
        do { try saveImmediately() }
        catch {
            lastSaveAt = Date()
            scheduleSave()
        }
    }

    private func saveImmediately() throws {
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        try data.write(to: storeURL, options: .atomic)
        stateIsDirty = false
        hasPersistedCurrentSchema = true
        lastSaveAt = Date()
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
    }

    private func readRange(_ file: URL, offset: Int64, length: Int64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: Int(length)) ?? Data()
    }

    private enum TailEventKind { case token, lifecycle }

    private struct HistoricalMetadataSummary {
        var compactionCount = 0
        var lastCompactionAt: Date?
    }

    private func scanHistoricalMetadata(in file: URL, size: Int64) throws -> HistoricalMetadataSummary {
        guard size > 0 else { return HistoricalMetadataSummary() }
        let patterns = [
            Data(#""type":"event_msg","payload":{"type":"context_compacted""#.utf8),
            Data(#""type":"event_msg","payload":{"type":"compaction""#.utf8),
            Data(#""type":"response_item","payload":{"type":"compaction""#.utf8)
        ]
        let timestampMarker = Data(#""timestamp":""#.utf8)
        let quote = Data([0x22])
        let chunkSize: Int64 = 4_194_304
        let overlap = 512
        var cursor: Int64 = 0
        var carry = Data()
        var matchedOffsets: Set<Int64> = []
        var result = HistoricalMetadataSummary()

        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standardFormatter = ISO8601DateFormatter()
        standardFormatter.formatOptions = [.withInternetDateTime]

        while cursor < size {
            let length = min(chunkSize, size - cursor)
            let chunk = try readRange(file, offset: cursor, length: length)
            var combined = carry
            combined.append(chunk)
            let combinedBaseOffset = cursor - Int64(carry.count)

            for pattern in patterns {
                var searchStart = combined.startIndex
                while searchStart < combined.endIndex,
                      let match = combined.range(of: pattern, in: searchStart..<combined.endIndex) {
                    let absoluteOffset = combinedBaseOffset + Int64(match.lowerBound)
                    if matchedOffsets.insert(absoluteOffset).inserted {
                        result.compactionCount += 1
                        let prefixStart = max(combined.startIndex, match.lowerBound - overlap)
                        if let marker = combined.range(
                            of: timestampMarker,
                            options: .backwards,
                            in: prefixStart..<match.lowerBound
                        ), let endQuote = combined.range(of: quote, in: marker.upperBound..<match.lowerBound) {
                            let rawTimestamp = String(decoding: combined[marker.upperBound..<endQuote.lowerBound], as: UTF8.self)
                            if let timestamp = fractionalFormatter.date(from: rawTimestamp) ?? standardFormatter.date(from: rawTimestamp),
                               result.lastCompactionAt == nil || timestamp > result.lastCompactionAt! {
                                result.lastCompactionAt = timestamp
                            }
                        }
                    }
                    searchStart = match.upperBound
                }
            }

            cursor += Int64(chunk.count)
            carry = Data(combined.suffix(overlap))
            if chunk.isEmpty { break }
        }
        return result
    }

    private func lastInterestingLine(in file: URL, size: Int64, maximumSearchBytes: Int64, kind: TailEventKind) throws -> Data? {
        let chunkSize: Int64 = 262_144
        var cursor = size
        let floor = max(0, size - maximumSearchBytes)
        var carry = Data()

        while cursor > floor {
            let length = min(chunkSize, cursor - floor)
            cursor -= length
            let chunk = try readRange(file, offset: cursor, length: length)
            var combined = chunk
            combined.append(carry)
            let lines = combined.split(separator: 0x0A, omittingEmptySubsequences: false)
            carry = Data(lines.first ?? Data.SubSequence())

            for line in lines.dropFirst().reversed() {
                let data = Data(line)
                if matchesTailEvent(data, kind: kind) { return data }
            }
        }
        if matchesTailEvent(carry, kind: kind) { return carry }
        return nil
    }

    private func matchesTailEvent(_ data: Data, kind: TailEventKind) -> Bool {
        switch (kind, parser.parse(line: data)) {
        case (.token, .tokenCount): true
        case (.lifecycle, .taskStarted), (.lifecycle, .taskCompleted): true
        default: false
        }
    }

    private func lastCompleteLineOffset(_ file: URL, size: Int64) throws -> Int64 {
        guard size > 0 else { return 0 }
        let length = min(size, 65_536)
        let tail = try readRange(file, offset: size - length, length: length)
        guard let newline = tail.lastIndex(of: 0x0A) else { return 0 }
        return size - length + Int64(newline + 1)
    }
}

private struct SessionIndexEntry: Decodable {
    let id: String
    let threadName: String?

    enum CodingKeys: String, CodingKey {
        case id
        case threadName = "thread_name"
    }
}

public enum JSONLStreamReader {
    public struct Result: Sendable { public let completeOffset: Int64 }

    public static func read(file: URL, from offset: Int64, maxLineBytes: Int = 1_048_576, onLine: (Data) -> Void) throws -> Result {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))

        var absoluteOffset = offset
        var completeOffset = offset
        var buffer = Data()
        var discardingOversizedLine = false

        while let chunk = try handle.read(upToCount: 262_144), !chunk.isEmpty {
            absoluteOffset += Int64(chunk.count)
            for byte in chunk {
                if byte == 0x0A {
                    if !discardingOversizedLine && !buffer.isEmpty { onLine(buffer) }
                    buffer.removeAll(keepingCapacity: true)
                    discardingOversizedLine = false
                    completeOffset = absoluteOffset - Int64(chunk.count) + Int64(chunk.distance(from: chunk.startIndex, to: chunk.firstIndex(of: byte) ?? chunk.startIndex)) + 1
                } else if !discardingOversizedLine {
                    if buffer.count < maxLineBytes { buffer.append(byte) }
                    else { buffer.removeAll(keepingCapacity: false); discardingOversizedLine = true }
                }
            }
            // Recompute from seek position to avoid ambiguity when a chunk has several newlines.
            if let lastNewline = chunk.lastIndex(of: 0x0A) {
                completeOffset = absoluteOffset - Int64(chunk.count) + Int64(lastNewline + 1)
            }
        }
        return Result(completeOffset: completeOffset)
    }
}

public final class CodexFileWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "CodexMonitor.file-watcher", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []
    private var descriptors: [Int32] = []

    public init() {}

    deinit { stop() }

    public func watch(_ urls: [URL], onChange: @escaping @Sendable () -> Void) {
        stop()
        for url in Array(Set(urls)) {
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .delete, .attrib],
                queue: queue
            )
            source.setEventHandler(handler: onChange)
            source.setCancelHandler { close(descriptor) }
            descriptors.append(descriptor)
            sources.append(source)
            source.resume()
        }
    }

    public func stop() {
        for source in sources { source.cancel() }
        sources.removeAll()
        descriptors.removeAll()
    }
}
