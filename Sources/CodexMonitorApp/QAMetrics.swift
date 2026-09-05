import CodexMonitorCore
import Foundation

// Numeric, opt-in test telemetry. Never enabled for normal app usage.
enum QAMetrics {
    static func record(_ snapshot: MonitorSnapshot) {
        let env = ProcessInfo.processInfo.environment
        guard env["CODEX_MONITOR_QA"] == "1", let store = env["CODEX_MONITOR_STORE_PATH"],
              store.hasPrefix("/private/tmp/") || store.hasPrefix("/tmp/") else { return }
        let directory = URL(fileURLWithPath: store).deletingLastPathComponent()
        let sample: [String: Any] = ["publishedAt": Date().timeIntervalSince1970,
                                    "sessionCount": snapshot.sessions.count,
                                    "total": snapshot.sessions.first { $0.id == "synthetic-0" }?.total.total ?? 0,
                                    "indexing": snapshot.isIndexing]
        guard let data = try? JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]) else { return }
        try? data.write(to: directory.appendingPathComponent("ready-state.json"), options: .atomic)
        let trace = directory.appendingPathComponent("publications.jsonl")
        if !FileManager.default.fileExists(atPath: trace.path) { FileManager.default.createFile(atPath: trace.path, contents: nil) }
        if let handle = try? FileHandle(forWritingTo: trace) {
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data + Data([10])); try? handle.close()
        }
    }
}
