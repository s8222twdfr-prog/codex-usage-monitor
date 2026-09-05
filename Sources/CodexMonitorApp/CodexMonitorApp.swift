import CodexMonitorCore
import SwiftUI

@main
struct CodexMonitorApp: App {
    @StateObject private var model = MonitorViewModel()

    var body: some Scene {
        MenuBarExtra {
            MenuPopoverView()
                .environmentObject(model)
        } label: {
            MenuBarStatusLabel(
                title: model.menuTitle,
                iconOnly: model.menuDisplay == .iconOnly
            )
            .task { model.start() }
        }
        .menuBarExtraStyle(.window)

        Window("Codex 用量监控", id: "dashboard") {
            dashboard
        }
        .defaultSize(width: 1120, height: 780)

        Settings {
            SettingsView()
                .environmentObject(model)
                .frame(width: 560, height: 540)
        }
    }

    private var dashboard: some View {
        DashboardView()
            .environmentObject(model)
            .frame(minWidth: 980, minHeight: 680)
    }
}

private struct MenuBarStatusLabel: View {
    let title: String
    let iconOnly: Bool

    var body: some View {
        if iconOnly {
            TokenRingMark(colorful: false)
                .frame(width: 17, height: 17)
                .accessibilityLabel("Codex 用量监控")
        } else {
            HStack(spacing: 5) {
                TokenRingMark(colorful: false)
                    .frame(width: 17, height: 17)
                Text(title)
                    .font(.system(.body, design: .monospaced))
                    .monospacedDigit()
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Codex 用量监控 \(title)")
        }
    }
}
