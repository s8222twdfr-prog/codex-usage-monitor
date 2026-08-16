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

    public init(dataDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"), storeURL: URL? = nil) {
        self.dataDirectory = dataDirectory
        self.sessionsDirectory = dataDirectory.appendingPathComponent("sessions", isDirectory: true)
        let defaultStore = ProcessInfo.processInfo.environment["CODEX_MONITOR_STORE_PATH"].map(URL.init(fileURLWithPath:)) ??
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Codex Monitor", isDirectory: true)
                .appendingPathComponent("index-v1.json")
        self.storeURL = storeURL ?? defaultStore
        self.state = Self.load(from: storeURL ?? defaultStore)
    }

    public func refresh() throws -> MonitorSnapshot {
        guard FileManager.default.fileExists(atPath: sessionsDirectory.path) else {
            throw IndexerError.dataDirectoryMissing
        }

        for file in try sessionFiles() {
            let path = file.path
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modifiedAt = attributes[.modificationDate] as? Date ?? .distantPast

            if let offset = state.offsets[path] {
                if size < offset {
                    resetFile(path)
                    try quickBootstrap(file, modifiedAt: modifiedAt, size: size)
                } else if size > offset {
                    try readAppendedContent(file, from: offset, modifiedAt: modifiedAt)
                }
            } else {
                try quickBootstrap(file, modifiedAt: modifiedAt, size: size)
            }
        }

        try save()
        return snapshot()
    }

    public func rebuildFully() throws -> MonitorSnapshot {
        state = IndexState()
        for file in try sessionFiles() {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let modifiedAt = attributes[.modificationDate] as? Date ?? .distantPast
            try readAppendedContent(file, from: 0, modifiedAt: modifiedAt)
        }
        try save()
        return snapshot()
    }

    public func clearMonitorHistory() throws -> MonitorSnapshot {
        state = IndexState()
        if FileManager.default.fileExists(atPath: storeURL.path) {
            try FileManager.default.removeItem(at: storeURL)
        }
        return snapshot()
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
        for line in prefixLines.prefix(24) {
            let data = Data(line)
            if isInteresting(data) { apply(line: data, file: file, fallbackDate: modifiedAt, bootstrap: true) }
        }

        if let tokenLine = try lastInterestingLine(in: file, size: size, maximumSearchBytes: 67_108_864) {
            apply(line: tokenLine, file: file, fallbackDate: modifiedAt, bootstrap: true)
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
        case let .sessionMeta(id, cwd, timestamp):
            state.pathToSession[path] = id
            if state.sessions[id] == nil {
                state.sessions[id] = SessionRecord(
                    id: id,
                    filePath: path,
                    project: projectName(from: cwd),
                    startedAt: normalized(timestamp, fallback: fallbackDate),
                    updatedAt: fallbackDate
                )
            } else if let cwd {
                state.sessions[id]?.project = projectName(from: cwd)
            }

        case let .turnContext(model, cwd, timestamp):
            let id = ensureSession(for: file, timestamp: timestamp, fallbackDate: fallbackDate)
            if let model { state.sessions[id]?.model = model }
            if let cwd { state.sessions[id]?.project = projectName(from: cwd) }

        case let .tokenCount(cumulative, last, contextWindow, quotas, timestamp):
            let eventDate = normalized(timestamp, fallback: fallbackDate)
            let id = ensureSession(for: file, timestamp: eventDate, fallbackDate: fallbackDate)
            guard var session = state.sessions[id] else { return }

            if let cumulative {
                if bootstrap && session.lastCumulative == nil {
                    session.total = cumulative
                    session.lastCumulative = cumulative
                    session.usagePoints = [UsagePoint(timestamp: eventDate, delta: cumulative)]
                } else {
                    var accumulator = TokenAccumulator(accumulated: session.total, lastCumulative: session.lastCumulative)
                    let delta = accumulator.ingest(cumulative: cumulative)
                    session.total = accumulator.accumulated
                    session.lastCumulative = accumulator.lastCumulative
                    if delta.total > 0 { session.usagePoints.append(UsagePoint(timestamp: eventDate, delta: delta)) }
                }
            }
            session.lastRequest = last
            session.contextWindow = contextWindow ?? session.contextWindow
            session.updatedAt = max(session.updatedAt, eventDate)
            state.sessions[id] = session

            for quota in quotas {
                if let current = state.quotaByKind[quota.kind], current.capturedAt > quota.capturedAt { continue }
                state.quotaByKind[quota.kind] = quota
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

    private func projectName(from cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "未知项目" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    private func normalized(_ date: Date, fallback: Date) -> Date {
        date == .distantPast ? fallback : date
    }

    private func snapshot() -> MonitorSnapshot {
        let sessions = state.sessions.values.sorted { $0.updatedAt > $1.updatedAt }
        return MonitorSnapshot(
            sessions: sessions,
            quotaByKind: state.quotaByKind,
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

    private static func load(from url: URL) -> IndexState {
        guard let data = try? Data(contentsOf: url), let state = try? JSONDecoder().decode(IndexState.self, from: data), state.schemaVersion == 1 else {
            return IndexState()
        }
        return state
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        try data.write(to: storeURL, options: .atomic)
    }

    private func readRange(_ file: URL, offset: Int64, length: Int64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: Int(length)) ?? Data()
    }

    private func lastInterestingLine(in file: URL, size: Int64, maximumSearchBytes: Int64) throws -> Data? {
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
                if data.range(of: Data("\"token_count\"".utf8)) != nil,
                   case .tokenCount = parser.parse(line: data) { return data }
            }
        }
        if carry.range(of: Data("\"token_count\"".utf8)) != nil,
           case .tokenCount = parser.parse(line: carry) { return carry }
        return nil
    }

    private func lastCompleteLineOffset(_ file: URL, size: Int64) throws -> Int64 {
        guard size > 0 else { return 0 }
        let length = min(size, 65_536)
        let tail = try readRange(file, offset: size - length, length: length)
        guard let newline = tail.lastIndex(of: 0x0A) else { return 0 }
        return size - length + Int64(newline + 1)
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
