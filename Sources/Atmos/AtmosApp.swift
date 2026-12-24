import AppKit
import AtmosCore
import SwiftUI

@main
struct AtmosApp: App {
    private let model: AppModel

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
        Task { await model.start() }
    }

    var body: some Scene {
        MenuBarExtra("Atmos", systemImage: "photo.on.rectangle") {
            MenuView(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("写真の割り当て", id: AssignmentView.windowID) {
            AssignmentView(model: model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}
