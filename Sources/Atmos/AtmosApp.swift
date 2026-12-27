import AppKit
import AtmosCore
import SwiftUI

@main
struct AtmosApp: App {
    private let model: AppModel
    private let loginItem = LoginItem()

    init() {
        guard let identifier = Bundle.main.bundleIdentifier else {
            FileHandle.standardError.write(
                Data("アプリの識別子を取得できません。scripts/build-app.sh で作った Atmos.app を起動してください。\n".utf8))
            exit(1)
        }
        let isAlreadyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains { $0.processIdentifier != getpid() }
        if isAlreadyRunning { exit(0) }

        let model = AppModel(appIdentifier: identifier)
        self.model = model
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { model.wake() }
        }
        NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { model.clockChanged() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { model.terminate() }
        }
        model.start()
    }

    var body: some Scene {
        let icon: (name: String, label: String) = if model.hasWarning {
            ("exclamationmark.triangle.fill", "Atmos、警告あり")
        } else if model.mode == .paused {
            ("pause.rectangle", "Atmos、一時停止中")
        } else {
            ("photo.on.rectangle", "Atmos、自動切替中")
        }
        MenuBarExtra {
            MenuView(model: model, loginItem: loginItem)
        } label: {
            Label(icon.label, systemImage: icon.name)
        }
        .menuBarExtraStyle(.window)

        Window("写真の割り当て", id: AssignmentView.windowID) {
            AssignmentView(model: model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("設定", id: SettingsView.windowID) {
            SettingsView(model: model, loginItem: loginItem)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}
