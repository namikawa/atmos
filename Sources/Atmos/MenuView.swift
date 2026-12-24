import AppKit
import AtmosCore
import SwiftUI

struct MenuView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reason = model.unavailableReason {
                WarningLabel(text: reason)
            }
            ForEach(Slot.allCases, id: \.self) { slot in
                SlotRow(model: model, slot: slot) {
                    Button("適用") { Task { await model.apply(slot) } }
                        .disabled(!model.isAssigned(slot) || model.isApplying)
                }
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 4) {
                ForEach(MeetingApp.allCases, id: \.self) { app in
                    GridRow {
                        Text(app.name)
                        Text(model.results[app]?.status.text ?? "")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(model.results[app]?.checkedAt.formatted(date: .omitted, time: .shortened) ?? "")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack {
                Button("写真の割り当て…") {
                    openWindow(id: AssignmentView.windowID)
                    // Dock に出ないアプリは、引数なしの activate() では前面に出ないことがある。
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await model.checkAssignedPhotos() }
                }
                Spacer()
                Button("終了") { NSApp.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 340)
    }
}

extension AppResult.Status {
    fileprivate var text: String {
        switch self {
        case .notConfigured: "設定なし"
        case .off: "オフ"
        case .applied: "適用済み"
        case .failed(let reason): "失敗: \(reason)"
        }
    }
}
