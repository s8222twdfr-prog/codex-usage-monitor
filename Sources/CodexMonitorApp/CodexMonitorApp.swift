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
        }
        .menuBarExtraStyle(.window)

        Window("Codex 用量监控", id: "dashboard") {
            DashboardView()
                .environmentObject(model)
                .frame(minWidth: 880, minHeight: 620)
        }
        .defaultSize(width: 980, height: 700)

        Settings {
            SettingsView()
                .environmentObject(model)
                .frame(width: 520, height: 430)
        }
    }
}

private struct MenuBarStatusLabel: View {
    let title: String
    let iconOnly: Bool

    var body: some View {
        if iconOnly {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .accessibilityLabel("Codex 用量监控")
        } else {
            Label {
                Text(title)
                    .font(.system(.body, design: .monospaced))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "gauge.with.dots.needle.33percent")
            }
            .labelStyle(.titleAndIcon)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}
