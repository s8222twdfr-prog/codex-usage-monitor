import Foundation
import Darwin
import CryptoKit

public actor UsageIndexer {
    public enum IndexerError: Error, LocalizedError {
        case dataDirectoryMissing, invalidSource(String), incompatibleStore
        public var errorDescription: String? {
            switch self {
            case .dataDirectoryMissing: "未找到 Codex 数据文件夹。"
            case .invalidSource(let detail): "索引未切换：\(detail)"
            case .incompatibleStore: "索引属于其他数据目录或版本；已保留原文件。"
            }
        }
    }

    private let dataDirectory: URL
    private let storeURL: URL
    private let legacyURL: URL?
    private let identity: String
    private var state = IndexState()
    private var loaded = false
    private var stateGeneration = 0
    private var persisted = false
    private var allowSaves = true
    private var dirty = false
    private var lastSaveAt = Date.distantPast
    private var pendingSave: Task<Void, Never>?
    private var cachedSnapshot: MonitorSnapshot?
    private var snapshotDay: Date?
    private var snapshotTimeZone: TimeZone?
    private var directories: Set<URL> = []
    private var unidentifiedSources: Set<URL> = []
    private var titleStamp: SourceStamp?
    private var latestTitles: [String: String] = [:]
    private var issues: [String] = []
    private var projections: [String: (total: TokenUsage, count: Int, record: SessionRecord)] = [:]
    private var jobs: [String: Backfill] = [:]
    private var sourcePaths: [String: URL] = [:]
    private var turnCache: [String: (stamp: SourceStamp, offset: Int64, ids: Set<String>)] = [:]
    private let chunkBudget: Int64 = 8 * 1_048_576

    private struct Backfill {
        var file: URL
        var stamp: SourceStamp
        var offset: Int64 = 0
        var reader: SessionIngestor
    }

    public init(dataDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"), storeURL: URL? = nil, legacyStoreURL: URL? = nil) {
        self.dataDirectory = URL(fileURLWithPath: Self.normalizedPath(dataDirectory.path), isDirectory: true)
        let root = self.dataDirectory.path
        let number = (try? FileManager.default.attributesOfItem(atPath: root)[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        identity = "\(root)#\(number)"
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Codex Monitor", isDirectory: true)
        let custom = storeURL ?? ProcessInfo.processInfo.environment["CODEX_MONITOR_STORE_PATH"].map(URL.init(fileURLWithPath:))
        let standard = Self.normalizedPath(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path) == root
        let suffix = SHA256.hash(data: Data(identity.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        self.storeURL = custom ?? support.appendingPathComponent(standard ? "index-v7.json" : "index-v7-\(suffix).json")
        legacyURL = legacyStoreURL ?? (custom == nil && standard ? support.appendingPathComponent("index-v1.json") : nil)
    }

    private static func normalizedPath(_ path: String) -> String {
        // Foundation may spell an existing directory and its children with different
        // /private aliases. POSIX canonicalization keeps persisted and discovered paths equal.
        if let pointer = path.withCString({ realpath($0, nil) }) {
            defer { free(pointer) }
            return String(cString: pointer)
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let parent = url.deletingLastPathComponent().path
        guard parent != url.path else { return url.path }
        let normalizedParent = normalizedPath(parent)
        return (normalizedParent == "/" ? "" : normalizedParent) + "/" + url.lastPathComponent
    }

    private func loadIfNeeded() throws {
        guard !loaded else { return }
        let fm = FileManager.default
        let url = fm.fileExists(atPath: storeURL.path) ? storeURL : legacyURL
        if let url, fm.fileExists(atPath: url.path) {
            var candidate = try JSONDecoder().decode(IndexState.self, from: Data(contentsOf: url))
            if let recorded = candidate.dataDirectoryIdentity {
                let parts = recorded.split(separator: "#", omittingEmptySubsequences: false)
                if parts.count == 2, UInt64(parts[1]) != nil {
                    candidate.dataDirectoryIdentity = Self.normalizedPath(String(parts[0])) + "#" + parts[1]
                } else { candidate.dataDirectoryIdentity = Self.normalizedPath(recorded) }
            }
            for id in candidate.sessions.keys {
                if let path = candidate.sessions[id]?.filePath { candidate.sessions[id]?.filePath = Self.normalizedPath(path) }
            }
            candidate.offsets = Dictionary(candidate.offsets.map { (Self.normalizedPath($0.key), $0.value) }, uniquingKeysWith: max)
            candidate.pathToSession = Dictionary(candidate.pathToSession.map { (Self.normalizedPath($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
            candidate.sourceStamps = candidate.sourceStamps.map { Dictionary($0.map { (Self.normalizedPath($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }) }
            guard [6, 7].contains(candidate.schemaVersion),
                  candidate.dataDirectoryIdentity == nil || candidate.dataDirectoryIdentity == identity ||
                  candidate.dataDirectoryIdentity == dataDirectory.path else { throw IndexerError.incompatibleStore }
            // A v6 index has no root identity. Only migrate sources contained in this root.
            guard candidate.sessions.values.allSatisfy({ $0.filePath.hasPrefix(dataDirectory.path + "/") }) else {
                throw IndexerError.incompatibleStore
            }
            state = candidate
            persisted = candidate.schemaVersion == 7 && candidate.parserVersion == 2 && url == storeURL
            if !persisted || candidate.parserVersion != 2 {
                for id in Array(state.sessions.keys) {
                    guard var session = state.sessions[id] else { continue }
                    session.needsBackfill = true; session.isFullyIndexed = false
                    session.usagePoints = session.usagePoints.map { point in
                        var copy = point; copy.attribution = "legacy"; return copy
                    }
                    state.sessions[id] = session
                }
            }
            lastSaveAt = (try? fm.attributesOfItem(atPath: storeURL.path)[.modificationDate] as? Date) ?? .distantPast
        }
        state.schemaVersion = 7
        state.parserVersion = 2
        state.dataDirectoryIdentity = identity
        state.sourceStamps = state.sourceStamps ?? [:]
        loaded = true
    }

    public func loadSnapshot() throws -> MonitorSnapshot {
        try loadIfNeeded()
        if cachedSnapshot == nil { cachedSnapshot = makeSnapshot() }
        return cachedSnapshot!
    }

    public func refresh() throws -> MonitorSnapshot { try refreshIfNeeded().snapshot }

    public func refreshIfNeeded(changedURLs: Set<URL>? = nil, now: Date = Date(), calendar: Calendar = .current) throws -> IndexRefreshResult {
        try loadIfNeeded()
        let initial = cachedSnapshot == nil
        let dayChanged = snapshotDay != calendar.startOfDay(for: now) || snapshotTimeZone != calendar.timeZone
        let normalizedChanges = changedURLs.map { Set($0.map { URL(fileURLWithPath: Self.normalizedPath($0.path)) }) }
        let discover = normalizedChanges == nil || normalizedChanges!.contains {
            $0.pathExtension != "jsonl" || $0.lastPathComponent == "session_index.jsonl" || state.pathToSession[$0.path] == nil
        }
        var changed = false
        if discover {
            let found = try discoverSources()
            changed = issues != found.issues
            issues = found.issues
            sourcePaths = Dictionary(uniqueKeysWithValues: found.files.filter { !$0.conflict }.map { ($0.id, $0.file) })
            let present = Set(found.files.map(\.id))
            for id in state.sessions.keys where !present.contains(id) {
                if state.sessions[id]?.sourceIssue != "来源暂时不可用，保留累计" {
                    state.sessions[id]?.sourceIssue = "来源暂时不可用，保留累计"; changed = true
                }
            }
            for source in found.files {
                try Task.checkCancellation()
                if source.conflict {
                    if state.sessions[source.id]?.sourceIssue != "同一会话来源冲突，保留累计" {
                        state.sessions[source.id]?.sourceIssue = "同一会话来源冲突，保留累计"; changed = true
                    }
                    continue
                }
                changed = try update(source.file, id: source.id, stamp: source.stamp) || changed
            }
        } else {
            for file in normalizedChanges ?? [] {
                guard let id = state.pathToSession[file.path], let stamp = try? SourceStamp(url: file) else { continue }
                changed = try update(file, id: id, stamp: stamp) || changed
            }
        }
        changed = applyTitles() || changed
        if changed { stateGeneration += 1 }
        if changed || initial || dayChanged {
            normalizeQuotaHistory()
            cachedSnapshot = makeSnapshot(now: now, calendar: calendar)
        }
        if changed || !persisted {
            dirty = true
            if persisted { scheduleSave() } else { try saveImmediately() }
        }
        return IndexRefreshResult(snapshot: cachedSnapshot ?? makeSnapshot(now: now, calendar: calendar), didChange: changed || initial || dayChanged)
    }

    private func update(_ file: URL, id: String, stamp: SourceStamp) throws -> Bool {
        if jobs[id] != nil { return false }
        let old = state.sessions[id]
        let oldPath = old?.filePath ?? file.path
        let previousStamp = state.sourceStamps?[oldPath]
        let offset = state.offsets[oldPath] ?? 0
        let moved = oldPath != file.path
        let unchanged = previousStamp.map { stamp.unchanged(from: $0) } ?? false
        if unchanged && !moved && old?.needsBackfill != true && old?.sourceIssue == nil { return false }
        let appendSafe = previousStamp.map { stamp.sameFile(as: $0) && stamp.size >= offset &&
            (stamp.size > $0.size || stamp.unchanged(from: $0)) } ?? false
        if let previousStamp, old?.needsBackfill != true,
           !(try SourceVerification.matches(file, seal: previousStamp, allBlocks: !appendSafe || moved)) {
            if state.sessions[id]?.sourceIssue == "来源已改写，保留累计待核对" { return false }
            state.sessions[id]?.sourceIssue = "来源已改写，保留累计待核对"
            return true
        }
        if let old, old.needsBackfill != true, appendSafe {
            let inherited = try old.forkedFromID.flatMap { try parentTurns($0) }
            var reader = SessionIngestor(session: old, inheritedTurnIDs: inherited)
            reader.session.filePath = file.path
            reader.session.sourceIssue = nil
            let result = try JSONLStreamReader.read(file: file, from: offset, through: stamp.size) {
                reader.apply($0, fallbackDate: stamp.modifiedAt)
            }
            try commit(reader, file: file, offset: result.completeOffset, stamp: stamp, previous: previousStamp)
            if moved { state.offsets.removeValue(forKey: oldPath); state.pathToSession.removeValue(forKey: oldPath); state.sourceStamps?.removeValue(forKey: oldPath) }
            return true
        }
        var record = SessionRecord(id: id, filePath: file.path, startedAt: stamp.modifiedAt, updatedAt: stamp.modifiedAt)
        record.conversationTitle = old?.conversationTitle
        record.forkedFromID = try sourceMetadata(file)?.forkedFromID
        let inherited = try record.forkedFromID.flatMap { try parentTurns($0) }
        var job = Backfill(file: file, stamp: stamp, reader: SessionIngestor(session: record, inheritedTurnIDs: inherited))
        let result = try JSONLStreamReader.read(file: file, from: 0, through: stamp.size, byteLimit: chunkBudget) {
            job.reader.apply($0, fallbackDate: stamp.modifiedAt)
        }
        job.offset = result.completeOffset
        if try isComplete(job) {
            job.reader.session.isFullyIndexed = true
            job.reader.session.needsBackfill = false
            try commit(job.reader, file: file, offset: job.offset, stamp: stamp, replaceProjection: true)
        } else {
            jobs[id] = job
            if state.sessions[id] == nil { state.sessions[id] = job.reader.session }
            state.sessions[id]?.needsBackfill = true
            state.sessions[id]?.isFullyIndexed = false
            state.sessions[id]?.sourceIssue = nil
        }
        return true
    }

    // One bounded chunk per call. Existing totals remain visible until a complete replacement is ready.
    public func backfillNext() throws -> IndexRefreshResult? {
        guard let id = jobs.keys.sorted(by: { (state.sessions[$0]?.updatedAt ?? .distantPast) > (state.sessions[$1]?.updatedAt ?? .distantPast) }).first,
              var job = jobs.removeValue(forKey: id) else { return nil }
        do {
            let current = try SourceStamp(url: job.file)
            guard current.sameFile(as: job.stamp), current.size >= job.stamp.size,
                  current.size != job.stamp.size || current.modifiedAt == job.stamp.modifiedAt else {
                state.sessions[id]?.sourceIssue = "补齐期间来源已改写，等待重新核对"
                cachedSnapshot = makeSnapshot()
                return IndexRefreshResult(snapshot: cachedSnapshot!, didChange: true)
            }
            let result = try JSONLStreamReader.read(file: job.file, from: job.offset, through: job.stamp.size, byteLimit: chunkBudget) {
                job.reader.apply($0, fallbackDate: job.stamp.modifiedAt)
            }
            job.offset = result.completeOffset
            if try isComplete(job) {
                job.reader.session.isFullyIndexed = true
                job.reader.session.needsBackfill = false
                try commit(job.reader, file: job.file, offset: job.offset, stamp: job.stamp, replaceProjection: true)
                _ = applyTitles()
                normalizeQuotaHistory()
                stateGeneration += 1
                dirty = true; scheduleSave()
                cachedSnapshot = makeSnapshot()
                return IndexRefreshResult(snapshot: cachedSnapshot!, didChange: true)
            }
            jobs[id] = job
            return IndexRefreshResult(snapshot: cachedSnapshot ?? makeSnapshot(), didChange: false)
        } catch {
            jobs[id] = job
            throw error
        }
    }

    private func isComplete(_ job: Backfill) throws -> Bool {
        if job.offset >= job.stamp.size { return true }
        // An unterminated final line belongs to the next append, not to this snapshot.
        let handle = try FileHandle(forReadingFrom: job.file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(job.offset))
        let tail = try handle.read(upToCount: Int(min(1_048_576, job.stamp.size - job.offset))) ?? Data()
        return job.stamp.size - job.offset < 1_048_576 && !tail.contains(10)
    }

    private func commit(_ reader: SessionIngestor, file: URL, offset: Int64, stamp: SourceStamp, previous: SourceStamp? = nil, replaceProjection: Bool = false) throws {
        let sealed = try SourceVerification.seal(file, stamp: stamp, through: offset, previous: previous)
        if replaceProjection { projections.removeValue(forKey: reader.session.id) }
        for path in state.pathToSession.keys where state.pathToSession[path] == reader.session.id && path != file.path {
            state.pathToSession.removeValue(forKey: path); state.offsets.removeValue(forKey: path); state.sourceStamps?.removeValue(forKey: path)
        }
        state.sessions[reader.session.id] = reader.session
        state.offsets[file.path] = offset
        state.pathToSession[file.path] = reader.session.id
        state.sourceStamps?[file.path] = sealed
        state.malformedLineCount += reader.malformed
        for quota in reader.quotas {
            if state.quotaByKind[quota.kind]?.capturedAt ?? .distantPast <= quota.capturedAt { state.quotaByKind[quota.kind] = quota }
            state.quotaHistory.append(QuotaUsageSample(quota: quota))
        }
    }

    public func rebuildFully() async throws -> MonitorSnapshot {
        try loadIfNeeded()
        let originalGeneration = stateGeneration
        // Build in another actor; cancellation or any source conflict leaves the live state and store intact.
        let candidate = UsageIndexer(dataDirectory: dataDirectory, storeURL: storeURL.appendingPathExtension(UUID().uuidString + ".candidate"))
        await candidate.loadEmpty()
        _ = try await candidate.refreshIfNeeded()
        while try await candidate.backfillNext() != nil { try Task.checkCancellation() }
        let replacement = await candidate.exportState()
        guard replacement.sessions.values.allSatisfy({ $0.sourceIssue == nil }),
              await candidate.sourceIssues().isEmpty else { throw IndexerError.invalidSource("来源缺失或冲突") }
        let missing = Set(state.sessions.keys).subtracting(replacement.sessions.keys)
        guard missing.isEmpty else { throw IndexerError.invalidSource("缺少 \(missing.count) 个已知会话的来源") }
        let next = replacement
        guard stateGeneration == originalGeneration else { throw IndexerError.invalidSource("重建期间有新数据到达，请重新重建") }
        try Task.checkCancellation()
        try write(next, to: storeURL)
        pendingSave?.cancel(); pendingSave = nil
        stateGeneration += 1
        state = next; jobs = [:]; projections = [:]; dirty = false; persisted = true; lastSaveAt = Date()
        cachedSnapshot = makeSnapshot()
        return cachedSnapshot!
    }

    private func loadEmpty() { allowSaves = false; loaded = true; persisted = true; state.dataDirectoryIdentity = identity; state.sourceStamps = [:] }
    private func exportState() -> IndexState { state }
    private func sourceIssues() -> [String] { issues }

    public func clearMonitorHistory() throws -> MonitorSnapshot {
        let empty = IndexState()
        try write(empty, to: storeURL)
        pendingSave?.cancel(); pendingSave = nil
        stateGeneration += 1
        state = empty; loaded = false; jobs = [:]; projections = [:]; cachedSnapshot = nil; dirty = false
        return MonitorSnapshot()
    }

    public func refreshCalendar(now: Date = Date(), calendar: Calendar = .current) -> IndexRefreshResult? {
        guard cachedSnapshot != nil,
              snapshotDay != calendar.startOfDay(for: now) || snapshotTimeZone != calendar.timeZone else { return nil }
        cachedSnapshot = makeSnapshot(now: now, calendar: calendar)
        return IndexRefreshResult(snapshot: cachedSnapshot!, didChange: true)
    }

    public func currentSnapshot() -> MonitorSnapshot { cachedSnapshot ?? makeSnapshot() }
    public func flush() throws { if dirty { try saveImmediately() } }

    public var watchedURLs: [URL] {
        var urls = directories.union([dataDirectory])
        urls.formUnion(unidentifiedSources)
        urls.insert(dataDirectory.appendingPathComponent("session_index.jsonl"))
        for session in state.sessions.values where session.activeTurnID != nil ||
            (state.sourceStamps?[session.filePath]?.modifiedAt ?? session.updatedAt) > Date().addingTimeInterval(-3600) {
            urls.insert(URL(fileURLWithPath: session.filePath))
        }
        return Array(urls)
    }

    private struct Source { var id: String; var file: URL; var stamp: SourceStamp; var conflict = false }
    private func discoverSources() throws -> (files: [Source], issues: [String]) {
        let fm = FileManager.default
        let roots = ["sessions", "archived_sessions"].map { dataDirectory.appendingPathComponent($0) }
        guard roots.contains(where: { fm.fileExists(atPath: $0.path) }) else { throw IndexerError.dataDirectoryMissing }
        var byID: [String: Source] = [:]
        var errors: [String] = []
        unidentifiedSources = []
        directories = Set(roots.filter { fm.fileExists(atPath: $0.path) })
        for root in roots {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for case let discovered as URL in enumerator {
                let file = URL(fileURLWithPath: Self.normalizedPath(discovered.path))
                try Task.checkCancellation()
                if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { directories.insert(file); continue }
                guard file.pathExtension == "jsonl" else { continue }
                do {
                    let stamp = try SourceStamp(url: file)
                    let oldStamp = state.sourceStamps?[file.path]
                    let id = oldStamp.map { stamp.sameFile(as: $0) && (stamp.size > $0.size || stamp.unchanged(from: $0)) } == true
                        ? state.pathToSession[file.path] : nil
                    guard let resolved = try id ?? sourceID(file) else {
                        unidentifiedSources.insert(file)
                        errors.append("无法识别来源：\(file.lastPathComponent)"); continue
                    }
                    let incoming = Source(id: resolved, file: file, stamp: stamp)
                    if var previous = byID[resolved] {
                        if previous.conflict { continue }
                        let short = previous.stamp.size <= stamp.size ? previous : incoming
                        let long = previous.stamp.size <= stamp.size ? incoming : previous
                        if try SourceVerification.isPrefix( short.file, of: long.file, length: short.stamp.size) {
                            byID[resolved] = long
                        } else {
                            previous.conflict = true; byID[resolved] = previous
                            errors.append("同一会话的两个来源内容不同：\(resolved)")
                        }
                    } else { byID[resolved] = incoming }
                } catch { errors.append("来源读取失败：\(file.lastPathComponent)") }
            }
        }
        return (byID.values.sorted { $0.stamp.modifiedAt > $1.stamp.modifiedAt }, errors.sorted())
    }

    private func firstSourceLine(_ file: URL) throws -> Data? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var line = Data()
        while line.count <= 1_048_576 {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 4096), !chunk.isEmpty else { return nil }
            if let newline = chunk.firstIndex(of: 10) {
                line.append(chunk[..<newline])
                return line.count <= 1_048_576 ? line : nil
            }
            line.append(chunk)
        }
        return nil
    }

    private func sourceID(_ file: URL) throws -> String? {
        guard let first = try firstSourceLine(file),
              case let .sessionMeta(id, _, _, _) = CodexEventParser().parse(line: first) else { return nil }
        return id
    }

    private func sourceMetadata(_ file: URL) throws -> SessionSourceMetadata? {
        guard let line = try firstSourceLine(file),
              case let .sessionMeta(_, _, source, _) = CodexEventParser().parse(line: line) else { return nil }
        return source
    }

    private func parentTurns(_ id: String) throws -> Set<String>? {
        guard let file = sourcePaths[id] ?? state.sessions[id].map({ URL(fileURLWithPath: $0.filePath) }),
              let stamp = try? SourceStamp(url: file) else { return nil }
        if let cached = turnCache[id], stamp.unchanged(from: cached.stamp) { return cached.ids }
        let prior = turnCache[id]
        let append = prior.map { stamp.sameFile(as: $0.stamp) && stamp.size >= $0.offset } ?? false
        var ids = append ? prior!.ids : []
        let parser = CodexEventParser()
        let result = try JSONLStreamReader.read(file: file, from: append ? prior!.offset : 0, through: stamp.size) { line in
            guard line.prefix(512).range(of: Data("\"task_started\"".utf8)) != nil,
                  case let .taskStarted(turnID, _) = parser.parse(line: line), let turnID else { return }
            ids.insert(turnID)
        }
        turnCache[id] = (stamp, result.completeOffset, ids)
        return ids
    }

    private func applyTitles() -> Bool {
        let file = dataDirectory.appendingPathComponent("session_index.jsonl")
        if let stamp = try? SourceStamp(url: file), titleStamp.map({ stamp.unchanged(from: $0) }) != true,
           let data = try? Data(contentsOf: file) {
            struct Entry: Decodable { var id: String; var thread_name: String?; var updated_at: String? }
            let decoder = JSONDecoder()
            var titles: [String: String] = [:]
            var dates: [String: Date] = [:]
            for line in data.split(separator: 10) {
                guard let entry = try? decoder.decode(Entry.self, from: Data(line)),
                      let title = entry.thread_name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { continue }
                let date = entry.updated_at.flatMap(DateParser.parse)
                if let previous = dates[entry.id], let date, date < previous { continue }
                titles[entry.id] = title
                dates[entry.id] = date
            }
            latestTitles = titles; titleStamp = stamp
        }
        var changed = false
        for (id, title) in latestTitles where state.sessions[id] != nil && state.sessions[id]?.conversationTitle != title {
            state.sessions[id]?.conversationTitle = title; changed = true
        }
        return changed
    }

    private func normalizeQuotaHistory() {
        let cutoff = (state.quotaByKind.values.map(\.capturedAt).max() ?? Date()).addingTimeInterval(-28 * 86400)
        var seen: [String: QuotaUsageSample] = [:]
        state.quotaHistory = state.quotaHistory.filter { $0.capturedAt >= cutoff }.sorted { $0.capturedAt < $1.capturedAt }.filter { sample in
            let key = "\(sample.kind.rawValue):\(sample.limitID ?? "codex")"
            defer { seen[key] = sample }
            guard let last = seen[key] else { return true }
            return last.usedPercent != sample.usedPercent || abs((last.resetsAt ?? .distantPast).timeIntervalSince(sample.resetsAt ?? .distantPast)) >= 5
        }
    }

    private func makeSnapshot(now: Date = Date(), calendar: Calendar = .current) -> MonitorSnapshot {
        if snapshotTimeZone != calendar.timeZone { projections = [:] }
        let sessions = state.sessions.values.map { raw -> SessionRecord in
            var result = raw
            let count = raw.usagePoints.count + (raw.adjustments?.count ?? 0)
            if let cache = projections[raw.id], cache.total == raw.total, cache.count == count {
                result.usagePoints = cache.record.usagePoints; result.adjustments = cache.record.adjustments
                result.pricingSummary = cache.record.pricingSummary
            } else {
                result.pricingSummary = PricingCatalog.estimate(session: raw)
                struct Key: Hashable { var day: Date; var model: String?; var effort: String?; var tier: String?; var long: Bool?; var attribution: String? }
                var points: [Key: UsagePoint] = [:]
                var order: [Key: Int] = [:]
                for (index, point) in raw.usagePoints.enumerated() {
                    let key = Key(day: calendar.startOfDay(for: point.timestamp), model: point.model, effort: point.reasoningEffort,
                                  tier: point.serviceTier, long: point.isLongContext, attribution: point.attribution)
                    order[key] = index
                    if points[key] != nil { points[key]?.delta += point.delta }
                    else { var copy = point; copy.timestamp = key.day; points[key] = copy }
                }
                result.usagePoints = points.sorted { lhs, rhs in
                    lhs.key.day == rhs.key.day ? order[lhs.key, default: 0] < order[rhs.key, default: 0] : lhs.key.day < rhs.key.day
                }.map(\.value)
                // Corrections have no defensible historical day/model allocation.
                result.adjustments = raw.adjustments
                projections[raw.id] = (raw.total, count, result)
            }
            return result
        }.sorted { $0.updatedAt > $1.updatedAt }
        snapshotDay = calendar.startOfDay(for: now); snapshotTimeZone = calendar.timeZone
        return MonitorSnapshot(sessions: sessions, quotaByKind: state.quotaByKind, quotaHistory: state.quotaHistory,
            daily: Self.aggregateDaily(sessions, calendar: calendar, now: now), malformedLineCount: state.malformedLineCount,
            isIndexing: !jobs.isEmpty || state.sessions.values.contains { $0.needsBackfill == true }, lastRefresh: now, indexingIssues: issues)
    }

    public static func aggregateDaily(_ sessions: [SessionRecord], calendar: Calendar = .current, now: Date = Date(), days: Int = 30) -> [DailyUsage] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
        var totals: [Date: TokenUsage] = [:]
        var ids: [Date: Set<String>] = [:]
        for session in sessions {
            for point in session.usagePoints where point.attribution == nil {
                let day = calendar.startOfDay(for: point.timestamp)
                guard day >= start && day <= today else { continue }
                totals[day, default: .zero] += point.delta; ids[day, default: []].insert(session.id)
            }
        }
        return (0..<days).compactMap { n in
            guard let day = calendar.date(byAdding: .day, value: n, to: start) else { return nil }
            return DailyUsage(date: day, usage: totals[day, default: .zero], sessionCount: ids[day, default: []].count)
        }
    }

    private func scheduleSave() {
        guard allowSaves, dirty, pendingSave == nil else { return }
        let delay = max(2, 300 - Date().timeIntervalSince(lastSaveAt))
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.scheduledSave()
        }
    }
    private func scheduledSave() {
        pendingSave = nil
        do { try saveImmediately() }
        catch { issues.append("索引保存失败：\(error.localizedDescription)"); lastSaveAt = Date(); scheduleSave() }
    }
    private func saveImmediately() throws {
        try write(state, to: storeURL)
        dirty = false; persisted = true; lastSaveAt = Date()
        pendingSave?.cancel(); pendingSave = nil
    }
    private func write(_ candidate: IndexState, to url: URL) throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(candidate)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }
}

public final class CodexFileWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "CodexMonitor.file-watcher", qos: .utility)
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    public init() {}
    deinit { stop() }
    public func watch(_ urls: [URL], onChange: @escaping @Sendable (URL) -> Void) {
        let paths = Set(urls.map(\.path))
        for path in Array(sources.keys) where !paths.contains(path) { sources.removeValue(forKey: path)?.cancel() }
        for url in Set(urls) where sources[url.path] == nil {
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .delete, .attrib], queue: queue)
            source.setEventHandler { onChange(url) }
            source.setCancelHandler { close(descriptor) }
            sources[url.path] = source; source.resume()
        }
    }
    public func stop() { for source in sources.values { source.cancel() }; sources.removeAll() }
}
