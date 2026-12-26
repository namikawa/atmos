import AppKit
import AtmosCore
import SwiftUI

struct MenuView: View {
    let model: AppModel
    let loginItem: LoginItem
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Atmos").font(.headline)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text(version).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let reason = model.unavailableReason {
                WarningLabel(text: reason)
            }
            SwitchStatus(model: model)
            if let selection = model.selection {
                HStack {
                    Thumbnail(image: selection.thumbnail)
                    VStack(alignment: .leading) {
                        Text(selection.slot.name)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("天気  \(selection.weather.name)")
                        Text("\(selection.succeededAt.tokyoDateAndTime) 取得")
                    }
                }
            }
            if model.weatherUnavailable && model.mode == .paused {
                Text("天気を取得できません").foregroundStyle(.secondary)
            }
            if model.jmaUnavailable {
                Text("気象庁の予報を利用できません").foregroundStyle(.secondary)
            }
            ForEach(model.warningMessages, id: \.self) { WarningLabel(text: $0) }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 4) {
                ForEach(MeetingApp.allCases, id: \.self) { app in
                    GridRow {
                        Text(app.name)
                        Text(model.results[app]?.status.text ?? "")
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(model.results[app]?.checkedAt.tokyoTime ?? "")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            if model.mode == .paused && !model.requiredPhotosAssigned {
                Text("昼と夜の空いている枠に写真を割り当ててください")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if model.mode == .auto {
                    Button("一時停止") { model.pause() }
                } else {
                    Button("自動切替を開始") { model.enableAutoSwitch() }
                        .disabled(!model.requiredPhotosAssigned)
                }
                Button("今すぐ反映") { model.applyNow() }
                    .disabled(!model.requiredPhotosAssigned)
            }
            HStack {
                Button("写真の割り当て…") {
                    showWindow(AssignmentView.windowID)
                    Task { await model.checkAssignedPhotos() }
                }
                Button("設定…") {
                    loginItem.refresh()
                    showWindow(SettingsView.windowID)
                }
                Spacer()
                Button("終了") { NSApp.terminate(nil) }
            }
            VStack(alignment: .leading) {
                Text("天気は 3 区分に加工")
                HStack(spacing: 6) {
                    Link("Open-Meteo", destination: URL(string: "https://open-meteo.com/")!)
                    Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    Link("気象庁", destination: URL(string: "https://www.jma.go.jp/")!)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 340)
    }

    private func showWindow(_ id: String) {
        openWindow(id: id)
        // Dock に出ないアプリは、引数なしの activate() では前面に出ないことがある。
        NSApp.activate(ignoringOtherApps: true)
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
