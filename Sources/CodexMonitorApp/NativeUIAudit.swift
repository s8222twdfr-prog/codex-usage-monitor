import AppKit
import CodexMonitorCore
import SwiftUI

// Opt-in test artifact rendering. Does not drive or capture other applications.
@MainActor enum NativeUIAudit {
    static func render(model: MonitorViewModel, directory: URL, analysis: ScopeAnalysis) async throws {
        guard directory.path.hasPrefix("/private/tmp/") else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model.selectCurrentSession("synthetic-0")
        var timings: [String: [Double]] = [:]
        func export<V: View>(_ name: String, _ view: V, size: NSSize, dark: Bool = false) async throws {
            let host = NSHostingView(rootView: view.environmentObject(model)
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            let present = ProcessInfo.processInfo.environment["CODEX_MONITOR_UI_PRESENT"] == "1"
            if present { window.center(); window.orderFront(nil) }
            defer { window.close() }
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(present ? 600 : 250))
            var samples: [Double] = []
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            for _ in 0..<20 {
                let start = Date()
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: bitmap)
                samples.append(Date().timeIntervalSince(start) * 1000)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
            try png.write(to: directory.appendingPathComponent(name + ".png"))
            timings[name] = samples
        }
        try await export("menu", MenuPopoverView(), size: NSSize(width: 390, height: 1200))
        try await export("dashboard", DashboardView(initialAnalysis: analysis), size: NSSize(width: 1200, height: 900))
        try await export("settings", SettingsView(), size: NSSize(width: 560, height: 540))
        try await export("menu-dark", MenuPopoverView(), size: NSSize(width: 390, height: 1200), dark: true)
        try await export("dashboard-dark", DashboardView(initialAnalysis: analysis), size: NSSize(width: 1200, height: 900), dark: true)
        try JSONEncoder().encode(timings).write(to: directory.appendingPathComponent("layout-timings.json"))
        let state: [String: String] = ["menuTitle": model.menuTitle,
                                      "cacheRate": model.currentSession.map { CodexMonitorCore.UsageFormatters.cacheRate($0.total) } ?? "不可用",
                                      "sessionCount": String(model.snapshot.sessions.count)]
        try JSONEncoder().encode(state).write(to: directory.appendingPathComponent("visible-values.json"))
    }
}
